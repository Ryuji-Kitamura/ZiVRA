# Implementation Plan: 画面の日本語と折り返しを直す

**Branch**: `023-ja-wording-wrap` | **Date**: 2026-12-19（2026-12-20 に文節の切れ目と印を足して更新） | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/023-ja-wording-wrap/spec.md`

## Summary

2 つの仕事に分ける。

- 折り返し（US2、FR-006〜FR-010）: `wrapByEstimate` と `wrapByAdvance` の中身を、幅の測り方だけを差し替えられる 1 つの処理にまとめる。その処理に、行頭の禁止・行末の禁止・英数字の並びを切らない決まりを入れる（[contracts/line-break.md](contracts/line-break.md)）。呼び出し元 14 か所は変えない。
- 文節と印（US2、FR-012〜FR-015。2026-12-20 に足した）: BudouX の日本語のモデルを `assets/budoux/ja.json` に置き、ビルドのときに Zig の表にする。`wrapWith` の「切ってよい所」を 5 つの段（[contracts/line-break.md](contracts/line-break.md)）にし、段 1 に文節の切れ目と改行の印（U+200B）を入れる。切らない印（U+2060）と改行の印は、幅 0 で描かない。CLI・MCP・ログに出す所で印を除く。モデルとコーパスのライセンス文を `licenses/` と README に足す。
- 文言（US1・US3、FR-001〜FR-005・FR-011）: 利用者に見える日本語の文字列を、ファイルごとに洗い出して直す案を作る。案を 1 つの一覧（`wording.md`）にまとめて用語をそろえ、その一覧から、同じ文字列を使う所（コード・試験・現行仕様）をまとめて置き換える。

## Technical Context

**Language/Version**: Zig 0.17.1
**Primary Dependencies**: コードの依存は無い（標準ライブラリだけ。フォントは今の Gen Interface JP）。データとして BudouX の日本語のモデル `ja.json`（Apache-2.0、19,738 バイト）を同梱する。
**Storage**: N/A
**Testing**: `zig build test --summary all`（docker の `zvr-dev`、lavapipe）。折り返しは単体の試験と、乱数で作った文字列での性質の試験。文節は、公式の計算で作った期待値（`src/ui/testdata/phrases_ja.txt`）との一致の試験。
**Target Platform**: x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos
**Project Type**: デスクトップのアプリと CLI・MCP
**Performance Goals**: 折り返しは、今と同じく 1 フレームの中で済む。対象の文は数百字までなので、1 文字ずつ幅を足す今のやり方を保つ。文節の計算は、幅を超えた所の近くの切れ目だけをその場で計算する（1 つの切れ目につき、表を 13 回、二分探索で引く。表はいちばん大きいもので 233 項目）。
**Constraints**: CLI と MCP のプログラムが読む部分は変えない（FR-004）。行の数の上限と「…」の切り方は変えない（FR-009）。
**Scale/Scope**: 日本語を含む文字列の行が約 830 行（試験を含む）、折り返しの呼び出し元 14 か所。文節のモデルの表は 13 個・1,619 項目。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。文節の計算は Zig で書き、モデルは JSON のデータとして取り込む。ビルドのときの表の作成も Zig のプログラム。C や ICU の依存は入れない（research の R7・R9）。
- II（明示的なメモリ制御）: 適合。折り返しは今と同じく、呼び出し元が渡す固定の配列に行を書く。モデルの表はビルドのときに作る定数で、実行時の確保は無い。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 状態の移り変わりは変わらないので、モデルは作らない。今の 9 つはそのまま（`tools/quint-check.sh` で確かめる）。
  - ファジング: 折り返しに、乱数で作った文字列（日本語・英数字・括弧・句読点・空白・印を混ぜる）で、contracts の「守ること」1〜9 が成り立つことを見る試験を足す。
  - Vulkan: 描画は変えない。
- IV（0.2 秒の起動・CLI ファースト）: 適合。CLI のサブコマンドとフラグは変えない。日本語の文言だけが変わり、印は出力の前に除く（FR-015）。モデルは起動のときに解析しない（research の R9）。
- V（Spec Kit のループ）: 適合。spec → plan（この文書）→ tasks → 実装の順。
- VI（3 OS・OS 依存は薄い層に）: 適合。OS による分岐は増やさない。5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-19）**: `research.md`・`data-model.md`・`contracts/line-break.md`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

**2026-12-20 の更新の後の再確認**: research の R7〜R13 と、書き直した contracts・data-model・quickstart で、上の 6 つの判定は変わらない（I・II・III・IV の文を、文節と印に合わせて書き足した）。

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
src/ui/phrase_break.zig      # 文節の計算（BudouX の parse_boundaries と同じ計算）と、印を除く関数
src/ui/testdata/phrases_ja.txt # 文節の区切りの一覧（公式の計算の結果と、印のあと）
tools/budoux_table.zig       # ビルドのときに ja.json を Zig の表にするプログラム
assets/budoux/ja.json        # BudouX の日本語のモデル（固定の版）
build.zig                    # 表を作るプログラムを動かし、モジュールとして取り込む
src/font/ttf_rasterizer.zig  # 印の幅を 0 にする
src/ui/overlay_layout.zig    # estimateTextWidth で印の幅を 0 にする
licenses/                    # BudouX（Apache-2.0）と KNB コーパス（3 条項 BSD）のライセンス文
README.md                    # 「同梱しているもの」に BudouX を足す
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

**Structure Decision**: 折り返しの本体は、今の `wrapByEstimate` がある `overlay_logic.zig` に置く。文節の計算は、ほかの UI の処理から独立して試験できるよう `src/ui/phrase_break.zig` に分ける（2026-12-20）。

## Complexity Tracking

なし。
