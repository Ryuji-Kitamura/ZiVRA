# Interface Contracts: 018 時刻とレイヤーの扱い

**Date**: 2026-12-20 | **Spec**: [spec.md](./spec.md)

## 1. CLI 契約（`src/cli/`）

### 1.1 `--time-sync` フラグ（`zvr view` / `zvr export`）
- 書式: `--time-sync <step|time>`（別名として `step_index` / `time_value` も受理）
- 既定: `step`（`step_index`）
- 不正値: `stderr` にエラーを出力し終了コード `2` で終了する。
- `zvr export`（時系列モード、`--frames` 省略時）: `--time-sync time` 指定時は統合タイムライン長 `globalTotalSteps()` フレームを出力し、各フレームで `time_value` 同期規則（floor＋開始前非表示＋末尾保持）に従って描画する。

### 1.2 `--time-var` の複数レイヤー適用（`zvr view` / `zvr export`）
- 複数レイヤー指定時、指定された時間変数名（大文字小文字無視）を全レイヤーから探索する（基本軸に見つからないレイヤーには `scanTimeSources` を実行）。
- **成功条件**: 1 つ以上のレイヤーが該当名の時刻軸を持つこと。持つレイヤーはすべてその軸に切り替わり、持たないレイヤーは `sequence_index` を維持して欠損扱い（`t=—`）となる。
- **失敗条件**: どのレイヤーも該当名を持たない場合、`error: unknown time variable '<name>'` を出力し終了コード `2` で終了する。
- 単一レイヤー時の数値インデックス指定（例: `--time-var 0`）は従来通り動作する。

### 1.3 `zvr inspect` の時刻出力フォーマット
- 対象: 単一ステップ `--json` の `"time"`、`--all-steps --json` の各要素 `"time"`、`--all-steps` テキスト出力の `t=<値>`（および単一ステップテキストの時刻表示）。
- 有限値:
  - `Float32` 由来（`time_float32 == true`）: `@as(f32, @floatCast(v))` を `{d}` で出力（例: `0.1`、`1.25e-7`）。
  - それ以外: `v`（`f64`）を `{d}` で出力（6 桁固定 `{d:.6}` 丸めを廃止）。
- 非有限値:
  - テキスト: `nan` / `inf` / `-inf`
  - JSON: `"nan"` / `"inf"` / `"-inf"`（JSON 文字列）
- 非時刻数値フィールド（`bbox_min` / `bbox_max` / `scalar_range` / `parse_ms` / `elapsed_ms`）は従来の書式を維持する。

### 1.4 `--layer-offset`（既存確認）
- 既存の `--layer-offset <i>:<dx>,<dy>,<dz>` をそのまま維持する。

---

## 2. MCP 契約（`src/mcp/`）

### 2.1 時刻フィールドの JSON 出力（`writeJsonTime`）
- 対象フィールド:
  - `zvr_inspect_dataset` / `zvr_load_dataset` / `zvr_set_timestep` / `zvr_set_time_variable`: `time_value`、`time_range.start`、`time_range.end`、各ステップの `time` / `values`
  - `zvr_render_snapshot` / 状態スナップショットの `layer_stats[*]`: `step_time`
- 有限値: `Float32` 由来なら `f32` 精度の JSON 数値、それ以外は `f64` 精度の JSON 数値（丸めなし）。
- 非有限値: `"nan"` / `"inf"` / `"-inf"`（JSON 文字列。従来の `0` 変換を廃止）。
- 非時刻数値フィールド（`scalar_mean`、`min`、`max`、`elapsed_ms` 等）は従来の `finiteF64` を維持する。

### 2.2 `zvr_set_time_variable` および `zvr_load_dataset` の `time_variable`
- 全レイヤーに対して名前一致で時刻軸を探索・適用する（必要に応じて未スキャンレイヤーを `scanTimeSources`）。
- 1 つ以上のレイヤーで一致すれば成功、全レイヤーで不一致ならツールエラーを返す。
- 応答 JSON の `active_time_variable`・`kind` は一致した最初のレイヤーの軸情報、`total_steps` は `layers.globalTotalSteps()`、`time_range` は一致した全レイヤーの時刻最小値〜最大値を返す。

### 2.3 `zvr_configure_comparison` の `time_sync` 追加
- 任意入力プロパティ `time_sync`: `"step_index"` | `"time_value"`（別名 `"step"` | `"time"` も受理）。
- 応答 JSON に `"time_sync": "step_index" | "time_value"` を含める。
- 既存の `zvr_configure_layer` の `offset: [dx, dy, dz]` および `zvr_configure_comparison` の `reset_offsets: bool` はそのまま 3 軸で動作する。

---

## 3. GUI 契約（`src/ui/`・`src/studio/`）

### 3.1 左パネル「位置調整」セクション（Y・Z ナッジ）
- 既存の「X のずらし」（`-X` / `+X`）の下に、「Y のずらし」（`-Y` / `+Y`）と「Z のずらし」（`-Z` / `+Z`）を同じレイアウト・幅・有効条件（選択レイヤーが存在するとき有効）で配置する。
- 1 回の押下による移動量は X と同一: `span = if (raw_bbox.isValid()) @max(raw_bbox.diagonal() * 0.25, 0.1) else 0.5`。
- 該当軸のオフセット絶対値が `> 1e-4` のときボタンを `active` 表示にする。
- ［ずらしを元に戻す］押下で全レイヤーの `(X, Y, Z)` が `(0, 0, 0)` に戻る。断面スライス有効時は X / Y / Z いずれのナッジ・リセットでも再スライスを発火する。

### 3.2 左パネル「比較設定」セクション（時刻同期モード切替）
- 「色の範囲」（`共通` / `レイヤーごと`）の下に、「時刻の同期」見出しと 2 択セグメント（`ステップ` / `時刻`）を配置する（2 レイヤー以上で有効、1 レイヤー時は Disabled）。
- 切替時はアクティブレイヤー現在時刻に最も近い位置へ `global_step` を移し、再生バーの総ステップ数と時刻表示を更新する。

### 3.3 フォルダ再読み込みトースト
- 単一レイヤー・複数レイヤーを問わず、再読み込み成功した各フォルダレイヤーの文を以下の書式とする：
  - `<層名>: 再読み込みしました（<N> ステップ）`
  - 増減がある場合は続けて `、<A> 個のファイルが増えました` / `、<M> 個のファイルが見つからなくなりました`
  - 複数レイヤー時は従来通り ` / ` で連結する（失敗時の `フォルダを開けません: <層名>` は従来通り）。
