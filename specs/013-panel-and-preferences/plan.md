# Implementation Plan: パネルの整理と環境設定（`013-panel-and-preferences`）

**Branch**: `013-panel-and-preferences`（ブランチは作らず master で進める） | **Date**: 2026-12-18 | **Spec**: `specs/013-panel-and-preferences/spec.md`

**Input**: `specs/013-panel-and-preferences/spec.md`。調べたことと決めた理由は `research.md`、型と状態は `data-model.md`、画面の決まりは `contracts/gui-behavior.md`、確かめ方は `quickstart.md`。

**Baseline**: 2026-12-18 の作業ツリー（012 の実装がすべて乗ったもの）。行番号はこの作業ツリーのもの。試験は 744 件（012 の最後の通し、`744/744 tests passed`）。

## Summary

左右のパネルを、参考画像の形に置き直す。左は「何を見るか」（データ・レイヤー・比較）、右は「選んでいるレイヤーをどう見せるか」（インスペクタ・解析）にする。今の小さな「設定」カードを、分類つきの環境設定の画面（モーダル）に置き換え、今ある設定だけを並べる。新しい設定の仕組み（保存など）は今回は入れない（`specs/backlog.md`）。

- **左パネル**: 見出し「データ・レイヤー」。上から、比較の表示（重ね合わせ・並べて比較）、［+ ファイル追加］［+ フォルダ追加］、レイヤーの一覧（行は目・識別色の丸・名前・頂点とセルの数・［×］）、「位置調整」、「比較設定」。行の下に設定を開く作りをやめる。
- **右パネル**: 見出し「インスペクタ・解析」。「選択中のレイヤー設定」（表示モード・変数・カラー・カラーマップ・不透明度・点と線）、「断面」、「解析・集計」（比較サマリの入り切り）。
- **表示モード**: 全体の既定（`vk.display.representation`）を GUI から変えなくする。右パネルの「自動・面・線・点」は、選んでいるレイヤーの値（今の左の「表現」と同じ `layer_set_representation`）だけを変える（`research.md` 1 節）。
- **新しい部品**: ドロップダウン（変数・時間変数）と、部品に重ねたときのツールチップ（「？」を減らす代わり）。どちらも今の fps のポップアップと「？」の説明の仕組みを広げて作る（`research.md` 3・4 節）。
- **環境設定の画面**: 新しいモーダル。分類は一般・表示・再生・ショートカット。値は今の状態そのもので、新しく保存しない（`research.md` 5 節）。
- **細部**: 再生バーの時間変数をドロップダウンにする。「表示」メニューに「比較サマリを表示」を足す。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig の標準ライブラリ。新しい外部の依存は足さない。

**Storage**: N/A（環境設定の値は、今と同じく起動の間だけメモリに持つ）

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、`quint`（新しい `ui_shell.qnt`（013 版）と、今の 7 つのモデル）、5 つのクロスビルド。画面の確かめは、012 と同じく WSLg の上で ReleaseFast の p3 を動かし、画面写真を撮る。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: 新しい目標は無い。描く部品の数は、今の左パネルの展開した状態と同じくらい（`research.md` 7 節）。

**Constraints**:

- shader と SPIR-V は変えない。
- 書き出しの画素は変えない（パネルは書き出しに写らない。比較サマリとカラーバーの置き場所も変えない。`research.md` 6 節）。例外は、GUI でレイヤーが 1 つのときの SVG の書き出しで、レイヤーの表示モードを「自動」以外にした場合（今は全体の既定で描いていて、画面と合わない。`research.md` 1.2 節）。
- CLI・MCP の出力と既定は変えない。例外は、MCP で最初のレイヤーの表現を変えたときの SVG（PNG と同じになる。`research.md` 1.2 節）と、`p3 view --repr` の値の当て先（全体の既定 → 最初のレイヤー。`research.md` 1.3 節。2026-12-18 に利用者が案 A と答えた）。
- 起動の時間（憲章 IV の 0.2 秒）に効く処理は足さない。

**Scale/Scope**: `src/` の変わるファイルは 8 つの見込み（下の Project Structure）。新しいファイルは無い。画面のハッシュの試験の多くが変わる（`research.md` 7 節）。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。新しい外部の呼び出しは無い。
- II（明示的なメモリ制御）: 適合。新しい部品は、今の描画の確保（フレームごとの頂点の配列）の中で描く。ドロップダウンの項目は、今の `catalog` の配列を指すだけで写さない。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 011 の `ui_shell.qnt` は、設定を「カード」として持っている。013 で設定がモーダルになり、ドロップダウンが 2 つ増えるので、013 版のモデルを作る（下の「Quint のモデルの要否」）。今の 7 つのモデルは書き換えず、今のまま通ることを確かめる。
  - ファジング: 壊れた入力を読むパーサ・解凍器は足さない・変えない。
  - Vulkan: shader は変えない。新しい画面（両方のパネル、環境設定の 4 つの分類、2 つのドロップダウン）を `validation_errors: 0` の試験に入れる。
- IV（0.2 秒の起動・CLI ファースト）: 適合。起動の処理には何も足さない。CLI・MCP は変えない（`--repr` の当て先を除く）。
- V（Spec Kit のループ）: 適合。spec → 利用者の答え（Q1〜Q3 すべて案 A）→ plan（この文書）→ tasks → 実装の順で進める。
- VI（3 OS・OS 依存は薄い層に）: 適合。変わるのは OS に依存しない UI の層だけ。5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-18）**: `research.md`・`data-model.md`・`contracts/`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

### Quint のモデルの要否

013 版の `specs/013-panel-and-preferences/ui_shell.qnt` を作る。011 の `specs/011-ui-redesign/ui_shell.qnt` を写して、次の 3 点だけを変える。011 のファイルは書き換えない（経緯として残す）。

- `CmdSettings` は、カード（`settings_card`）でなく、モーダル（`Preferences`）を開く。設定カードは無くなる。
- 一時的に開くもの（`openCount` に数えるもの）に、ドロップダウン（変数・時間変数）を足す。fps のポップアップと同じ扱い（開くと他の一時的なものを閉じる、モーダルの間は開かない）。
- 部品に重ねたときのツールチップは、今の「？」の `hover` と同じ扱い（モーダルの間はモーダルの中だけ）。

不変条件は 011 と同じもの（一時的に開くものは多くて 1 つ、モーダルの間は後ろの一時的なものが無い、Esc は 1 層だけ閉じる、など）を、そのまま通す。到達の確認（witness）に、環境設定の画面を開いて Esc で閉じる道と、ドロップダウンを開いた後にモーダルを開いてドロップダウンが閉じる道を足す。実装と照らす表の試験（`data-model.md` 4 節）を `studio_overlay.zig` に置く。

## Project Structure

### Documentation (this feature)

```text
specs/013-panel-and-preferences/
├── spec.md
├── plan.md                  # この文書
├── research.md              # Phase 0: 調べたこと、決めた理由
├── data-model.md            # Phase 1: 型と状態
├── quickstart.md            # Phase 1: 確かめ方
├── contracts/
│   └── gui-behavior.md      # 左右のパネル、環境設定の画面、ドロップダウン、ツールチップ、メニューの決まり
├── ui_shell.qnt             # 実装の最初（W0）で作って検証する
├── checklists/
│   └── requirements.md
└── tasks.md                 # speckit-tasks が作る（この plan では作らない）
```

### Source Code (repository root)

```text
src/
├── ui/
│   ├── studio_overlay.zig   # 変更: 左右のパネルの描き方、環境設定の画面、ドロップダウン、部品のツールチップ、設定カードと使っていない表示設定カード（emitDisplayCard）を消す
│   ├── overlay_layout.zig   # 変更: WidgetKind の追加・削除、パネルの各部の矩形、環境設定の画面の矩形
│   ├── ui_state.zig         # 変更: UiAction（環境設定を開く・分類を選ぶ・ドロップダウン）、Transient（ドロップダウン）、Modal（環境設定）
│   ├── overlay_texts.zig    # 変更: 見出し・呼び名（データ・レイヤー、インスペクタ・解析、カラー範囲: 共通・個別、など）
│   ├── help_texts.zig       # 変更: パネル全体の説明 2 つを足し、部品のツールチップに使う
│   └── menu_model.zig       # 変更: 「表示」に「比較サマリを表示」（toggle_compare_hud）、open_settings・open_background の行き先
├── base/
│   └── shell_layout.zig     # 変更の見込みなし（パネルの幅の決め方はそのまま）
├── media/
│   └── svg_frames.zig       # 変更: レイヤーが 1 つのときの SVG も slotRepresentation(0) で描く（research.md 1.2）
└── studio/
    └── studio_host.zig      # 変更: 右パネルの表示モードを layer_set_representation に、set_representation を GUI から外す、--repr の当て先、環境設定の操作
```

**Structure Decision**: 単一のプロジェクトのまま。新しいファイルは作らない。`studio_overlay.zig` が大きい（今 17,318 行）ので、環境設定の画面を別のファイルに分けるかは、実装の最初に試し、分けても循環が生まれない場合だけ分ける（`research.md` 8 節）。

## 進め方（W0〜W7、W6b）

`studio_overlay.zig` を多くの作業が触るので、並列にするのは別のファイルの作業だけにする。docker の箱は同時に 1 つ。

- **W0**: `ui_shell.qnt`（013 版）を作って検証する。今の 7 つのモデルが通ることも確かめる。並列で、今の試験の数と 5 つのクロスビルドを取り直す（基準）。
- **W1**: 部品。ドロップダウン（変数・時間変数で使う）と、部品に重ねたときのツールチップ。ui_state の型を足す。
- **W2**: 右パネル（User Story 2）。表示モードの付け替えと、SVG の書き出しの直し（`research.md` 1 節）を含む。
- **W3**: 左パネル（User Story 1）。行の展開をやめ、位置調整・比較設定を置く。W2 の後（左から消す項目が右に移ってから）。
- **W4**: 環境設定の画面（User Story 3）とメニュー。
- **W5**: 再生バーの時間変数（ステップが 1 つのときの細い再生バーを含む）、「？」を減らす、比較サマリのメニュー（User Story 4）。
- **W6**: 画面のハッシュの更新と、画面写真での確かめ（12 通りの大きさ）。
- **W6b**（2026-12-18 に足した。US5）: 部品の形を参考画像に合わせる（ボタン・セグメント・パネルの区切り）。右パネルを 3D 表示に重ねない。時刻を丸めない。識別色の見本を 10 色にする。`research.md` 10 節、`contracts/gui-behavior.md` 9 節。
- **W6c**（2026-12-18 に足した。US6）: 節ごと・パネルごとの折り畳み、並べて比較のペインの境目のドラッグ。GUI の書き出しは画面の割合、CLI・MCP は等分のまま。`tasks.md` T044〜T049。
- **W7**: 現行仕様（`specs/current/spec.md`）の更新、簡素化、通しの試験。

## Complexity Tracking

（違反が無いので空）
