# Contract: CLI と MCP の時刻（028 で変わる所）

ツールとフラグの名前、応答の欄の名前は変えない。書いていない所は今と同じ。018 の契約（`specs/018-time-and-layers/contracts/cli-mcp-gui.md`）に足すもの。

## 1. MCP

### 1.1 値の型が変わる欄

- `zvr_render_snapshot` の `layer_stats[*].step_time`: 数値・`"nan"`・`"inf"`・`"-inf"` のほかに、`null` になることがある。`null` になるのは、次のどちらか。
  - 時刻の値でそろえていて、まだ始まっていないレイヤー（描かれない）。`local_step` は 0、ほかの値は先頭のステップのもの。
  - 選んだ時刻の軸を持たないレイヤー（番号でそろえて描かれる）。

### 1.2 値が変わる欄

| ツール | 欄 | 前 | 後 |
|---|---|---|---|
| `zvr_set_timestep` | `time_value` | レイヤー 0 の時刻 | 時刻の値でそろえているときは、全体の時刻 |
| `zvr_set_timestep`・`zvr_render_snapshot` | `time_variable` | レイヤー 0 の軸の名前 | 選んだ軸の名前（見えているどのレイヤーも持たなければ `sequence_index`） |
| `zvr_configure_comparison` | `unified_scalar_range` | 切り替える前のステップの範囲 | 切り替えたあとのステップの範囲 |
| `zvr_configure_layer` | `global_step` | 全体のステップ数以上になることがある | いつも `global_total_steps` より小さい |
| `zvr_load_dataset` | `current_step` と、そのステップの統計 | いつも 0 | 時刻の値でそろえたまま、時刻の並びが順でないデータを読むと、いちばん早い時刻のステップ |

### 1.3 動き

- `zvr_set_time_variable` と `zvr_load_dataset` の `time_variable` で選んだ時刻は、あとから足した・見せたレイヤーにも当たる。`zvr_load_dataset` を呼ぶと忘れる。
- 時刻の値でそろえているとき、`zvr_configure_layer`（見せる・隠す・消す）と `zvr_add_layer` のあとは、選んでいた時刻にいちばん近いステップになる。同じ近さなら早いほう。
- `zvr_render_snapshot` の PNG と SVG の時刻は、丸めない。有限でない時刻は「nan」「inf」「-inf」、時刻が無いときは「—」。レイヤーが 2 つ以上のとき、SVG も、選んでいるレイヤーの名前と時刻を出す。

### 1.4 エラー

- `zvr_configure_comparison` の `time_sync`: `Invalid time_sync '<値>' (expected step_index|time_value|step|time)`
- ファイルを読めないとき（`zvr_add_layer`・`zvr_configure_layer`・`zvr_configure_comparison`・`zvr_set_time_variable`）: `<ツール> failed: failed to load layer <id> (<名前>): <理由>`。呼ぶ前の状態のまま残る。
- `zvr_render_snapshot` と `zvr_configure_comparison` は、開始前のレイヤーの先頭のステップと、隠していても選んでいるレイヤーの今のステップも読む。読めないときは、ほかのレイヤーと同じエラー（`zvr_render_snapshot` は今と同じ JSON-RPC のエラー `-32603`、`failed to load layer <id> (<名前>): <理由>`）。前は、読まずに前の値を使っていた。

## 2. CLI

### 2.1 `zvr view --headless` に `--layer` を付けたとき

- `--time-var <名前>`: すべてのレイヤーに当てる。1 つ以上のレイヤーが持てば成功（終了コード 0）。どれも持たなければ `error: unknown time variable '<名前>'` で終了コード 2。
- 開けない `--layer` があると、`--time-var` の誤りより先に `error: failed to open layer` で終了コード 1（`zvr export` と同じ順。前は `--time-var` の誤りが先）。
- `--time-sync time`: いちばん早い時刻で描く。まだ始まっていないレイヤーは描かず、カメラの範囲にも入れない。
- `--time-sync step`、または付けないとき: 画像も出力も今と同じ。
- 標準出力の `time_variable:` は、選んだ軸の名前。`--pos` が無いときの `slice_pos:` は、描かれる最初のレイヤーの真ん中。
- 効かないフラグの警告は、`--time-sync` だけなら出さない。`--layer` が無いとき（`--time-sync` は効かない）も出さない。

### 2.2 `zvr export --auto-space-x`

- 間隔は、`--time-var`・`--time-sync` を当てたあとの、`--step` で描くステップの大きさで決める。
