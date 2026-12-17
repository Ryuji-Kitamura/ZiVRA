# Contract: CLI・MCP の書き出しの決め方と文面（`009-gui-export-settings`）

**Spec**: `specs/009-gui-export-settings/spec.md`（FR-009〜FR-016、EXP-003・EXP-020・EXP-021・MCP-004）

**型**: `data-model.md` の 3・4 節。決めた理由は `research.md` の 7〜10 節。

---

## 1. 形式・種類・連番の書き先（`resolveOutputPlan`）

### 1.1 パスの分け方

- フォルダ: `path_is_dir`（既にあるフォルダ）、またはパス区切りで終わる（`/`。Windows では `\` も）。CLI の `-o` と MCP の `output_path` の両方（FR-014）。
- 区切りの規則は、呼び出し側が `path_type`（`data-model.md` 4.1）で渡す。Windows の実行ファイルは `.windows`（`/`・`\`）、ほかは `.posix`（`/`）。Linux の試験でも `.windows` を渡して確かめる。
- 静止画の拡張子: `.png`・`.jpg`・`.jpeg`・`.ppm`・`.svg`（大文字・小文字は区別しない。今と同じ）。
- 動きの拡張子: `.apng`・`.gif`・`.mp4`・`.webm`・`.mkv`。
- 知らない拡張子: 上のどれでもない拡張子と、拡張子が無いパス（フォルダを除く）。

### 1.2 `--format`（`format`）を省いたとき

`D` は `defaultMovingMode(total_steps)`（ステップ 2 つ以上なら `timeseries`、1 つなら `turntable`）。

- フォルダ:
  - `mode` を省く → 連番PNG、種類 `D`、そのフォルダの中に書く。
  - `snapshot` → `FormatModeMismatch`。
  - 動きの種類 → 連番PNG、その種類、そのフォルダの中に書く。
- 静止画の拡張子:
  - `mode` を省く・`snapshot` → その形式（`snapshot`）。今と同じ。
  - 動きの種類 → `.svg` は Animated SVG。`.png`・`.jpg`・`.jpeg`・`.ppm` は連番PNG（`<名前>_frames`）。今と同じ（spec の Assumptions）。
- 動きの拡張子:
  - `mode` を省く → その形式、種類 `D`。
  - `snapshot` → `FormatModeMismatch`（今と同じ）。
  - 動きの種類 → その形式、その種類（今と同じ）。
- 知らない拡張子: `mode` にかかわらず `UnknownOutputExtension`。何も書かない。

### 1.3 `--format`（`format`）を指定したとき

- 静止画の形式: `mode` を省く・`snapshot` → その形式。動きの種類 → `svg` は Animated SVG、ほかは `FormatModeMismatch`（今と同じ）。
- 動きの形式: `mode` を省く → その形式、種類 `D`。`snapshot` → `FormatModeMismatch`（今と同じ）。動きの種類 → そのまま。
- パスの拡張子は見ない（知らない拡張子・拡張子なしでも、そのパスに書く。今と同じ）。
- `png-seq` で、パスがフォルダ → そのフォルダの中に書く。フォルダでない → 今と同じ `<名前>_frames`。

### 1.4 フレーム数

- CLI: 種類が `timeseries` に決まり、`--frames` を省いたとき: ステップ数（`1..10000` に丸める）。`--mode` を省いて `timeseries` になったときも同じ（今の `--mode timeseries` と同じ）。ほかは今と同じ（既定 60）。
- MCP `p3_export_media`: 今と同じ。`frames` を省くと、種類にかかわらず 60（`mode: "timeseries"` を指定したときも、`mode` を省いて `timeseries` になったときも）。FR-012 の「ほかの既定値は今と同じ」と SC-009-13 による。

### 1.5 決める時点

- CLI: データを開いてステップ数が分かった後、Vulkan を起こす前（今の `validateConfig` の前）。
- MCP: `p3_export_media` で、`validateConfig` の前。ステップ数は `timelineTotal()`。

## 2. 親フォルダ（FR-010）

- `exportMedia`（CLI・`p3_export_media`・GUI）: 今と同じく、出力のパスの親フォルダを作る。連番をフォルダの中に書くときは、そのフォルダを作る。
- `p3_render_snapshot`: `save_path` の親フォルダを作ってから、ファイルを作る（新しい）。
- 作れないときは 3 節の文で失敗する。

## 3. 失敗の文（FR-009・FR-013）

### 3.1 書き込みの失敗の文（`formatWriteFailure`）

- 権限（`AccessDenied`・`PermissionDenied`・`ReadOnlyFileSystem`）: `保存先に書き込む権限がありません: <パス>（<エラー名>）`
- 空き（`NoSpaceLeft`・`DiskQuota`）: `ディスクの空きが足りません: <パス>（<エラー名>）`
- フォルダ（`FileNotFound`・`NotDir`・`NoDevice`・`NetworkNotFound`、フォルダを作るときの `PathAlreadyExists`）: `保存先のフォルダがありません: <パス>（<エラー名>）`
- 括弧は全角（`（`・`）`）。`<パス>` は失敗した書き込み先（`data-model.md` 3.2）をそのまま出す（絶対パスにしない）。フォルダを作る所（`createDirPath`）で失敗したときは、`createDirPath` に渡したフォルダのパス（途中の一部ではない）。

### 3.2 知らない拡張子の文（`formatUnknownExtension`）

- CLI: `出力の拡張子から形式を決められません: <パス>（UnknownOutputExtension）。--format で形式を指定してください。`
  - 拡張子が無いときは、後ろに `フォルダに書くときは、末尾に / を付けてください。` を足す。
- MCP: 同じ。ただし `--format` を `format` にする。
- パスが長くて文が置き場（`buf`）に入らないときは、`<パス>` の先頭の側を `…` に置き換えて、末尾（ファイル名と拡張子）を残し、文の形を保って置き場に収める。理由の文を空にしない（implement の段階の利用者の判断）。

### 3.3 入口ごとの出し方

- CLI: `error: export failed: <文>`（標準エラー、1 行）。終了コード `1`（今と同じ）。
- MCP `p3_export_media`: `p3_export_media failed: <文>`。返し方（ツールの結果の `isError`）は今と同じ。
- MCP `p3_render_snapshot`: `p3_render_snapshot failed: <文>`。返し方は今と同じ。
- GUI: 「書き出し失敗」のモーダルに `<文>` だけ（`contracts/export-modal.md` 4.2）。
- 3.1 の原因に当たらない失敗（データ・形式の組み合わせ・ffmpeg・GPU など）と、MCP-003 のレイヤーの読み込みエラーは、今と同じ出し方。

### 3.4 例

```text
$ p3 export data.pvd -o /root-only/out.png
error: export failed: 保存先に書き込む権限がありません: /root-only/out.png（AccessDenied）

$ p3 export data.pvd -o out.xyz
error: export failed: 出力の拡張子から形式を決められません: out.xyz（UnknownOutputExtension）。--format で形式を指定してください。
```

## 4. vector の上限の警告（FR-011）

- 条件: `svg_mode == vector`、形式が SVG か Animated SVG、作った要素の数 > 上限（静止画は 1 枚あたり `25,000`、Animated SVG は全体で `100,000`。CLI は `--svg-max-primitives` があればその値。MCP には上限の指定が無いので、いつも既定の上限）。
- 文: `ベクターの要素数（<数>）が上限（<上限>）を超えています。ファイルが大きくなり、開くのに時間がかかることがあります。小さくするには SVG のモードに auto か hybrid を選んでください。`
  - `<数>`・`<上限>` は 3 桁ごとに `,`（例 `123,456`）。
- CLI: 書き出しの後、結果の出力の前に `warning: <文>`（標準エラー、1 行。EXP-016 の注意書きと同じ形）。
- MCP `p3_export_media`: 応答の `warnings` に足す。`svg_used_mode` は `vector`。
- GUI: 完了のモーダル（`contracts/export-modal.md` 4.1）。
- `auto`・`hybrid`、上限以内の `vector` では出さない。書く SVG のバイトは今と同じ。

## 5. MCP `p3_export_media` の応答（FR-015）

今の実装のまま。次を試験で固定する。

- `fallback_reason`: 常に入る。`none`・`ffmpeg_not_found`・`encoder_unavailable`・`ffmpeg_failed`。
- `encoder`: 動画を ffmpeg でエンコードしたときだけ入る（ffmpeg のエンコーダの名前。例 `libsvtav1`）。連番PNG に切り替えたときは入らない。
- `svg_used_mode`: SVG・Animated SVG のときだけ入る。`vector`・`hybrid`。
- `warnings`: 常に入る（文字列の配列）。EXP-016 の注意書きと、4 節の警告。

## 6. 綴りの受け付け（FR-016）

- MCP `p3_export_media` の `mode: "slice_sweep"` は `slice-sweep` と同じ、`format: "png-seq"` は `png_sequence` と同じに扱う（今のまま）。
- `tools/list` の入力の説明は、仕様の綴りのまま変えない。
- `specs/current/spec.md` の「実装が仕様より広く受け付けるもの」に書く（実装の後）。
