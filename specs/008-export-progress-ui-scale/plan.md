# Implementation Plan: 書き出しの進み具合と表示の拡大率（`008-export-progress-ui-scale`）

**Branch**: `008-export-progress-ui-scale`（ブランチは作らず master で進める） | **Date**: 2026-12-12 | **Spec**: `specs/008-export-progress-ui-scale/spec.md`

**Input**: `specs/008-export-progress-ui-scale/spec.md`。調べたことと決めた理由は `research.md`、型は `data-model.md`、決まりは `contracts/`、確かめ方は `quickstart.md`、形式検証は `export_progress.qnt`。

**Baseline**: コミット `2d45750` と、作業ツリーに乗っている 006・007 の変更

## Summary

GUI の書き出しの間、画面中央のカードに進捗バー・フレームの数・動き続ける印を出し、窓のメッセージを処理し続ける。書き込みと仕上げを補助スレッド 1 本に移し、主スレッドはフレームを作る処理とカードの描き直しだけを行う。CLI・MCP は今の同期の経路のまま変えない。

GUI を、OS が窓に報告する表示の拡大率（1.0〜4.0）で拡大する。レイアウトと当たり判定は論理ピクセルのまま計算し、頂点を出す所で物理ピクセルへ変換する。文字は拡大後の大きさでラスタライズする。書き出しの HUD は拡大しない。

あわせて、H.264・H.265 の注意書きを 1 文にし、`tools/ffmpeg/build.sh` が、足りない道具をダウンロードの前に知らせるようにする。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）。`tools/ffmpeg/build.sh` は bash。

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig の標準ライブラリ（`std.Thread`・`std.Io.Mutex`・`std.Io.Condition`・`std.process`）。新しい外部の依存は足さない。ffmpeg は今までどおり別のプロセス。

**Storage**: N/A（書き出すファイルの形式と中身は変えない）

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、`quint typecheck`・`quint run`・`quint verify`、`tools/ffmpeg/e2e.sh`、5 つのクロスビルド。すべて Docker イメージ `p3-dev`（ffmpeg のビルドは `p3-ffmpeg-build`）の中で行う。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: カードの描き直しは多くても 1 秒に 30 回、少なくとも 0.5 秒に 1 回（FR-004）。書き出しの間、窓のメッセージの処理が 0.5 秒を超えて止まらない（SC-008-2。1 フレームの描画が 0.5 秒を超える場合を除く）。

**Constraints**:

- CLI・MCP の出力は変えない（FR-005）。
- 進み具合の表示の有無で、書き出すファイルのバイトは変わらない。
- 拡大率 1.0 の頂点は、008 の前と同じ（SC-008-5）。
- 書き出しの HUD は拡大率の影響を受けない（FR-011）。
- shader（`shaders/*.vert`・`*.frag`）と SPIR-V は変えない。
- 同時に持つフレームのメモリは、多くても 2 枚（今は 1 枚。7680x4320 で 1 枚が約 133MB）。

**Scale/Scope**: 変えるファイルは 10 個ほど（下の Project Structure）。新しいファイルは `src/ui/ui_scale.zig` の 1 つ。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。補助スレッド、拡大率、窓の DPI の処理は Zig だけで書く。Win32 の `WM_DPICHANGED` は、今ある `user32` の宣言と動的ロードの形に足す。`@cImport` は使わない。
- II（明示的なメモリ制御）: 適合。フレームの受け渡しは長さ 1 の待ち行列で、同時に持つフレームは多くても 2 枚。持ち主（待ち行列 → 補助スレッド）を `data-model.md` 1.3 に書いた。隠れた確保は足さない。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 主スレッドと補助スレッドの並行の制御を `export_progress.qnt` にした。`typecheck`・`run`・`verify` が違反なしで通った（下の「形式検証の結果」）。モデルを書く中で、「書き出し中のクリックが OS の待ち行列に残り、終わった直後のモーダルに届く」を見つけ、設計に入れた。
  - ファジング: 008 は、壊れた入力を読むパーサ・解凍器を足さない・変えない。今のファザーをそのまま通す。
  - Vulkan: shader は変えない。カードの描き直しと拡大した UI の描画を、`validation_errors: 0` の試験に入れる。
- IV（0.2 秒の起動・CLI ファースト）: 適合。CLI・MCP の経路は変えない。補助スレッドは GUI の書き出しのときだけ起こす。
- V（Spec Kit のループ）: 適合。spec → plan（この文書と Quint）→ tasks → 実装の順で進める。この文書は plan の段階で書いた（tasks は `tasks.md`）。
- VI（3 OS・OS 依存は薄い層に）: 適合。拡大率の読み取りは `src/platform/window.zig` の中に閉じ、外へは `contentScale()` の 1 つだけを出す。換算・範囲・レイアウト・当たり判定は OS に依存しない（`src/ui/ui_scale.zig`・`src/ui/studio_overlay.zig`）。5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-12）**: `data-model.md`・`contracts/` を書いた後も、上の 6 つの判定は変わらない。

### 形式検証の結果（2026-12-12、`p3-dev`、quint 0.35.0）

- `quint typecheck`: エラーなし。
- `quint run --invariant=allInvariants --max-samples=100000 --max-steps=40`: `[ok] No violation found`。
- `quint verify --invariant=allInvariants --max-steps=20`: `[ok] No violation found`（約 270 秒）。
- 不変条件は 7 つ。1 か所ずつ壊したモデル 11 個で、対応する不変条件が破れることを確かめた。内容は `research.md` の 5 節。

## Project Structure

### Documentation (this feature)

```text
specs/008-export-progress-ui-scale/
├── spec.md
├── plan.md                 # この文書
├── research.md             # Phase 0: 調べたこと、決めた理由、検証の棚卸し
├── data-model.md           # Phase 1: 型と状態
├── quickstart.md           # Phase 1: 確かめ方
├── contracts/
│   ├── export-progress.md  # 進み具合のフック、GUI の書き出しの流れ、カード
│   ├── ui-scale.md         # 窓・overlay・描画の拡大率の決まり
│   └── cli-and-tools.md    # 注意書きの文面、build.sh の道具の確認
├── export_progress.qnt     # Quint のモデル
├── checklists/
│   └── requirements.md
└── tasks.md                # speckit-tasks が作る（この plan では作らない）
```

### Source Code (repository root)

```text
src/
├── export/
│   ├── video_exporter.zig   # ExportConfig.progress、書き込みの側を 1 つの形にそろえる、補助スレッド
│   └── ffmpeg_locator.zig   # 注意書きの文面
├── render/
│   └── vk_context.zig       # 書き出し中のフック（イベント・間隔・カードの描画）、RenderParams.ui_scale、hairline_px
├── ui/
│   ├── ui_scale.zig         # 新規。拡大率の換算と範囲（OS に依存しない）
│   ├── studio_overlay.zig   # UiSnapshotState.ui_scale、物理への変換、入力の換算、進み具合のカード
│   ├── glyph_atlas.zig      # 組み立ての途中の作り直しを知らせる、一辺の大きさ
│   └── ttf_rasterizer.zig   # max_px_size
└── platform/
    └── window.zig           # contentScale()、WM_DPICHANGED、macOS の scale を外へ出す

tools/ffmpeg/
├── build.sh                 # 道具の確認
└── e2e.sh                   # 注意書きの一致を行の全体にする

specs/
├── current/spec.md          # 008 の差分の反映（実装の後。QA-002・LAYER-016 の文面も直す）
├── 004-ux-and-layers/layer_sync.qnt           # 005 へ検査を移した後に消す（利用者の判断 2026-12-12、案 B）
└── 005-simulation-comparison/layer_sync.qnt   # 004 から世代の順序と repr の検査を受ける。exportProgressFlushInv の直し（research.md 8 節）
```

**Structure Decision**: 今の 1 つのプロジェクトの構成（`src/` の下に `export`・`render`・`ui`・`platform`）のまま進める。試験は、今と同じく各ファイルの中の `test` に書く。

## Design

### 1. 書き出しの進み具合（US1、FR-001〜FR-005）

1. フック: `ExportConfig.progress: ?ProgressHook = null`。`null` は今の同期の経路（CLI・MCP・今の試験）。
2. 書き込みの側の形: 形式ごと（動画・APNG・GIF・連番PNG・静止画）に「開く・1 枚書く・仕上げる」を持つ形にそろえ、同期の経路と補助スレッドの経路で同じコードを使う。SVG・アニメーション SVG は、今の関数のまま主スレッドで書く。
3. 補助スレッド: フックがあるときだけ、`std.Thread.spawn` で 1 本起こす。受け渡しは長さ 1 の待ち行列（`std.Io.Mutex`・`std.Io.Condition`）。ffmpeg の調べ・起動・パイプ書き込み・`wait`、内蔵の形式の圧縮と書き込みを行う。`vk`・`overlay`・`loader` には触れない。
4. 主スレッド: フレームを作って渡す。渡すたびと、待っている間の 8 ミリ秒ごとにフックを呼ぶ。補助スレッドが終わりを知らせてから join する。
5. GUI のフック（`vk_context.zig`）: 窓のイベントを汲み切り（クリック・キー・ドロップは捨てる。閉じる要求は覚える。大きさと拡大率の変化は反映する）、`progressRedrawDue` が真ならカードを描き直す。
6. カード: overlay に、カードだけの頂点を作る関数を足す。背景色 → 暗幕 → カードの順に描く。3D は描かない（`RenderParams` に指定を足す）。
7. 終わり方: 成功で戻る前に「全体 / 全体」を描いたことを確かめる。戻ったら、窓のイベントをもう 1 回汲み切って、残ったクリック・キーを捨てる。覚えた閉じる要求を、いつもどおり扱う。
8. 失敗の経路: 結果は今と同じ。動画の書き込みの失敗は、補助スレッドを join してから連番PNG でやり直す（数は 0 に戻る）。描画の失敗は、補助スレッドに中断を求め、終わりを待ってからエラーを返す。

決まりの細部は `contracts/export-progress.md`。

### 2. 注意書きの文面（US2、FR-006）

- `ffmpeg_locator.h26x_warning` の 2 文目を消す。GUI・CLI・MCP はこの定数を参照しているので、ほかは変えない。
- GUI の注意書きの欄の高さ（2 行分）は変えない。
- 文面そのものを書いた試験を 1 つ足す。

### 3. 表示の拡大率（US3、FR-007〜FR-011）

1. 順序: **overlay に手を入れる前に、拡大率 1.0 の代表の画面の頂点のハッシュを試験に固定する**（SC-008-5 の比べる元）。
2. 窓: `PlatformWindow.contentScale()` を足す。Win32 は `WM_DPICHANGED` で、OS が示す矩形に合わせ、DPI を保持する。macOS は今ある `scale` を返す。X11 は 1.0。
3. 範囲: `src/ui/ui_scale.zig` の `clampUiScale` で `1.0..4.0` に収める。
4. overlay:
   - `UiSnapshotState.ui_scale`（既定 1.0）を、頂点を作るたび・入力を扱うたびに渡す。
   - レイアウトと当たり判定は、論理の画面（`width / ui_scale` × `height / ui_scale`）で今のまま計算する。
   - 頂点が配列に入る 3 か所（`emitQuad`・`emitOrientedLine`・`emitIconAA`）と `emitTextLeft` で、物理へ変換する。アイコンは物理の箱から作る（論理で作って拡大すると線が太る）。
   - 文字は `round(px × ui_scale)` でラスタライズし、物理ピクセルの整数に置く。文字の幅は、その大きさで測って `ui_scale` で割る。
   - 細い矩形（区切り線 3 か所・キャレット 2 か所）は、太さ `max(1, round(太さ × ui_scale))`、位置は物理ピクセルの整数。ヘアラインの輪を付ける矩形は、端を物理ピクセルの整数にそろえる。
   - 並べて比較の区切り線は、描画と同じ物理の大きさで位置を決める。
   - 入力は 5 つの入口で `÷ ui_scale`。
   - `buildExportHudVertices` は常に 1.0。
5. 描画: `RenderParams.ui_scale` から `hairline_px` を決める。オフスクリーンは既定の 1.0。shader は変えない。
6. アトラス: `max_px_size` を 96 にする。一辺は、拡大率 2.0 以下で 1024、2.0 を超えるとき 2048。アトラスに世代の数を足し、組み立ての途中で棚の作り直しが起きたら、1 回だけ組み立て直す。
7. 拡大しないもの: 3D の点の大きさ・線幅、書き出すファイルの大きさ。

決まりの細部は `contracts/ui-scale.md`。

### 4. ビルドの道具の確認（US4、FR-012）

- `tools/ffmpeg/build.sh` の、ターゲットの名前を確かめた後・作業フォルダを作る前に、道具の確認を置く（`contracts/cli-and-tools.md` 2.1）。macOS 向けのラッパーは `case` の中で作るので、確認はそれより前に置く。足りない道具をすべて集め、名前とパッケージ名を標準エラーに出して、終了コード 3 で止まる。
- macOS 向けは、スクリプトが作るラッパーではなく、`zig`・`llvm-nm`・`llvm-strip` を確かめる。
- FR-012 の一覧に加えて、`perl`・`xz`・`gzip`・`nproc`・各ターゲットの `nm` も確かめる。`python3` は確かめない（利用者の判断 2026-12-12、案 B）。初めの plan は、一覧どおりに確かめ、これらは確かめない形で書いていた。
- 一覧と出力の形は `contracts/cli-and-tools.md`。

### 5. 作業の順序（tasks への申し送り）

- US2（注意書き）と US4（道具の確認）は、ほかと独立している。先に済ませられる。
- Quint の整理（利用者の判断 2026-12-12、案 B）は、次の順に行う: 004 だけにある検査（世代の順序と `repr`）を 005 に移す → 005 で通ることと、壊すと破れることを確かめる → 005 の `exportProgressFlushInv` を直す → 004 の `layer_sync.qnt` を消す → `specs/current/spec.md` の QA-002・LAYER-016 を直す。
- US1 は、書き込みの側の形をそろえる（振る舞いは変えない。今の試験が通ることを確かめる）→ フックと補助スレッド → GUI のフックとカード、の順。
- US3 は、1.0 の頂点の固定 → 窓の `contentScale()` → overlay の変換 → 入力 → アトラス、の順。
- US1 のカードは、US3 の `ui_scale` を受け取る形で作る。US3 が後でも、既定の 1.0 で動く。
- 現行仕様（`specs/current/spec.md`）への反映は、実装の後に行う。

## 検証の棚卸し（要点）

一覧は `research.md` の 8 節。plan では一覧と方針までとし、直す・消すのは tasks で扱う。

- 既存の Quint モデル 5 つは、どれも違反なしで通る。
- 005 の `exportProgressFlushInv` は、守るはずの条件を外しても破れない（`finishExport` が自分で旗を立てているため）。004 も同じ。005 を直す（008 に入れる。利用者の判断 2026-12-12、案 B）。004 は消すので直さない。
- 004 の `layer_sync.qnt` は、不変条件 5 つのうち 4 つが 005 と重なり、設計が今のコードと違う。ただし、世代の順序と表現（`repr`）の検査は 004 にしか無い。初めは「008 では扱わない」と書いていた。決まったこと: その 2 つの検査を 005 に移してから、004 のモデルを消す。現行仕様の QA-002・LAYER-016 の文面も直す（008 の spec の MODIFIED に足した。利用者の判断 2026-12-12、案 B）。
- 002 の `playback.qnt` の 3 つの不変条件は 003 も持つが、再生の動きは 002 にしか無い。残す。
- 書き出しの統合試験が 2 つ、ほぼ同じことを確かめている（`vk_context.zig:6478` と `video_exporter.zig:3128`）。
- 注意書きの試験は、定数どうしを比べていて、文面を確かめていない。

## Risks

- Windows の実機で確かめられないおそれがある（スマートアプリコントロールが署名の無い exe を止める）。125% の見た目、画面をまたぐ移動（`WM_DPICHANGED`）、「応答なし」にならないことは、確かめられなければ tasks.md に「未確認（理由）」と書く（spec の Assumptions）。
- Windows では、窓をドラッグしている間、主スレッドが OS の中で止まり、カードの描き直しとフレームの描画が止まる（`research.md` の 3 節）。そのままにする。離すと続きから進む（利用者の判断 2026-12-12、案 A）。
- ステップの読み込みが 0.5 秒を超えるデータでは、その間は描き直しが止まる（`research.md` の 1 節）。読み込みを「1 フレームの描画」に含める（利用者の判断 2026-12-12、案 A）。
- 文字の幅は、拡大後の大きさで測って拡大率で割る。`round(px × 拡大率)` は `px × 拡大率` と最大 4% 違うので、文字の幅で決まる位置（キャレット、右寄せの列、ボタンの中のアイコン、省略の切れ目）は、1.0 の拡大率倍から数ピクセルずれる（実測は `research.md` の 6.2 節）。SC-008-4 の「誤差 1 物理ピクセル以内」は、部品の矩形で確かめ、文字で決まる位置は含めない（利用者の判断 2026-12-12、案 A）。
- アトラスの実測は近似（使われる文字の組を拡大した大きさで入れた）。ファイル名は任意の文字なので、作り直しは 2.0 以下でも起き得る（2.0 で、異なる漢字が合わせて約 1700 字）。作り直しが起きても壊れたフレームを出さないことを、試験で確かめる。
- FR-012 の一覧に無いのに、ffmpeg のビルドに要る道具がある（`perl`・`xz`・`gzip`・`nproc`・各ターゲットの `nm`）。これらも確かめる（利用者の判断 2026-12-12、案 B。`research.md` の 10 節）。`nproc` の実体は、Ubuntu 26.04 では `rust-coreutils` に入っている。案内に書く `coreutils` はそれを入れるメタパッケージで、`p3-ffmpeg-build` の `dpkg -l` で両方が入っていることを確かめた。
- Quint の整理（案 B）で、004 だけにある検査を 005 に移すとき、移した検査が 005 のモデルの状態の空間で通らない（005 の設計は 004 と違う）おそれがある。そのときは、移し方を決め直す。
- macOS は実機が無いので、`backingScaleFactor` を使った拡大の見た目は確かめられない（未確認（実機なし））。クロスビルドが通ることまでを確かめる。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
