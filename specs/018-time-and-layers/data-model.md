# Data Model: 018 時刻とレイヤーの扱い

**Date**: 2026-12-20 | **Spec**: [spec.md](./spec.md) | **Research**: [research.md](./research.md)

## 1. `src/mesh/layer_manager.zig`

### 1.1 `TimeSyncMode` と `ComparisonConfig`

```zig
pub const TimeSyncMode = enum {
    /// 既定: ステップ番号で同期 (`clampLocalStep`)
    step_index,
    /// 時刻値の昇順和集合で同期 (floor + 開始前非表示 + 末尾保持)
    time_value,
};
```

- `ComparisonConfig` に `time_sync: TimeSyncMode = .step_index` を追加する。

### 1.2 `Layer` と `LayerStats` の拡張

- `Layer`:
  - `pre_start_hidden: bool = false` — 現在の `global_step` において `time_value` 同期の「開始前」により 3D 描画対象外であることを示す実行時フラグ（`Layer.visible` とは独立）。
- `LayerStats`:
  - 既存の `step_time_missing: bool = false` を、軸欠損時だけでなく「開始前非表示」時の比較サマリ `t=—` 表示にも用いる（または `pre_start_hidden: bool = false` を併設し、表示側で `step_time_missing or pre_start_hidden` のとき `t=—` とする）。

### 1.3 `LayerManager` のタイムライン状態と操作

- 追加フィールド:
  - `time_timeline: std.ArrayList(f64) = .empty` — `time_sync == .time_value` 時の正規化済み昇順ユニーク時刻列（`deinit` で解放）。
- 追加・更新メソッド:
  - `pub fn canonicalTimeValue(t: f64, is_f32: bool) f64`
  - `pub fn rebuildTimeTimeline(self: *LayerManager, gpa: std.mem.Allocator) error{OutOfMemory}!void`
  - `pub fn setTimeSyncMode(self: *LayerManager, gpa: std.mem.Allocator, mode: TimeSyncMode) error{OutOfMemory}!void`
    - 切替前のアクティブレイヤー表示時刻（またはローカルステップ）から最近傍の新 `global_step` を算出して引き継ぐ。
  - `pub fn timelineTimeAt(self: *const LayerManager, global_step: u32) ?f64`
    - `time_value` モードかつ和集合が非空のとき `T[min(global_step, T.len - 1)]` を返す（再生バー表示用）。
  - `pub fn resolveLocalStep(self: *const LayerManager, index: usize, global_step: u32) ?u32`
    - 開始前のときのみ `null`、それ以外は表示すべきローカルステップ `0..step_count-1` を返す。
  - `pub fn globalTotalSteps(self: *const LayerManager) u32`
    - `time_value` かつ和集合が非空なら `@intCast(T.len)`、それ以外は `max(1, max_i stepCount_i)`。
  - `pub fn unifiedVisibleScalarRange(self: *const LayerManager) ?soa.ScalarRange`
    - `layer.visible and !layer.pre_start_hidden` のレイヤーのみを集計対象とする。
  - `pub fn unionVisibleShiftedBBox(self: *const LayerManager) soa.BoundingBox`
    - `layer.visible and !layer.pre_start_hidden` のレイヤーのみを集計対象とする。
  - `pub fn nudgeOffsetAxis(self: *LayerManager, index: usize, axis: u2, delta: f32) IndexError!void`
    - `axis`: `0` = X, `1` = Y, `2` = Z。既存の `nudgeOffsetX` は `nudgeOffsetAxis(index, 0, delta_x)` に委譲する。

### 1.4 `SlotSyncAction` / `planSlotSync`

- `planSlotSync` 内で `lm.resolveLocalStep(i, lm.global_step)` を評価：
  - `null`（開始前）のとき: `actions[i].visible = false`、`actions[i].needs_upload = false` とし、3D スロット描画を抑止する（Side-by-Side ペイングリッド自体は `lm.visibleLayerCount()` を使うため空ペインが残る）。
  - `step`（非 `null`）のとき: `actions[i].target_local_step = step`、`needs_upload = force_all_visible or (layer.uploaded_step != step)`。

---

## 2. `src/ui/ui_state.zig` / `src/ui/studio_overlay.zig`

- `UiAction` 追加バリアント:
  - `set_time_sync: layer_manager.TimeSyncMode`
  - `layer_nudge_offset_y: LayerOffsetNudge`
  - `layer_nudge_offset_z: LayerOffsetNudge`
  - ※ 既存の `layer_nudge_offset_x: LayerOffsetNudge` はそのまま維持。
- `WidgetKind` 追加バリアント:
  - `layer_offset_nudge_y`
  - `layer_offset_nudge_z`
  - `compare_time_sync`
- `PlaybackBarState` / `UiSnapshotState`:
  - `time_value` 同期中は `step_time` に統合タイムラインの現在時刻（`timelineTimeAt`）を設定し、`step_time_missing = false` とする。

---

## 3. `src/studio/studio_host.zig`

- `LayerWorkItem` / `LayerCommitEntry`:
  - `pre_start_hidden: bool = false` を保持。
  - `pre_start_hidden == true` の可視レイヤーは、メッシュ解析・GPU 転送をスキップし、コミット時に該当 GPU スロットの描画を無効化（または頂点 0 相当の非描画状態）にしつつ、`layer.pre_start_hidden = true`、`layer.stats.step_time_missing = true` を記録する。
- `reloadFolderLayers`:
  - 成功時のトースト追加文を単一・複数レイヤー問わず `"{s}: 再読み込みしました（{d} ステップ）"`（`lm.layers.items[idx].name`）に統一する。
