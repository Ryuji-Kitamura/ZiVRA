# Implementation Plan: 画面の日本語と折り返しを直す

**Branch**: `023-ja-wording-wrap` | **Date**: 2026-12-19 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/023-ja-wording-wrap/spec.md`

## Summary

2 つの仕事に分ける。

- 折り返し（US2、FR-006〜FR-010）: `wrapByEstimate` と `wrapByAdvance` の中身を、幅の測り方だけを差し替えられる 1 つの処理にまとめる。その処理に、行頭の禁止・行末の禁止・英数字の並びを切らない決まりを入れる（[contracts/line-break.md](contracts/line-break.md)）。呼び出し元 14 か所は変えない。
- 文言（US1・US3、FR-001〜FR-005・FR-011）: 利用者に見える日本語の文字列を、ファイルごとに洗い出して直す案を作る。案を 1 つの一覧（`wording.md`）にまとめて用語をそろえ、その一覧から、同じ文字列を使う所（コード・試験・現行仕様）をまとめて置き換える。

## Technical Context

**Language/Version**: Zig 0.17.1
**Primary Dependencies**: なし（標準ライブラリだけ。フォントは今の Gen Interface JP）
**Storage**: N/A
**Testing**: `zig build test --summary all`（docker の `zvr-dev`、lavapipe）。折り返しは単体の試験と、乱数で作った文字列での性質の試験。
**Target Platform**: x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos
**Project Type**: デスクトップのアプリと CLI・MCP
**Performance Goals**: 折り返しは、今と同じく 1 フレームの中で済む。対象の文は数百字までなので、1 文字ずつ幅を足す今のやり方を保つ。
**Constraints**: CLI と MCP のプログラムが読む部分は変えない（FR-004）。行の数の上限と「…」の切り方は変えない（FR-009）。
**Scale/Scope**: 日本語を含む文字列の行が約 830 行（試験を含む）、折り返しの呼び出し元 14 か所。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。新しい依存も外部の呼び出しも無い。
- II（明示的なメモリ制御）: 適合。折り返しは今と同じく、呼び出し元が渡す固定の配列に行を書く。新しい確保は無い。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 状態の移り変わりは変わらないので、モデルは作らない。今の 9 つはそのまま（`tools/quint-check.sh` で確かめる）。
  - ファジング: 折り返しに、乱数で作った文字列（日本語・英数字・括弧・句読点を混ぜる）で決まりが守られることを見る試験を足す。
  - Vulkan: 描画は変えない。
- IV（0.2 秒の起動・CLI ファースト）: 適合。CLI のサブコマンドとフラグは変えない。日本語の文言だけが変わる（spec の Assumptions）。
- V（Spec Kit のループ）: 適合。spec → plan（この文書）→ tasks → 実装の順。
- VI（3 OS・OS 依存は薄い層に）: 適合。OS による分岐は増やさない。5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-19）**: `research.md`・`data-model.md`・`contracts/line-break.md`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

## Project Structure

### Documentation (this feature)

```text
specs/023-ja-wording-wrap/
├── plan.md              # この文書
├── research.md          # 調べたことと決めたこと
├── data-model.md        # 折り返しの文字の種類と、文言の一覧の形
├── quickstart.md        # 確かめ方
├── wording.md           # 直した文言の一覧（FR-005。実装のときに作る）
├── contracts/
│   └── line-break.md    # 折り返しの決まり
└── tasks.md             # /speckit-tasks で作る
```

### Source Code (repository root)

```text
src/ui/overlay_logic.zig     # 折り返しの本体（wrapWith）と wrapByEstimate、決まりの試験
src/ui/studio_overlay.zig    # wrapByAdvance を wrapWith の上に載せ替える。文言
src/ui/help_texts.zig        # 文言（ヘルプ）
src/ui/overlay_texts.zig     # 文言
src/ui/menu_model.zig        # 文言（メニュー）
src/ui/toolbar_model.zig     # 文言（ツールバー）
src/ui/ui_state.zig          # 文言（確かめの画面など）
src/studio/studio_host.zig   # 文言（トースト・エラー）
src/media/video_exporter.zig # 文言（書き出しの警告と失敗）
src/cli/commands.zig         # 文言（CLI の日本語の部分）
src/mcp/server.zig           # 文言（MCP の日本語の部分）
src/platform/*.zig ほか      # 文言（残りの 8 ファイル）
specs/current/spec.md        # 引いている文言と、末尾の「main からの変化」の節
```

**Structure Decision**: 新しいファイルは作らない。折り返しの本体は、今の `wrapByEstimate` がある `overlay_logic.zig` に置く。

## Complexity Tracking

なし。
