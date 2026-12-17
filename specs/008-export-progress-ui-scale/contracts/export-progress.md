# Contract: 書き出しの進み具合（`008-export-progress-ui-scale`）

**Spec**: `specs/008-export-progress-ui-scale/spec.md`（FR-001〜FR-005、EXP-017、EXP-007）

**型**: `data-model.md` の 1 節

---

## 1. `ExportConfig.progress`（`src/export/video_exporter.zig`）

### 1.1 既定（`null`）

- CLI・MCP・今の試験は `null` のまま。
- `exportMedia` は、補助スレッドを作らず、今と同じ順で同期に書く。出力のファイル、`ExportResult`、標準出力・標準エラー、MCP の応答は、008 の前と同じ（FR-005）。

### 1.2 フックがあるとき（GUI）

`exportMedia` を呼んだスレッド（主スレッド）が、`progress.func(ctx, p)` を次の契機で呼ぶ。

- 始めるとき: `{ 0, 全体, frames }` を 1 回。
- フレームを 1 枚渡すごと: `{ 渡した数, 全体, frames }`。
- 最後のフレームを渡したとき: `{ 全体, 全体, finishing }`。
- 待っている間（待ち行列が満ちている・仕上げを待っている・中断を待っている）: 直前と同じ値で、8 ミリ秒ごと。
- 連番PNG でやり直すとき: `{ 0, 全体, frames }` から数え直す。

守ること（`exportMedia` の側）。

- 主スレッドが 1 回のフックから次のフックまでに行うのは、1 フレームを作る処理（ステップの読み込み、GPU への転送、描画、読み戻し）だけ。書き込み、圧縮、ffmpeg の調べ・起動・終わりを待つ処理は、補助スレッドで行う。
- SVG・アニメーション SVG は補助スレッドを使わない。フレームごとにフックを呼ぶ。
- 補助スレッドは、`vk`・`overlay`・`seq`・`cfg.layers` に触れない。
- 補助スレッドが終わりを知らせてから join する。`exportMedia` から戻るとき（成功でもエラーでも）、補助スレッドは残っていない。渡したフレームのメモリも残っていない。
- 結果（`ExportResult`、切り替えの理由、エラーの種類、消すファイル）は、同じ入力の `null` のときと同じ。出力のファイルのバイトも同じ。

守ること（フックの側）。

- `exportMedia` を呼ばない。`seq`・`cfg.layers`・`loader` に触れない。
- `vk.uploadUiOverlay` と、スワップチェーンへの描画は行ってよい。`vk.display` とオフスクリーンの大きさは変えない。
- エラーを外に出さない。描けないときは、描くのをやめる。

---

## 2. GUI の書き出しの流れ（`src/render/vk_context.zig`）

1. ［書き出し］を押す。overlay が `exporting_progress` に移る。
2. 「書き出し中...」のカードを含むフレームを 1 回スワップチェーンに出す（今と同じ。`pendingExportStep` が `run` を返すまで書き出しを始めない）。
3. `exportFromStudioModal` が、フック付きで `exportMedia` を呼ぶ。
4. フックが呼ばれるたびに、次を行う。
   - 窓のイベントを汲み切る（3 節）。
   - `progressRedrawDue` が真なら、カードを描き直す（4 節）。
5. `exportMedia` が成功で戻る前に、カードに「全体 / 全体」を描いたことを確かめる。描いていなければ、間隔を待って 1 回描く。
6. 戻ったら、窓のイベントをもう 1 回汲み切る（残っていたクリック・キーを捨てる）。
7. 「書き出し完了」か失敗のモーダルに移る（今と同じ）。
8. 閉じる要求を覚えていれば、いつもどおり扱う（主ループを抜ける）。

---

## 3. 書き出し中の窓のイベント

- `pointer_move`・`pointer_down`・`pointer_up`・`wheel`・`key_down`・`key_up`: 捨てる。
- `file_drop`・`file_drop_batch`: 捨てる。
- `close_requested`: 覚える。書き出しは止めない。
- `resize`: スワップチェーンを新しい大きさで作り直し、カードを新しい大きさで描く。書き出すファイルの大きさは、始めたときのまま。
- 拡大率の変化（`contentScale()` の値が変わった）: 新しい拡大率でカードを描く。
- 窓が最小化されている（大きさが 0）: 描かない。イベントは汲む。

---

## 4. 進み具合のカード（`src/ui/studio_overlay.zig`）

- 作る関数: `buildExportProgressVertices(state: UiSnapshotState, view: ExportProgressView) ![]const UiVertex`。使うのは `state.width`・`state.height`・`state.ui_scale`・`state.display`（テーマ）だけ。
- 描く順: 背景色（3D は描かない）→ 画面全体の暗幕 → 中央のカード。
- カードの位置と大きさ: 今の「書き出し中...」のカード（`layout.export_result_card`）と同じ。
- カードの中身（上から）。
  - 見出し: `frames` は「書き出し中...」、`finishing` は「仕上げ中...」。18px。
  - 進捗バー: 幅はカードの幅から左右 20px ずつ引いた幅、高さ 6px、角丸。満ちた部分はアクセントの色。
  - 数と印: 「12 / 60 フレーム」（13px、等幅の数字）と、その左に動き続ける印（直径 16px、8 本の線）。
- 2. の手順 2 で出す最初のフレームは、今の `buildVertices` が作る（3D と UI の上に暗幕とカード）。カードの中身は、見出し「書き出し中...」、空の進捗バー、動き続ける印（数の行は、全体の数がまだ決まっていないので出さない）。
- 間隔: `progressRedrawDue(last, now)` が真のときだけ描く（多くても 1 秒に 30 回）。

---

## 5. 現行仕様の文面との対応

- EXP-007 の「1 フレーム描いてスワップチェーンに出す」: 2 節の手順 2。
- EXP-017（FR-001〜FR-005）: 1〜4 節。
- EXP-AC09・EXP-013: 2 節の手順 2〜7 を、自動の統合試験で確かめる。
