# Data Model: CLI と MCP の時刻の扱いの不具合をまとめて直す

理由は [research.md](./research.md)、外に見える形は [contracts/cli-mcp.md](./contracts/cli-mcp.md)。関数と欄の名前は試作のもの。

## 1. MCP のサーバーの状態（`src/mcp/server.zig` の `McpServer`）

足す欄:

| 欄 | 型 | 意味 |
|---|---|---|
| `time_spec` | `?[]u8` | 選んだ時刻の指定。渡された文字列のまま（`TimeValue`・`1` など）。`null` は選んでいない |
| `kept_time` | `?f64` | ステップを最後に動かしたときの時刻。`null` は、番号でそろえているか、時刻が無い |

不変（どのツールの応答のあとも成り立つ）:

- `global_step` は全体のステップ数より小さい。
- `current_mesh` は、レイヤー 0 の `current_step` のステップのもの。
- `current_step` は `localStep(0, global_step)`。開始前なら 0。
- ファイルを読めずにツールがエラーを返したとき、そろえ方・時刻の軸・`global_step`・`kept_time`・レイヤーの並びと見え方は、呼ぶ前と同じ。

## 2. 操作ごとの動き

「選び直す」は、`settleTimeline`（軸を当てる → 一覧を作り直す → `kept_time` にいちばん近いステップ。`kept_time` が無ければ番号のまま範囲に収める）のこと。

| 操作 | `time_spec` | ステップ | `kept_time` |
|---|---|---|---|
| `zvr_load_dataset` | 渡されたもの（無ければ `null`） | 0 | 動いた先の時刻 |
| `zvr_set_timestep` | そのまま | 渡された番号 | 動いた先の時刻（同じ番号でも） |
| `zvr_set_time_variable`（別の軸） | 渡されたもの | 番号のまま範囲に収める | 動いた先の時刻 |
| `zvr_set_time_variable`（同じ軸） | 渡されたもの | 選び直す | そのまま |
| `zvr_configure_comparison`（別のそろえ方） | そのまま | 今と同じ（018 の決め方） | 動いた先の時刻 |
| `zvr_configure_comparison`（同じそろえ方） | そのまま | そのまま | そのまま |
| 見せる・隠す・足す・消す | そのまま | 選び直す | そのまま |
| `zvr_export_media` | そのまま | 書き出しの前に戻す | そのまま |

- 「選び直す」のあと `kept_time` が無くて、見えているレイヤーに時刻があれば、落ち着いた先の時刻を `kept_time` にする（表の「そのまま」の例外）。
- 「同じ軸」は、どのレイヤーでも当たる軸が前と同じこと（`sameTimeAxes`）。
- 見えているレイヤーの軸が番号（`sequence_index`）だけのときは、「動いた先の時刻」は `null`。
- 足すときの順: `visible: false` を先に当てる → 走査 → 選び直す → スカラーと表示の形 → レイヤー 0 のメッシュ。

## 3. レイヤーの統計の印（`LayerStats`・`Layer`）

| レイヤーの状態 | 描く | `pre_start_hidden` | `step_time_missing` | 統計のステップ |
|---|---|---|---|---|
| ふつう | はい | いいえ | いいえ | `localStep` |
| 開始前 | いいえ | はい | はい | 先頭 |
| 選んだ軸を持たない | はい | いいえ | はい | 番号でそろうステップ |
| 隠している（選んでいる・レイヤー 0） | いいえ | いいえ | 上の 3 つと同じ決め方 | 上の 3 つと同じ決め方 |

共通の色の範囲から外すのは、今と同じく、隠しているレイヤーと `pre_start_hidden` のレイヤー。見えているどのレイヤーも選んだ軸を持たないときは、`sequence_index` を当てるので、`step_time_missing` は付かない。

## 4. 共用のレイヤーの管理（`src/mesh/layer_manager.zig`）

- `computeStackTimeline` をなくし、`nextTimes`（ある時刻より後の時刻を、早い順に 4,096 件まで）と `countTimes`（全体の数と、指定したステップの時刻）に置き換える。`globalTotalSteps`・`timelineTimeAt` の結果は、一覧があるときと無いときで同じ。
- `takeAt`（`removeAt` と同じ。レイヤーを捨てずに渡す）と `putBack` を足し、`Layer.deinit` を `pub` にする。`removeAt` は `takeAt` を使う形にし、動きは変えない。

## 5. GUI（FR-016 と R7）

- `UiSnapshotState.timeline_time: ?f64`（`src/ui/ui_state.zig`）: 時刻の値でそろえているときの全体の時刻。`src/studio/studio_host.zig` の 2 か所で、`union_time` を渡す。読むのは、再生の帯の「=値」（`src/ui/studio_overlay.zig`）だけ。文字は `ui_state.zig` の `timelineValueText` が決める（値があれば全体の時刻、無ければ今と同じ `step_time`）。
- ワーカーは、時刻の一覧を作り直してからステップを選ぶ（2 行の順を入れ替える）。

## 6. CLI（`src/cli/commands.zig`）

- `view --headless`: `--layer` があるときは `LayerManager` を使う。最初のレイヤーが開始前なら、描かない印を付け、`vertices` などはそのレイヤーの先頭のステップから出す。断面の位置は、描かれる最初のレイヤーから決める。
- `export`: `--auto-space-x` を、時刻の軸を当てたあとに測る。

## 7. モデル（`specs/018-time-and-layers/time_sync.qnt`）

- 状態 `kept_time`（時刻が無い間は −1）。`toggleVisible` は `kept_time` にいちばん近いステップへ移り（−1 なら番号のまま収めて、その先の時刻を覚える）、`seek`・`toggleSyncMode`・`toggleMissingAxis` は `kept_time` を書き換える。
- 不変条件 `keptTimeInv` を `allInvariants` に足す。`witnessNoNearbyTime` と、`run` の `hideKeepsTimeTest`・`showComesBackTest`・`showKeepsTimeTest` を足す。
