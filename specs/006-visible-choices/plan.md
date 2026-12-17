# Implementation Plan: 値の選択肢を並べて見せる（`006-visible-choices`）

**Spec**: `specs/006-visible-choices/spec.md`

**Baseline**: コミット `2d45750`

## Summary

押すたびに値が移る 6 か所の GUI 操作を、選択肢をすべて並べて押した値に決める形（UI-024）に置き換える。値の型・既定・CLI・MCP は変えない。

## Technical Context

- 言語と版: Zig 0.17.1（憲章 I）。ビルドと試験は `p3-dev` の Docker で行う。
- 変えるファイル: `src/ui/studio_overlay.zig`（ウィジェット・当たり判定・描画・`UiAction`）、`src/render/vk_context.zig`（`UiAction` の適用・スクリーンショットの場面）、`src/data/layer_manager.zig`（識別色をパレットの番号で決める関数）。
- 試験: `zig build test`、オフスクリーン PNG（`P3_UI_SCREENSHOT_DIR`）、5 つのクロスビルド。

## Constitution Check

- I（Zig 単一・FFI 境界ゼロ）: 変えない。
- III（検証ゲート）: 状態の並行制御は変えないため、Quint のモデルは変えない。`zig build test` と Vulkan の validation を通す。
- VI（3 OS）: OS 依存の処理は変えない。5 つのクロスビルドを通す。

## Design

1. ツールバー: `ToolbarKind.toggle_theme` を `theme_dark` と `theme_light` の 2 つに分ける。押すと `.set_theme = .dark` / `.light` を返す。今のテーマ側を選択状態のピルで描く。
2. ［表示設定］: `WidgetKind.theme_toggle` を、番号付き（`WidgetId.at(.theme_choice, k)`、`k` = 0: ダーク、1: ライト）の 2 つのピルにする。
3. アプリ内ピッカー: `picker_sort` を、番号付き（`k` = 0: 更新日時、1: 名前）の 2 つのピルにする。押すと `setPickerSortOrder` で決める（同じ値なら何もしない）。
4. レイヤーの行: 高さを 86px から 114px にし、4 行目を足す。
   - 3 行目: 配色モード「スカラー」「単色」の 2 つのピルと、識別色 6 色の見本。
   - 4 行目: 不透明度「100%」「70%」「45%」「25%」の 4 つのピル、今の値が 4 つのどれでもないときの百分率、［-X］［+X］。
   - `UiAction` は `layer_set_color_mode`・`layer_set_tint`（パレットの番号）・`layer_set_opacity`（値）に置き換え、`layer_toggle_color_mode`・`layer_cycle_tint`・`layer_cycle_opacity` を削る。
   - `LayerManager.cycleTint` を `setTintPaletteIndex` に置き換える。識別色を選んだときは配色モードも `solid_tint` にする（今の動作を引き継ぐ）。
5. スクリーンショットの場面: 不透明度 `0.45`（LAYER-AC06）と単色ティントを、新しい選択肢を押す経路で作る。

## Risks

- ツールバーが 32px ほど広がる。1024px の窓でも方位ギズモに重ならないことを、既存のツールバーの試験で確かめる。
- レイヤーの行が高くなり、表示できる行数が減る。スクロールはそのまま使える。
