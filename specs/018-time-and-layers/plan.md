# Implementation Plan: 018 時刻とレイヤーの扱い

**Branch**: `018-time-and-layers` | **Date**: 2026-12-20 | **Spec**: [spec.md](./spec.md)

**Input**: `specs/018-time-and-layers/spec.md`

## Summary

複数レイヤー比較と時刻扱いの残り課題 5 点を一括で解決する。

1. **時刻値同期再生（FR-001）**: 従来のステップ番号同期（既定 `step_index`）に加え、全可視レイヤーの有限時刻の昇順和集合（`Float32` 由来時刻の丸め誤差を吸収）でそろえる `time_value` モードを追加する。各レイヤーは floor（末尾保持）でステップを選び、先頭時刻より前の「開始前」では目アイコン ON・Side-by-Side 空ペイン・比較サマリ `t=—` のまま 3D 非描画とし、統一カラースケールと統合 BBox から除外する。切替時はアクティブレイヤー現在時刻の最近傍位置へ移し、再生バーには統合時刻を表示する。
2. **CLI / MCP の全レイヤー時刻軸適用（FR-002）**: `--time-var` および `time_variable` / `zvr_set_time_variable` を GUI と同じく全レイヤーへの名前一致適用に統一する（1 層以上一致で成功、全層不一致でエラー）。
3. **時刻値の非丸め出力と JSON 非有限値表現（FR-003）**: `zvr inspect`（テキスト・JSON）と MCP JSON の時刻フィールドで固定 6 桁丸めと暗黙の `0` 変換を廃止し、有限値はデータ精度（`Float32` 由来は `f32` 精度）、非有限値は JSON で `"nan"` / `"inf"` / `"-inf"` 文字列として出力する。
4. **GUI の Y・Z ナッジ（FR-004）**: 左パネル「位置調整」に `-Y` / `+Y`・`-Z` / `+Z` ナッジを追加し、［ずらしを元に戻す］・断面スライス・既存の CLI/MCP 3 軸オフセットと一貫させる。
5. **再読み込みトーストの層名表示（FR-005）**: 単一・複数レイヤーを問わず `<層名>: 再読み込みしました（<N> ステップ）…` の書式に統一する。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Zig 標準ライブラリのみ（新規外部依存なし）。

**Storage**: 設定ファイル等の変更なし。

**Testing**: `quint`（新規 `specs/018-time-and-layers/time_sync.qnt` の `run` + Apalache `verify`、既存 9 モデル無変更）、`zig build test --summary all`（llvmpipe、`VK_LAYER_KHRONOS_validation`、`spirv-val`）、5 ターゲットクロスビルド。

**Target Platform**: Linux（`x86_64`・`aarch64`）、Windows（`x86_64`）、macOS（`aarch64`・`x86_64`）。すべて OS 非依存層での変更。

**Project Type**: デスクトップ GUI アプリ・CLI・MCP サーバ（単一実行ファイル `zvr`）

**Performance Goals**:
- `time_timeline` の構築・ソートはレイヤー構成変更・時刻軸変更・同期モード切替時のみ実行し、毎フレーム描画時の動的ヒープ確保は 0 回を維持する（憲章 II）。
- 起動時間（憲章 IV の 0.2 秒）への追加コスト 0。

**Constraints**:
- 既存の `specs/001`〜`specs/015` の `.qnt` ファイルは一切編集しない。
- `src/ui/studio_overlay.zig` の既存ウィジェット数・インデックス検証テスト（`.layer_offset_nudge` 2 個固定、`compare_ids` の 1 レイヤー時 Disabled 規約）を壊さないよう、Y/Z ナッジと時刻同期セグメントは独立の `WidgetKind` として追加する（`research.md` 5 節）。
- 非時刻数値フィールド（`bbox`・`scalar_range`・`scalar_mean`・`parse_ms`・`elapsed_ms`）の JSON 型・フォーマットは変更しない（`contracts/cli-mcp-gui.md`）。

**Scale/Scope**:
- 変更ファイル: `src/mesh/layer_manager.zig`、`src/cli/flags.zig`、`src/cli/commands.zig`、`src/mcp/dataset_summary.zig`、`src/mcp/server.zig`、`src/media/video_exporter.zig`、`src/ui/ui_state.zig`、`src/ui/studio_overlay.zig`、`src/studio/studio_host.zig`。
- 新規ファイル: `specs/018-time-and-layers/time_sync.qnt`（および設計文書一式）。
- 更新文書: `specs/current/spec.md`、`specs/backlog.md`。

## Constitution Check

*GATE: Phase 0 の前に確認し、Phase 1 設計後に再確認する。*

- **I（Zig 単一言語・FFI 境界ゼロ）**: 適合。100% 純 Zig コードのみで完結。
- **II（明示的メモリ制御と SoA）**: 適合。`LayerManager.time_timeline` は明示的 `Allocator` で管理し `deinit` で解放する。メッシュ SoA バッファは一切複製・変更しない。
- **III（形式検証・ファジング・Vulkan 検証ゲート — NON-NEGOTIABLE）**: 適合。
  - **Quint**: 時刻値同期（和集合・floor・開始前非表示・モード切替・ペイン数安定性）の不変条件を `specs/018-time-and-layers/time_sync.qnt` として新規作成し、`quint run` と `quint verify` で検査する。既存 9 モデルは無変更を維持する。
  - **ファジング**: ファイルパーサのバイナリ走査自体は変更しない。既存の fuzz テストがすべて通ることを確認する。
  - **Vulkan**: シェーダ変更なし。開始前非表示スロットの制御を含め `VK_LAYER_KHRONOS_validation`（`validation_errors == 0`）をテストで確認する。
- **IV（0.2 秒起動・CLI ファースト）**: 適合。GUI と同じ時刻値同期・全レイヤー時刻軸適用を CLI（`--time-sync`・`--time-var`）と MCP でも提供する。
- **V（Spec Kit ループ）**: 適合。`spec.md`（精査＋Clarifications 確定）→ `plan.md` / `research.md` / `data-model.md` / `contracts/` / `quickstart.md` → `tasks.md` → Quint 検証 → Zig 実装 → テスト検証の順を厳守する。
- **VI（3 OS クロスプラットフォーム）**: 適合。変更はすべて OS 非依存モジュールに閉じ、5 ターゲットクロスビルド通過を完了ゲートとする。

違反なし（Complexity Tracking は空）。

**Phase 1 設計後の再確認（2026-12-20）**: `research.md`・`data-model.md`・`contracts/cli-mcp-gui.md`・`quickstart.md` 作成後も上記 6 原則すべてに適合していることを確認した。

## Project Structure

### Documentation (this feature)

```text
specs/018-time-and-layers/
├── spec.md                      # 精査・確定済み仕様
├── plan.md                      # この文書（実装計画）
├── research.md                  # Phase 0: Float32 正規化・開始前非表示・UI 互換・Quint 範囲
├── data-model.md                # Phase 1: 型・状態・メソッド定義
├── quickstart.md                # Phase 1: 検証コマンド手順
├── contracts/
│   └── cli-mcp-gui.md           # Phase 1: CLI / MCP / GUI インターフェース契約
├── checklists/
│   └── requirements.md          # 仕様品質チェックリスト
├── time_sync.qnt                # 実装フェーズ冒頭で作成・verify する Quint モデル
└── tasks.md                     # 次ステップ（tasks フェーズ）で確定するタスク一覧
```

### Source Code (repository root)

```text
src/
├── mesh/
│   └── layer_manager.zig        # TimeSyncMode, canonicalTimeValue, time_timeline, resolveLocalStep, pre_start_hidden, nudgeOffsetAxis
├── cli/
│   ├── flags.zig                # --time-sync <step|time> 解析
│   └── commands.zig             # inspect 時刻非丸め/"nan"/"inf", 複数層 --time-var 全層適用, --time-sync 配線
├── mcp/
│   ├── dataset_summary.zig      # writeJsonTime ヘルパ
│   └── server.zig               # 時刻 JSON 非丸め/"nan"/"inf", zvr_set_time_variable 全層適用, zvr_configure_comparison.time_sync
├── media/
│   └── video_exporter.zig       # 時系列書き出しでの resolveLocalStep / 開始前非表示スロット対応確認
├── ui/
│   ├── ui_state.zig             # UiAction.{set_time_sync, layer_nudge_offset_y, layer_nudge_offset_z}
│   └── studio_overlay.zig       # 左パネル Y/Z ナッジ行, 比較設定「時刻の同期」セグメント, 開始前レイヤー t=— 表示
└── studio/
    └── studio_host.zig          # worker / UI スレッドでの resolveLocalStep・開始前非表示・再生バー統合時刻・Y/Z ナッジ・再読み込みトースト層名
```

**Structure Decision**: 既存のモジュール境界（`mesh` / `cli` / `mcp` / `media` / `ui` / `studio`）をそのまま維持し、新規ソースファイルは追加しない。単体・統合テストは各ファイルの既存 `test` セクション末尾に追加する。

## Complexity Tracking

違反はないため該当なし。
