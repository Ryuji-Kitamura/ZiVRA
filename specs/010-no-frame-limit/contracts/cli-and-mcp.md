# Contract: CLI・MCP・GUI のフレーム数（`010-no-frame-limit`）

**Spec**: `specs/010-no-frame-limit/spec.md`（FR-001〜FR-005、EXP-022）

**型**: `data-model.md` の 1・5 節。決めた理由は `research.md` の 1・8・10 節。

---

## 1. 受け付けるフレーム数（FR-001）

- `1` 以上で `u32` に入る値（`1..4,294,967,295`）。上限は無い。fps にもよらない。
- `0` は失敗する（入口ごとの文は 3 節）。
- `u32` に入らない値は、今と同じ（3 節）。
- 形式そのものの限り: APNG は `1 << 30`（1,073,741,824）フレームまで（`contracts/output-files.md` 3 節）。ほかの形式は `u32` の範囲すべて。

## 2. 省いたときのフレーム数（FR-002〜FR-005）

`resolveFrameCount`（`data-model.md` 1.2）。`mode` は、`resolveOutputPlan` が決めた後の値（EXP-021 で `mode` を省いたときを含む）。

- CLI `--frames`・MCP `frames` を指定した: その値。時系列で、ステップ数より少なければ等間隔に間引き、多ければ同じステップを繰り返す（今と同じ。`frameState`）。
- 省いて、種類が `timeseries`: 共通タイムラインのステップ数（最小 1）。上限で丸めない。全ステップを 1 つずつ順に書く。
  - CLI のステップ数は今と同じ `total_steps`（マルチレイヤーでは `globalTotalSteps()`）。
  - MCP のステップ数は `timelineTotal()`。
- 省いて、種類が `turntable`・`slice_sweep`: `60`（今と同じ）。
- `snapshot`: 1 枚（今と同じ。フレーム数は書き出しに使わない）。
- GUI: 時系列はステップ数、ターンテーブル・断面スイープは `60`、静止画は 1（今と同じ `resolveGuiExport`）。ステップ数が 10,000 を超えても、そのまま書き出す。

### 2.1 main からの変わり方

- CLI `--frames` なしの時系列で、ステップが 10,000 を超えるとき: `frames_written` が `10000` からステップ数（例 `20000`）に変わる。
- MCP `frames` なしの時系列（`mode: "timeseries"`・`mode` を省いて `timeseries`）: `frames_written` が `60` からステップ数に変わる。
- `turntable`・`slice_sweep` は変わらない。

## 3. 入口ごとの文と終了コード

### 3.1 CLI `p3 export`

- `--frames 20000`（10,001 以上を含む）: 成功、終了コード `0`。標準出力の `frames_written` は指定の値。
- `--frames 0`: 標準エラー `error: export failed: InvalidExportConfig`、終了コード `1`（今と同じ）。何も書かない。
- `--frames 4294967296`（`u32` に入らない）: 標準エラー `error: invalid --frames '4294967296'`、終了コード `2`（今と同じ）。
- 使い方の文（`commands.zig:378` の `[--frames <N>]`）は変えない（上限を書いていない）。

### 3.2 MCP `p3_export_media`

- `frames: 20000`（10,001 以上を含む）: 受け付けて書き出す。応答の `frames_written` は指定の値。
- `frames: 0`: ツールのエラー `Export frames 0 out of range (must be >= 1)`（今の `([1..10000])` から変わる）。
- `u32` に入らない値・整数でない値: `Invalid 'frames' integer`（今と同じ）。
- 検査の順は今と同じ（大きさ → fps → フレーム数 → 形式と種類 → `validateConfig`）。どれも Vulkan を起こす前。

### 3.3 MCP `tools/list`

- `p3_export_media` の入力スキーマの `frames`: `{"type":"integer","minimum":1}`。`"maximum"` を持たない。
- ほかの項目（`width`・`height`・`fps` の範囲など）は変えない。

### 3.4 GUI

- ステップ数が 10,001 以上の時系列: 成功し、完了のモーダルが出る（今の「書き出しに失敗しました: InvalidExportConfig」が出なくなる）。
- 進み具合のカード（EXP-017）: 「`<済んだ数> / <全体> フレーム`」に、10,000 を超える数もそのまま出す。カードの形は変えない（今の 64 バイトの置き場に、`u32` の最大の 2 つでも収まる。spec の「調べたこと（2026-12-14）」）。

## 4. 上限を書いた場所（SC-010-2）

次の場所に、書き出しのフレーム数の上限としての `10000`・`10_000` が 0 か所であること。

- `video_exporter.zig` の `validateConfig`
- `commands.zig` の `p3 export` のフレーム数の決め方
- `server.zig` の範囲の検査・エラーの文・`tools/list` のスキーマ

ほかの `10_000`（`vk_context.zig:6725` の試験の時計の刻み `10_000_000` など）は、フレーム数の上限ではないので数えない。
