# Tasks: 018 時刻とレイヤーの扱い

**Input**: `specs/018-time-and-layers/{spec.md, plan.md, research.md, data-model.md, contracts/cli-mcp-gui.md, quickstart.md}`
**Branch**: `018-time-and-layers`

---

## Phase 1: ベースライン確認と Quint 形式検証（憲章 III・US1）

- [x] T001 ベースラインの `zig build test --summary all` を実行して全件通過を確認し、既存 9 個の `.qnt` ファイル（`specs/001`〜`specs/015`）が無変更であることを確認する。根拠: 憲章 III、V
- [x] T002 `specs/018-time-and-layers/time_sync.qnt` を作成し、`quint run --invariant=allInvariants --max-samples=2000` および Apalache `quint verify --invariant=allInvariants --max-steps=8` で 4 不変条件（`timelineBoundsInv`・`atLeastOneActiveInv`・`floorMonotonicInv`・`paneCountStabilityInv`）と到達 witness を検証する。根拠: 憲章 III、FR-001、`research.md` 6 節

---

## Phase 2: コア層 — `LayerManager` の時刻同期と 3 軸ナッジ（US1・US3）

- [x] T003 [US1] `src/mesh/layer_manager.zig` に `TimeSyncMode`、`ComparisonConfig.time_sync`、`canonicalTimeValue`（`Float32` 最短十進往復正規化）、`Layer.pre_start_hidden`、`time_timeline`（`rebuildTimeTimeline` / `setTimeSyncMode` / `timelineTimeAt` / `resolveLocalStep` / `globalTotalSteps` / `stepForTimeSyncSwitch`）、開始前レイヤーの `unifiedVisibleScalarRange` / `unionVisibleShiftedBBox` 除外、および `planSlotSync` の開始前非表示反映を実装し、単体テスト（和集合・floor・開始前非表示・末尾保持・`Float32`/`Float64` 同値・欠損レイヤー・NaN・モード切替最近傍）を追加する。根拠: FR-001、SC-001、`data-model.md` 1 節
- [x] T004 [P] [US3] `src/mesh/layer_manager.zig` に `nudgeOffsetAxis(index, axis: u2, delta: f32)` を追加（既存の `nudgeOffsetX` はラッパ維持）し、3 軸ナッジと `resetLayerOffsets` の単体テストを追加する。根拠: FR-004、SC-003、`data-model.md` 1.3 節

---

## Phase 3: CLI 層 — 時刻非丸め・非有限 JSON・全層 `--time-var`・`--time-sync`（US1・US2）

- [x] T005 [P] [US2] `src/cli/commands.zig` に `writeTimeText` / `writeTimeJson` を追加し、`zvr inspect`（単一ステップ・`--all-steps`・テキスト・JSON）の時刻フィールドを非丸め（`Float32` 由来は `f32` 精度）・非有限値 JSON `"nan"`/`"inf"`/`"-inf"`（テキスト `nan`/`inf`/`-inf`）に変更する（非時刻数値フィールドは維持）。関連テストを追加・更新する。根拠: FR-003、SC-002、`contracts/cli-mcp-gui.md` 1.3 節
- [x] T006 [US1] [US2] `src/cli/flags.zig` と `src/cli/commands.zig` に `--time-sync <step|time>`（`step_index`/`time_value` も受理）を追加し、複数レイヤーの `export` / `view` における `--time-var` を全レイヤー名前一致適用（1 層以上一致で成功、全層不一致で終了コード 2）へ変更する。契約テストを追加する。根拠: FR-001、FR-002、SC-002、`contracts/cli-mcp-gui.md` 1.1〜1.2 節

---

## Phase 4: MCP 層と書き出し — 時刻 JSON・全層時刻軸・`time_sync`・時系列書き出し（US1・US2）

- [x] T007 [P] [US2] `src/mcp/dataset_summary.zig` と `src/mcp/server.zig` に `writeJsonTime` を追加し、MCP の全時刻フィールド（`time_value`・`step_time`・`time_range.start`・`time_range.end` 等）を非丸め（`Float32` 精度対応）・非有限値 `"nan"`/`"inf"`/`"-inf"` に変更する（`scalar_mean`・`elapsed_ms` 等の非時刻数値は `finiteF64` 維持）。既存テストの更新と新規契約テストを追加する。根拠: FR-003、SC-002、`contracts/cli-mcp-gui.md` 2.1 節
- [x] T008 [US1] [US2] `src/mcp/server.zig` の `zvr_set_time_variable` および `time_variable` 処理を全レイヤー適用（1 層以上一致で成功・統合 `time_range` 返却・全層不一致でツールエラー）に拡張し、`zvr_configure_comparison` に `time_sync` 入出力を追加してテストを追加する。根拠: FR-001、FR-002、SC-002、`contracts/cli-mcp-gui.md` 2.2〜2.3 節
- [x] T009 [US1] `src/media/video_exporter.zig` の複数レイヤー時系列書き出しが `time_value` 同期（統合タイムライン長・`resolveLocalStep`・開始前非表示スロットの非描画）で正しく動作することを確認・必要修正し、テストを追加する。根拠: FR-001、SC-001

---

## Phase 5: GUI 層 — Y/Z ナッジ・時刻同期 UI・開始前空ペイン・再読み込みトースト（US1・US3・US4）

- [x] T010 [US1] [US3] `src/ui/ui_state.zig` と `src/ui/studio_overlay.zig` に `WidgetKind.{layer_offset_nudge_y, layer_offset_nudge_z, compare_time_sync}` と `UiAction.{layer_nudge_offset_y, layer_nudge_offset_z, set_time_sync}` を追加する。左パネル「位置調整」に Y±・Z± ナッジ（既存 `.layer_offset_nudge` 2 個固定を維持）、「比較設定」に「時刻の同期」（`ステップ` / `時刻`、`cmp_off` 無効化規約）を配置し、開始前レイヤーの比較サマリ `t=—` 表示とオーバーレイテストを追加する。根拠: FR-001、FR-004、SC-003、`contracts/cli-mcp-gui.md` 3.1〜3.2 節
- [x] T011 [US1] [US3] `src/studio/studio_host.zig` の `studioWorkerRun`・`studioWorkerMaybePrefetch`・`reloadFolderLayers`・`handleStudioAction`・再生バー表示を更新し、`resolveLocalStep`・開始前非表示（目アイコン ON 維持・Side-by-Side 空ペイン・比較サマリ `t=—`・統一スケール/BBox 除外）・モード切替時の最近傍時刻位置引継ぎ・再生バー統合時刻・Y±/Z± ナッジ（断面スライス連動）を実装してテストを追加する。根拠: FR-001、FR-004、SC-001、SC-003、`data-model.md` 3 節
- [x] T012 [P] [US4] `src/studio/studio_host.zig` の `reloadFolderLayers` 成功トーストを単一・複数レイヤー問わず `<層名>: 再読み込みしました（<N> ステップ）…` 書式に統一し、既存の再読み込みトーストテストを更新・新規テストを追加する。根拠: FR-005、SC-004、`contracts/cli-mcp-gui.md` 3.3 節

---

## Phase 6: 総合検証と文書更新（SC-001〜SC-005・FR-006）

- [x] T013 [US1]〜[US4] `quickstart.md` の全検証項目（`zig build test --summary all`、`VK_LAYER_KHRONOS_validation` `validation_errors == 0`、`time_sync.qnt` + 既存 9 `.qnt` 無変更、5 ターゲットクロスビルド）を実行し、結果を「検証記録」に記入する。根拠: SC-001〜SC-005
- [x] T014 [P] `specs/current/spec.md`（外部仕様変更点: `CLI-002`・`DATA-004`・`DATA-005`・`LAYER-012`・`LAYER-013`・MCP 節）および `specs/backlog.md`（該当項目へ `（018 で実施、2026-12-20）` 追記、既存行削除なし）を更新する。根拠: FR-006

---

## 依存関係

- `T001` → `T002` → `T003`（`T004` は `T003` と並列可）
- `T003` → `T006`・`T008`・`T009`・`T011`
- `T005`・`T007`・`T012` は独立して並列可
- `T004`・`T010` → `T011`
- `T005`〜`T012` → `T013` → `T014`

---

## 検証記録（実装時に記入）

- **ベースライン試験（T001）**: `zig build test --summary all` 通過（`46/46 steps succeeded`、既存 `.qnt` 9 件無変更）。
- **Quint 検証（T002）**:
  - `quint run --invariant=allInvariants --max-samples=2000 specs/018-time-and-layers/time_sync.qnt`: `[ok] No violation found`（1,359 ms）
  - `quint run --invariant=witnessNoPreStartHidden --max-samples=500 specs/018-time-and-layers/time_sync.qnt`: 期待どおり反例検出（開始前非表示に到達可能、46 ms）
  - `quint verify --invariant=allInvariants --max-steps=8 specs/018-time-and-layers/time_sync.qnt`: `The outcome is: NoError` / `[ok] No violation found`（661,124 ms）
- **最終テスト・5 ターゲットクロスビルド（T013）**:
  - `zig build test --summary all`: exit 0、`Build Summary: 46/46 steps succeeded; 79/79 tests passed`（キャッシュ済みモジュール含め全件緑: `mesh` 72/72、`render` 41/41、`media` 88/88、`ui` 241/241、`cli` 35/35、`studio` 124/124、`mcp` 41/41、root 1/1。Vulkan validation error 0 件）。
  - 既存 9 `.qnt` ファイル無変更確認: `git diff --name-only specs/` で変更は `018-time-and-layers`・`current/spec.md`・`backlog.md` のみ。
  - 5 ターゲットクロスビルド（`x86_64-linux` / `aarch64-linux` / `x86_64-windows` / `aarch64-macos` / `x86_64-macos`）: すべて exit 0（約 60 秒）。
  - なお `src/mcp/server.zig` の `sc011_3ToolsListHash` では `018` 追加の `time_sync` と説明文、`src/cli/commands.zig` の `sc011_3NormalizeAlloc` では `--time-sync <step|time>` をそれぞれ正規化し、010 ベースラインハッシュが維持されることを確認。`src/ui/studio_overlay.zig` の `SC-008-5` / `SC-009-8` ハッシュは左パネルの意図的な UI 追加分のみ更新、`SC-011-1` テーブルには新規 3 `UiAction` を追加。
