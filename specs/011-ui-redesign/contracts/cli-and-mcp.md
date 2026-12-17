# Contract: CLI と MCP のグリッド床・境界ボックス（`011-ui-redesign`）

**Date**: 2026-12-14 | 対応する要件: spec の FR-012・FR-014、SC-011-3・SC-011-10。

---

## 1. CLI

### 1.1 指定

| 指定 | 意味 |
|---|---|
| `--grid-floor` | グリッド床を描く |
| `--no-grid-floor` | 描かない（既定） |
| `--bounding-box` | 境界ボックスを描く |
| `--no-bounding-box` | 描かない（既定） |

- 受け付けるサブコマンド: `view`（GUI の起動。「表示」メニューの最初の状態になる）、`view --headless`（`--out` の画像に描く）、`export`。
- 値は取らない。同じ組の指定が何度もあるときは、最後のものを使う。
- 指定しないときは、今と同じ出力（標準出力・標準エラー・終了コード・ファイル）になる。

### 1.2 使い方の文

`printUsage`（`src/cli/commands.zig:363`）の `view` と `export` の表示の指定の行（`:374`・`:382`）の後ろに、次を足す。

```text
           [--grid-floor|--no-grid-floor] [--bounding-box|--no-bounding-box]
```

使い方の文は、この 2 行（`view`・`export` に 1 行ずつ）だけ main から変わる。

---

## 2. MCP

### 2.1 `p3_set_display` の入力

入力スキーマ（`src/mcp/server.zig:2263`）の `properties` に足す:

```json
"grid_floor": {"type": "boolean", "description": "Draw a grid floor under the visible layers."},
"bounding_box": {"type": "boolean", "description": "Draw the bounding box of the visible layers."}
```

- 省いたときは、今の値のまま（ほかの項目と同じ）。サーバーを起こしたときの値は `false`。
- 真偽値でない値は、今のほかの項目と同じ形のエラー（`Invalid 'grid_floor' boolean`）。
- `p3_render_snapshot` と `p3_export_media` は、そのときの表示の設定で描く（引数は足さない）。

### 2.2 応答

`p3_set_display` と `p3_render_snapshot` の応答の `display`（`src/mcp/server.zig:1962` の `writeDisplayJson`）に、`grid_floor`・`bounding_box` をいつも出す（利用者の答え、2026-12-14）。

- 位置: 今の項目のいちばん後ろ（`active_scalar_range` の後。今の並びは `representation`・`theme`・`background`・`background_preset`・`bg_color_rgb`・`point_size`・`line_width`・（あれば）`line_width_effective`・`active_scalar`・`active_scalar_range`）に、`"grid_floor":<true|false>,"bounding_box":<true|false>` の順。
- 何も指定しない呼び出しでも出す（値は既定の `false`）。そのため、この 2 つのツールの応答は main から変わる（spec の FR-012 の例外）。
- `p3_export_media` の応答は変えない（`display` を返していないため）。

### 2.2.1 描くときの距離（FR-032）

- `p3_render_snapshot`・`p3_export_media` で描くとき、読み込み・`preset` で合わせた距離に、描く大きさ（並べて比較ではペイン）の縦横比の倍率 k(a) を掛ける（`plan.md` Design 1.1）。縦横比 0.9626 以上では倍率 1 で、画素は変わらない。それより縦長では画素が main から変わる（spec の FR-012 の例外）。
- `zoom` の意味（合わせた距離に対する倍率）と、入力スキーマは変えない。`p3_export_media` でも `zoom` は 1 回だけ効く（spec の FR-033。今は 2 回効いている）。`p3_render_snapshot` と `p3_export_media` の静止画は、同じ視点・大きさで同じ写り方になる。
- CLI の `p3 export` も同じ（既定の視点の距離に、書き出す大きさの k(a) を掛ける）。指定は増えない。

### 2.3 `tools/list`

`p3_set_display` の入力スキーマに 2 つの項目が増える。ほかのツールのスキーマは変わらない。

---

## 3. 描く物（3 つの入口で同じ）

- 決まりは `research.md` 4 節と `data-model.md` 3.3 節。
- 同じデータ・視点・大きさ・指定なら、GUI の書き出し・`p3 export`・`p3_export_media`・`p3_render_snapshot` の PNG の画素は一致する（SC-011-10）。
- SVG・Animated SVG では、線を要素にする。009 の vector の上限の要素数に数える。
