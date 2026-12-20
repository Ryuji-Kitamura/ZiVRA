# Research: 018 時刻とレイヤーの扱い

**Date**: 2026-12-20 | **Spec**: [spec.md](./spec.md)

## 1. `Float32` 由来時刻の正規化と `Float64` との同値比較

- **背景**: VTK XML や legacy VTK で `Float32` として格納された `0.1` は、`@as(f64, @floatCast(v_f32))` で `0.10000000149011612` となる。一方 `Float64` や ASCII / PVD の `0.1` は `0.1`（`0.10000000000000000555...`）となる。`013` FR-025 では `TimestepEntry.time_float32` フラグを導入し、画面表示時に `@as(f32, @floatCast(t))` を `{d}` でフォーマットして `"0.1"` を得ている。
- **Decision**:
  - `canonicalTimeValue(t: f64, is_f32: bool) f64` を導入する。
  - `!is_f32` または `!std.math.isFinite(t)` のときは `t` をそのまま返す。
  - `is_f32` かつ有限のときは、スタック上の固定バッファ（32 バイト）に `@as(f32, @floatCast(t))` の最短十進表現（`std.fmt.bufPrint(&buf, "{d}", .{v32})`）を書き出し、`std.fmt.parseFloat(f64, slice)` で `f64` に戻す。
- **Rationale**:
  - Zig 標準の Ryu（最短往復保証）により、`f32` の `0.1` は `"0.1"` を経由して `f64` の `0.1` と **ビット単位で完全一致** する。
  - 許容誤差 `epsilon` による近似比較と異なり、推移律（`a == b` かつ `b == c` ⇒ `a == c`）が常に成り立つため、ソートと重複除去（`std.mem.sort` + 隣接比較）が決定的に動作し、`1e-12` 刻みの実シミュレーション時刻を誤って潰すこともない。
  - コストは `rebuildTimeTimeline` 時（レイヤー追加・時刻軸変更・同期モード変更時のみ）にステップ数分走るだけで、毎フレームの描画には影響しない。
- **Alternatives Considered**:
  - 相対誤差 `1e-6` で同一視する案: `1.000000` と `1.000001` のような本来の微小時間刻みを誤って重複除去する危険があり、推移律も壊れるため不採用。

## 2. 和集合タイムライン・floor 対応・「開始前非表示」の不変条件

- **Decision**:
  - `TimeSyncMode = enum { step_index, time_value }`（既定 `.step_index`）を `ComparisonConfig` に持たせる。
  - `time_value` モード時の統合タイムライン `T[0..M]` は、`layer.visible == true` かつ `!layer.time_axis_missing` を満たす全レイヤーの有限な `canonicalTimeValue(e.time_value, e.time_float32)` の昇順・重複除去配列とする。
  - `M == 0`（可視レイヤーが 0 件、全可視レイヤーが軸欠損、または全時刻が非有限）のときは `.step_index` と同じ動作に自動フォールバックする。
  - `M > 0` のとき、タイムライン位置 `g`（`0 <= g < M`）の目標時刻を `target_t = T[g]` とし、各可視レイヤー `i` について：
    - `layer.time_axis_missing` または有限時刻を 1 つも持たない場合: `clampLocalStep(g, step_count)` を返す（開始前非表示にはしない）。
    - 有限時刻を持つ場合: `canonical_t <= target_t` を満たすステップのうち最大の `canonical_t`（同値なら後方のステップ番号）を返す（floor・末尾後は末尾ステップ保持）。
    - すべての有限時刻が `canonical_t > target_t` の場合: **`null`（開始前）** を返す。
- **画面・統計への作用**:
  - `Layer.visible` は `true` のまま保つ（もし `false` に落とすと `T` からそのレイヤーの時刻が消え、開始時刻に永遠に到達しなくなる）。
  - 並べて比較（Side-by-Side）のペイン数・分割幅（`PaneSplit`）は `visibleLayerCount()`（`Layer.visible` 基準）を使うため、再生中にステップが進んでもペイン枠が増減せず空ペインとして安定表示される。
  - GPU スロット（`VkContext` / `planSlotSync` / `studioWorkerRun`）では開始前レイヤーの描画可視フラグを `false`（または頂点未描画）とし、そのステップの `unifiedVisibleScalarRange` および `unionVisibleShiftedBBox` から除外する。
  - 比較サマリ（Compare HUD）および左パネルのレイヤー行では行を残し、`step_time_missing = true` と同じ「`t=—`」表示にする。

## 3. 同期モード切替時の位置引継ぎと再生バー表示

- **Decision**:
  - `step_index` → `time_value` 切替時: アクティブレイヤー（無ければ先頭可視レイヤー）が直前に表示していたローカルステップの `canonicalTimeValue` に最も近い `T[g]` のインデックス `g` を新しい `global_step` とする（非有限または軸欠損なら `0` へクランプ）。
  - `time_value` → `step_index` 切替時: アクティブレイヤーが現在時刻 `T[g]` で解決しているローカルステップ（開始前 `null` なら `0`）を新しい `global_step` とする。
  - 再生バーの「`<時間変数名>=<値>`」表示: `time_value` モードかつ `T.len > 0` のときは、アクティブレイヤー個人の時刻ではなく **統合タイムラインの現在時刻 `T[g]`** を表示する（アクティブレイヤーが開始前でも現在時刻が正しく進む）。

## 4. CLI / MCP における時刻出力と全レイヤー時刻軸適用

- **コマンド名と対象フィールドの確認**:
  - `specs/backlog.md` で `zvr info` と記されていた箇所は、現行仕様 `CLI-002` の **`zvr inspect`** である（`zvr info` というサブコマンドは存在しない）。
  - 時刻出力フォーマット変更の対象は **時刻フィールドのみ** とする（`bbox_min` / `bbox_max` / `scalar_range` / `parse_ms` / `elapsed_ms` / `scalar_mean` 等の非時刻数値は従来の数値フォーマットを維持）。
- **Decision（時刻フォーマット）**:
  - 有限値: `is_f32` が真なら `@as(f32, @floatCast(v))` を `{d}` で出力、偽なら `v`（`f64`）を `{d}` で出力（JSON では数値リテラル、テキストでも同じ文字列）。
  - 非有限値: `NaN` → `"nan"`、`+Inf` → `"inf"`、`-Inf` → `"-inf"`（JSON ではダブルクォート付き文字列、テキストではクォートなし）。
- **Decision（全レイヤー `--time-var` / `zvr_set_time_variable`）**:
  - 単一レイヤー時は従来と同一（数値インデックス指定も従来通り受理）。
  - 複数レイヤー時は、指定名がどのレイヤーの基本軸にも無ければ全レイヤーに `scanTimeSources` を走らせた上で検索し、**1 レイヤー以上が持っていれば `applyTimeAxisByName` で全レイヤーに一括適用して成功**、全レイヤーに無ければエラー（CLI は終了コード `2`、MCP はツールエラー）とする。
  - `zvr_set_time_variable` の応答 JSON（`active_time_variable`・`kind`・`time_range`・`time_variable`）は、指定軸を持つ最初のレイヤー（および一致レイヤー全体の `[min_start, max_end]`）から構築し、レイヤー 0 が該当軸を持たない場合でも破綻しないようにする。

## 5. GUI の Y・Z ナッジ配置と既存ピンテスト互換

- **調査結果**:
  - CLI（`--layer-offset <i>:<dx>,<dy>,<dz>`）と MCP（`zvr_configure_layer` の `offset: [dx, dy, dz]`）は既に 3 軸対応済み。
  - `src/ui/studio_overlay.zig` の既存テスト（`:15206` `t061CountKind(&overlay, .layer_offset_nudge) == 2`、`:19566` `WidgetId.at(.layer_offset_nudge, 1)` → `layer_nudge_offset_x`）が `.layer_offset_nudge` の個数とインデックスを固定検証している。
- **Decision**:
  - 既存の `.layer_offset_nudge`（`-X` / `+X`）および `UiAction.layer_nudge_offset_x` はそのまま維持する。
  - 新規に `WidgetKind.layer_offset_nudge_y`・`WidgetKind.layer_offset_nudge_z` と `UiAction.layer_nudge_offset_y`・`UiAction.layer_nudge_offset_z` を追加し、左パネル「位置調整」セクション内の「X のずらし」の直下に「Y のずらし」（`-Y` / `+Y`）・「Z のずらし」（`-Z` / `+Z`）を同じ `active == null` 無効化条件・同じ移動量（`bbox.diagonal() * 0.25`、未読込時 `0.5`）で並べる。
  - 「比較設定」セクション内の「色の範囲」の下に「時刻の同期」セグメントボタン（`WidgetKind.compare_time_sync`、`ステップ` / `時刻`、`cmp_off` 無効化条件、`UiAction.set_time_sync`）を追加する。

## 6. Quint 形式検証モデルの範囲（憲章 III）

- **調査結果**:
  - 既存の 9 モデル（`specs/001`〜`specs/015` の `.qnt`）は変更禁止の資産として維持されている。
  - `018` では「和集合タイムライン・floor 解決・開始前非表示・可視切替によるタイムライン再計算・同期モード切替時の境界安全性」という新しい状態遷移が入る。
- **Decision**:
  - 新規に `specs/018-time-and-layers/time_sync.qnt` を作成し、以下の不変条件を `quint run` および `quint verify`（Apalache）で検証する：
    1. `timelineBoundsInv`: どの遷移後も `global_total_steps >= 1` かつ `0 <= global_step < global_total_steps`。
    2. `atLeastOneActiveInv`: `time_value` モードで有限時刻を持つ可視レイヤーが 1 つ以上あるとき、任意の `global_step` で少なくとも 1 つの可視レイヤーは「開始前非表示」にならない。
    3. `floorMonotonicInv`: 各可視レイヤーについて、`global_step` が増えたとき解決結果が「開始前 → 有効ステップ `s0 <= s1`」と単調非減少になる（単調時刻列に対して逆行しない）。
    4. `paneCountStabilityInv`: Side-by-Side のペイン数は開始前非表示の有無に依存せず `max(1, visible_layer_count)` で一定。
