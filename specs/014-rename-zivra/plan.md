# Implementation Plan: 名前を ZiVRA に変える（`014-rename-zivra`）

**Branch**: `014-rename-zivra` | **Date**: 2026-12-18 | **Spec**: [spec.md](./spec.md)

**Input**: `specs/014-rename-zivra/spec.md`

## Summary

プログラムの名前を p3 から ZiVRA に変える。画面に見せる名前は「ZiVRA」、実行ファイル・CLI・MCP のツール・環境変数・既定の出力・Zig のモジュールは「zvr」、設定のフォルダは「ZiVRA」にする。古い名前は受け付けない。あわせて、利用者が用意したアイコン（`zvr_icon.svg`）から `.ico` を作り、Windows の exe と窓、Linux（X11）の窓、macOS の Dock に出す。名前とアイコンのほかの振る舞いは変えない（`research.md`）。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig の標準ライブラリ。新しい外部の依存は足さない。アイコンを作るスクリプトだけ、docker のイメージの ffmpeg（librsvg）と Python の標準ライブラリを使う（ビルドには要らない）。

**Storage**: 設定のフォルダの名前が `ZiVRA` に変わる（中のファイルは今と同じ）。

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、5 つのクロスビルド、`git grep` での名前の残りの数え、WSLg の GUI での確かめ。今の 8 つの Quint のモデルは書き換えず、今のまま通ることを確かめる。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: 新しい目標は無い。

**Constraints**:

- 名前とアイコンのほかの振る舞い（CLI の出力の形、MCP の引数と返り値、書き出しの画素、shader）は変えない。
- 起動の時間（憲章 IV の 0.2 秒）に効く処理は足さない。アイコンの読み取りは、窓を作るときに 32px と 48px の 2 つだけ（合わせて約 13KB の画素）。
- 過去の spec（`specs/001`〜`013`）の本文は書き換えない。

**Scale/Scope**: `p3`・`P3` が出るファイル（過去の spec を除く）は、`src/` に 20 ほど、`tools/` に 7、ほかに `build.zig`・`build.zig.zon`・`README.md`・`.gitignore`・`release.yml`・`zivra.iss`・`specs/current/spec.md`・`specs/backlog.md`・`.specify/memory/constitution.md`。新しいファイルは、`assets/icon/` の 3 つ（`zvr_icon.svg`・`zvr.ico`・`zvr.rc`）、`tools/icon/build.sh` と、ICO を読む `src/platform/` の 1 つ。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。新しく呼ぶのは、OS の窓の層の中の `LoadIconW`（Win32）、`_NET_WM_ICON`（xcb の今の関数）、`setApplicationIconImage:`（今の objc の送り方）だけ。
- II（明示的なメモリ制御）: 適合。ICO は埋め込んだバイト列を指して読み、X11 に渡す ARGB の配列だけを確保し、渡した後に解放する。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 状態の移り変わりは変わらないので、新しいモデルは作らない。今の 8 つ（013 の `ui_shell.qnt` を含む）が今のまま通ることを確かめる。
  - ファジング: ICO の読み取りは埋め込んだ自前のファイルしか読まないが、壊れた入力でもパニックしないことを、`std.testing.fuzz` の試験と、壊れた目録の試験で確かめる。
  - Vulkan: shader は変えない。アプリ名（`pApplicationName`）だけが変わる。
- IV（0.2 秒の起動・CLI ファースト）: 適合。CLI のサブコマンドとフラグは名前のほか変えない。
- V（Spec Kit のループ）: 適合。spec（利用者の答えを Clarifications に記録）→ plan（この文書）→ tasks → 実装の順。
- VI（3 OS・OS 依存は薄い層に）: 適合。アイコンを渡す処理は `src/platform/window.zig` の OS ごとの部分に置き、ICO の読み取りは OS に依存しない。5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-18）**: `research.md`・`data-model.md`・`contracts/names.md`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

## Project Structure

### Documentation (this feature)

```text
specs/014-rename-zivra/
├── spec.md
├── plan.md              # この文書
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/names.md   # 外から見える名前
├── checklists/requirements.md
└── tasks.md             # /speckit-tasks で作る
```

### Source Code (repository root)

```text
build.zig / build.zig.zon    # モジュール名・実行ファイル名・パッケージ名、.rc と .ico の取り込み
assets/icon/                 # 新規: zvr_icon.svg（元）、zvr.ico（作ったもの）、zvr.rc
tools/icon/build.sh          # 新規: SVG から .ico を作る
src/platform/icon_ico.zig    # 新規: ICO から 32bpp の画像を取り出す
src/platform/window.zig      # 窓のタイトル、Win32・X11・macOS のアイコン
src/platform/env_vars.zig    # 環境変数の名前
src/export_config/           # 設定のフォルダの名前
src/ui/                      # 見せる名前（見出し・ヘルプ）
src/cli/ src/mcp/ src/main.zig src/render/ ほか   # コードの名前
tools/ packaging/ .github/   # 配布と開発の道具
README.md .gitignore specs/current/spec.md specs/backlog.md .specify/memory/constitution.md
```

## 進め方（W0〜W5）

- W0: docker のイメージにタグを足す（`zvr-dev`・`zvr-ffmpeg-build`。`research.md` 7 節）。今の試験の件数を確かめる（空のボリュームで 855。013 の記録の 775 は cached の試験の実行ファイルを数えていない値）。
- W1: コードの名前（Zig のモジュール・パッケージ、実行ファイル、CLI、MCP、環境変数、既定の出力、設定のフォルダ、Vulkan の名前）と、その試験。ここでビルドと試験を通す。
- W2: 見せる名前（窓のタイトル、見出し、ヘルプのメニューとカード）。画面のハッシュの試験が変わるものは、変わった理由（文字が変わっただけ）を記録して直す。
- W3: アイコン（`tools/icon/build.sh`、`assets/icon/`、ICO の読み取りと試験、Win32・X11・macOS への渡し）。
- W4: 配布と道具と文書（`tools/`、`zivra.iss`、`release.yml`、README、`.gitignore`、`specs/current/spec.md`、`specs/backlog.md`、憲章の題名）。
- W5: 確かめ（`quickstart.md` の 1〜10、5 つのクロスビルド、Quint のモデル、WSLg の画面）と、PR。マージの後に FR-013（手元のフォルダ、イメージ、`.refactor/scripts`、メモの置き場所、ボリューム）。

## Complexity Tracking

なし。
