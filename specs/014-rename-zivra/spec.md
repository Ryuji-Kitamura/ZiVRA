# Feature Specification: 名前を ZiVRA に変える

**Feature Branch**: `014-rename-zivra`
**Created**: 2026-12-18
**Status**: Draft
**Input**: 2026-12-17・18 の利用者の判断。名前を p3 から ZiVRA に変える。画面に見せる名前は「ZiVRA」、コード・実行ファイル・環境変数・MCP のツール名などは「zvr」。古い名前は受け付けない。機能は名前のほかは変えない。2026-12-18 に、利用者が用意したアイコン（`zvr_icon.svg`）を OS のアイコンに使うことを足した。

## 調べたこと（2026-12-18。`014-rename-zivra` の分岐元 `c9d6f4e`）

- 名前が出てくるのは、過去の spec（`specs/001`〜`013`）を除くと、`src/`・`tools/`・`build.zig`・`build.zig.zon`・`README.md`・`.gitignore`・`.github/workflows/release.yml`・`packaging/windows/zivra.iss`・`specs/current/spec.md`（81 行）・`specs/backlog.md`・`.specify/memory/constitution.md`（題名）。
- 画面に見せる名前: 窓のタイトル「P3」（`src/platform/window.zig:137`）、データを開く前の見出し「P3 Viewer」（`src/ui/studio_overlay.zig:2051`・`:6966`）、メニューとカードの「p3 について」（`src/ui/menu_model.zig:141`・`:401`、`src/ui/studio_overlay.zig:4057`）、その中の「P3 3D Studio」（`src/ui/overlay_texts.zig:53`）。
- CLI: 実行ファイル `p3`（`build.zig:50`）、`p3 --version` の「p3 0.1.0」（`src/cli/commands.zig:420`）、ヘルプと警告の文。
- MCP: サーバーの名前 `p3-mcp`（`src/mcp/server.zig:36`）と、ツール 12 個（`p3_add_layer`・`p3_configure_comparison`・`p3_configure_layer`・`p3_export_media`・`p3_inspect_dataset`・`p3_load_dataset`・`p3_render_snapshot`・`p3_set_camera`・`p3_set_display`・`p3_set_slice`・`p3_set_timestep`・`p3_set_time_variable`）。
- 環境変数 4 つ: `P3_FFMPEG`（ffmpeg の場所）、`P3_UI_SCREENSHOT_DIR`・`P3_XDND_DATA`（試験と開発用）、`P3_BIN`（`tools/` のスクリプト）。
- 設定のフォルダ: `~/.config/p3`（`$XDG_CONFIG_HOME/p3`）・`%APPDATA%\p3`・`~/Library/Application Support/p3`（`src/export_config/export_config.zig:983-1003`、`src/ui/studio_overlay.zig:9110`）。
- 既定の出力の名前: GUI の書き出しの既定の名前 `p3_export`（`src/ui/overlay_layout.zig:631`。`p3_export.png`、連番PNG は `p3_export_frames/`）。`.gitignore:9-10` は `p3_snapshot*.png`・`p3_export_frames/` を外している（2026-12-18 に足した。最初の版は `.gitignore` だけを見て `p3_snapshot` を既定の名前と書いていた）。
- Vulkan に渡す名前 `p3`・`p3-vulkan`（`src/render/vk_context.zig:543-545`）。
- Zig のモジュール名 `p3`（`build.zig:31`・`:56`、`src/main.zig:2`）とパッケージ名 `.p3`（`build.zig.zon:2`）。
- 配布: `packaging/windows/zivra.iss` の `AppExeName "p3.exe"`、`.github/workflows/release.yml` の `p3.exe`・`p3-win64.exe`・tar に入れる `p3`。
- 開発の道具: `tools/devenv/Dockerfile` のイメージ名 `p3-dev` とパス、`tools/ffmpeg` のイメージ名 `p3-ffmpeg-build`、`tools/package.sh`・`tools/export/long_frames.sh`・`tools/ffmpeg/e2e.sh`・`tools/wslg/x11.py`。
- リポジトリの外: 手元のフォルダ `/home/kitamura/projects/p3`、docker のイメージ `p3-dev`、ボリューム `p3-013-*` など、`.refactor/scripts`（`.gitignore` で外している）。

## Clarifications

### Session 2026-12-18

- Q: 設定を置くフォルダの名前は？ → A: `ZiVRA`（`~/.config/ZiVRA`・`%APPDATA%\ZiVRA`・`~/Library/Application Support/ZiVRA`）。
- Q: インストーラーとリリースの workflow の `p3.exe`・`p3` は？ → A: 014 で `zvr` に直す。
- Q: 手元のフォルダ・docker のイメージ・ボリュームの名前は？ → A: 014 をマージした後、014 の作業の最後に変える（フォルダは `zivra`、イメージは `zvr-dev`）。古いボリュームは確かめてから消す。
- Q: 古い名前（`p3_*`・`P3_*`・p3 の設定フォルダ）は？ → A: 受け付けない。別名・読み替えも作らない（使っている人がまだいないため。2026-12-18）。
- Q: 過去の spec は？ → A: `specs/001`〜`013` の本文は書き換えない。現行仕様 `specs/current/spec.md` は新しい名前にする（2026-12-18）。
- Q: 「P3 Viewer」「P3 3D Studio」の後ろの語は？ → A: 落として「ZiVRA」だけにする（2026-12-18）。
- Q: 利用者が用意したアイコン（`zvr_icon.svg`、2026-12-18）は？ → A: Windows・Linux・macOS のアイコンに使う。画面の中（「ZiVRA について」のカードなど）には出さない。リポジトリには SVG と、そこから作った `.ico` の 2 つを置き、`.ico` は `tools/` のスクリプトで作る（ビルドのときに SVG を描く形は採らない。SVG を描く処理を新しく書く作業が大きく、ぼかしを省くことになるため）。

## User Scenarios & Testing *(mandatory)*

### User Story 1 — 画面で ZiVRA という名前が見える（Priority: P1）

利用者が GUI を開くと、窓のタイトル、データを開く前の見出し、ヘルプのメニュー・カードに「ZiVRA」と出る。「p3」「P3」はどこにも出ない。

**Why this priority**: 名前を変える目的そのもので、利用者が最初に目にする所だから。

**Independent Test**: GUI を開き、窓のタイトル・見出し・［ヘルプ］→［ZiVRA について］を見る。

**Acceptance Scenarios**:

1. **Given** データを開いていない GUI、**When** 窓を見る、**Then** 窓のタイトルが「ZiVRA」で、見出しが「ZiVRA」。
2. **Given** GUI、**When** ［ヘルプ］のメニューを開く、**Then** 項目が「ZiVRA について」で、そのカードの見出しも「ZiVRA について」、1 行目が「ZiVRA」、版の行は今と同じ。

---

### User Story 2 — CLI と MCP を zvr の名前で使える（Priority: P1）

利用者やスクリプトは、実行ファイル `zvr`（Windows は `zvr.exe`）を呼び、MCP のクライアントは `zvr_*` のツールを呼ぶ。ffmpeg の場所は `ZVR_FFMPEG` で指定する。古い名前（`p3_*`・`P3_FFMPEG`）は受け付けない。

**Why this priority**: スクリプトと MCP のクライアントは名前で呼ぶので、ここが変わらないと名前を変えたことにならないから。

**Independent Test**: `zvr --version`、`zvr inspect`、`zvr mcp` の `tools/list`、`ZVR_FFMPEG` を付けた動画の書き出しを試す。

**Acceptance Scenarios**:

1. **Given** ビルドした成果物、**When** `zvr --version` を実行、**Then** 「zvr 0.1.0」と出る。実行ファイルの名前は `zvr`（Windows は `zvr.exe`）。
2. **Given** `zvr mcp`、**When** `tools/list` を呼ぶ、**Then** 12 個のツールがすべて `zvr_` で始まり、`p3_` で始まるものは無い。サーバーの名前は `zvr-mcp`。
3. **Given** `zvr mcp`、**When** `p3_inspect_dataset` を呼ぶ、**Then** 知らないツールとして、今の知らないツールと同じエラーを返す。
4. **Given** `ZVR_FFMPEG` に ffmpeg のパスを入れた、**When** 動画を書き出す、**Then** その ffmpeg を使う。`P3_FFMPEG` だけを入れたときは、入れていないときと同じに探す。

---

### User Story 3 — 設定と既定の出力が新しい名前の場所に置かれる（Priority: P2）

最後に書き出したフォルダなどの設定は、`ZiVRA` のフォルダに置かれる。GUI の書き出しの既定の名前は `zvr_export`（例: `zvr_export.png`、連番PNG は `zvr_export_frames/`）になる。

**Why this priority**: 利用者のディスクに残る名前で、後から変えると利用者の手間が増えるから。

**Independent Test**: 設定を書く操作をして置き場所を見る。名前を指定せずに書き出して、出たファイルの名前を見る。

**Acceptance Scenarios**:

1. **Given** Linux で `XDG_CONFIG_HOME` が無い、**When** 書き出しを 1 回する、**Then** 最後に書き出したフォルダは `~/.config/ZiVRA/` の下に書かれる。Windows は `%APPDATA%\ZiVRA\`、macOS は `~/Library/Application Support/ZiVRA/`。
2. **Given** 古い `~/.config/p3/` に設定がある、**When** 起動する、**Then** それは読まず、設定が無いときと同じに動く。古いフォルダは消さない。
3. **Given** GUI の書き出しのモーダル、**When** 名前の欄を見る、**Then** 既定の名前が `zvr_export`。同じ名前があると `zvr_export_001.png` のように連番が付く。

---

### User Story 4 — 配布物と開発の道具が新しい名前で動く（Priority: P2）

Windows のインストーラーは `zvr.exe` を入れ、リリースの workflow は `zvr` の名前の配布物を作る。`tools/` のスクリプトと文書は、`zvr` の実行ファイルと `zvr-dev` のイメージを前提にする。

**Why this priority**: 実行ファイルの名前が変わると、ここが古いままでは配布が壊れるから。

**Independent Test**: `tools/package.sh` で配布物を作り、中の実行ファイルの名前を見る。`zivra.iss` と `release.yml` に `p3` が残っていないことを見る。

**Acceptance Scenarios**:

1. **Given** `tools/package.sh <target>`、**When** 配布物を作る、**Then** 中の実行ファイルが `zvr`（Windows は `zvr.exe`）。
2. **Given** `packaging/windows/zivra.iss` と `.github/workflows/release.yml`、**When** 中を見る、**Then** 実行ファイルの名前は `zvr.exe`・`zvr` で、`p3` は残っていない。

---

### User Story 5 — ZiVRA のアイコンが OS に出る（Priority: P3。2026-12-18 に足した）

Windows のエクスプローラー・タスクバー・ショートカット、Linux の窓の切り替え、macOS の Dock に、ZiVRA のアイコン（利用者が用意した「ZV」の絵）が出る。今は、どの OS でもアイコンが無い。

**Why this priority**: 名前と一緒に見分けやすくなるが、無くても使えるから。

**Independent Test**: Windows で `zvr.exe` をエクスプローラーで見る。Linux（WSLg）で GUI を開き、窓のアイコンを見る。

**Acceptance Scenarios**:

1. **Given** Windows 向けにビルドした `zvr.exe`、**When** エクスプローラーで見る、**Then** ZiVRA のアイコンが出る。インストーラーが作るショートカットと、関連付けた VTK のファイルにも同じアイコンが出る。
2. **Given** Windows・Linux で GUI を開いた、**When** タスクバーや窓の切り替えを見る、**Then** ZiVRA のアイコンが出る。
3. **Given** macOS で GUI を開いた、**When** Dock を見る、**Then** ZiVRA のアイコンが出る。
4. **Given** アイコンを受け付けない窓の環境、**When** GUI を開く、**Then** アイコンが出ないだけで、ほかは今と同じに動く（エラーにしない）。

---

### Edge Cases

- 利用者のデータやパスに「p3」という文字が入っていても、そのまま扱う（名前を変えるのはプログラム自身の名前だけ）。
- 試験の中の、データとしての「p3」（存在しないファイルの名前の例など）は、名前の変更に合わせて変えてよいが、試験の意味は変えない。
- 環境変数 `ZVR_FFMPEG` と `P3_FFMPEG` の両方があるときは、`ZVR_FFMPEG` だけを見る。
- `XDG_CONFIG_HOME` が相対パスのときの扱い（今は無視する）は変えない。
- macOS・Windows で、大文字と小文字を区別しないファイルシステムでも、`ZiVRA` のフォルダを作って読める。

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: 画面に見せる名前は「ZiVRA」とする。窓のタイトル、データを開く前の見出し、ヘルプのメニューの項目とカードの見出し（「ZiVRA について」）、そのカードの 1 行目（「ZiVRA」）、README の題名と本文の名前。
- **FR-002**: 実行ファイルの名前は `zvr`（Windows は `zvr.exe`）とする。`--version` は「zvr 0.1.0」と出す。ヘルプ・警告・エラーの文の中のコマンドの名前も `zvr` にする。
- **FR-003**: MCP のサーバーの名前は `zvr-mcp`、ツールの名前は `zvr_` で始める（12 個。`p3_` の部分だけを `zvr_` に変え、残りの名前・引数・返り値は変えない）。
- **FR-004**: 環境変数は `ZVR_FFMPEG`・`ZVR_UI_SCREENSHOT_DIR`・`ZVR_XDND_DATA`・`ZVR_BIN` とする。意味は今の `P3_*` と同じ。
- **FR-005**: 設定のフォルダは、Linux・BSD は `$XDG_CONFIG_HOME/ZiVRA`（無ければ `~/.config/ZiVRA`）、Windows は `%APPDATA%\ZiVRA`（無ければ `%USERPROFILE%\AppData\Roaming\ZiVRA`）、macOS は `~/Library/Application Support/ZiVRA` とする。中のファイルの名前は変えない。
- **FR-006**: GUI の書き出しの既定の名前は `zvr_export` とする（今の `p3_export` の `p3_` の部分だけを変える。連番PNG のフォルダは `zvr_export_frames/`）。`.gitignore` の `p3_snapshot*.png`・`p3_export_frames/` も `zvr_` にする。
- **FR-007**: 古い名前（`p3` の実行ファイル名、`p3_*` の MCP ツール、`P3_*` の環境変数、`p3` の設定フォルダ）は受け付けず、別名や読み替えも作らない。古い設定フォルダは読まず、消しもしない。
- **FR-008**: Vulkan に渡すアプリとエンジンの名前、Zig のモジュール名とパッケージ名も `zvr` にする。
- **FR-009**: Windows のインストーラー（`packaging/windows/zivra.iss`）とリリースの workflow（`.github/workflows/release.yml`）は、実行ファイル `zvr.exe`・`zvr` を前提にする。配布物の名前の `ZiVRA-…` はそのまま。
- **FR-010**: `tools/` のスクリプトと Dockerfile は、実行ファイル `zvr`、環境変数 `ZVR_*`、docker のイメージ `zvr-dev`・`zvr-ffmpeg-build` を前提にする。
- **FR-011**: 現行仕様 `specs/current/spec.md`、`specs/backlog.md`、`.specify/memory/constitution.md` の題名、`.gitignore` の既定の出力の名前は、新しい名前にする。過去の spec（`specs/001`〜`013`）の本文は書き換えない。
- **FR-012**: 名前とアイコン（FR-014・FR-015）のほかの振る舞いは変えない。既存の試験は、名前を変えたうえですべて通る。
- **FR-013**: 014 をマージした後に、リポジトリの外の名前を変える。手元のフォルダ（→ `zivra`）、docker のイメージ（`p3-dev` → `zvr-dev`）、`.refactor/scripts` のパスとイメージ名、Claude のメモの置き場所。古い docker のボリュームは、利用者に確かめてから消す。
- **FR-014**: アイコンの元は、利用者が用意した `zvr_icon.svg` とし、リポジトリの `assets/icon/` に置く。そこから作った `.ico`（16・32・48・256px の画像を含む）も同じ所に置く。`.ico` は `tools/` のスクリプトで作り直せるようにし、SVG を直したときはスクリプトを流して作り直す。PNG はリポジトリに置かない。
- **FR-015**: Windows では `.ico` を `zvr.exe` に入れ、窓のアイコンにも使う。Linux（X11）では窓に、macOS では Dock に、同じ `.ico` の画像を渡す。画面の中には出さない。アイコンを渡せなかったときは、エラーにせず今と同じに動く。

### 現行仕様との差分

main（`c9d6f4e`）から、名前に関わる外から見える振る舞いが変わる。どれも利用者の判断（2026-12-17・18）で、古い名前は受け付けない。

- MCP のツール名が `p3_*` から `zvr_*` に変わる。今の名前で呼んでいるクライアントは、知らないツールのエラーになる。
- 環境変数 `P3_FFMPEG` が効かなくなり、`ZVR_FFMPEG` になる。ffmpeg の場所の表示（「指定（P3_FFMPEG）」など）も変わる。
- 実行ファイルの名前と `--version` の出力が変わる。
- 設定のフォルダが変わり、今の設定（最後に書き出したフォルダなど）は引き継がれない。
- 名前を指定しない書き出しのファイルの名前が変わる。
- 3 つの OS で、アプリにアイコンが付く（今はどの OS でも無い）。
- 書き出した SVG・Animated SVG の中のカラーバーの `class` と `id` が `p3-colorbar` → `zvr-colorbar` に変わる（SVG のバイト列が変わる。PNG などの画素は変わらない。2026-12-18、実装で分かった）。

### Key Entities

- **見せる名前**: 「ZiVRA」。画面・README・インストーラーの表示・設定のフォルダに使う。
- **コードの名前**: 「zvr」。実行ファイル・CLI・MCP・環境変数（大文字の `ZVR_`）・既定の出力・モジュール・docker のイメージに使う。

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 過去の spec（`specs/001`〜`013`）と `specs/014-rename-zivra` を除くリポジトリの中で、プログラム自身の名前としての `p3`・`P3` が 0 件になる（利用者のデータの例など、名前でないものは件数と理由を記録する）。
- **SC-002**: 既存の試験が、名前を変えたうえで 100% 通る（分岐元 `c9d6f4e` を空のボリュームで流した 855 件と同じ件数。013 の記録の 775 件は、cached の 3 つの試験の実行ファイルを数えていない。2026-12-18 に直した）。
- **SC-003**: GUI の 4 か所（窓のタイトル・見出し・ヘルプのメニュー・カード）で「ZiVRA」が見える。
- **SC-004**: `zvr mcp` の 12 個のツールがすべて `zvr_` で始まり、`p3_` のツールを呼ぶと知らないツールのエラーになる。
- **SC-005**: Windows の `zvr.exe` と、Linux（WSLg）の GUI の窓で、ZiVRA のアイコンが見える（macOS は利用者が確かめる）。

## Assumptions

- 使っている人がまだいないので、古い名前からの移行の手当ては要らない（2026-12-18、利用者）。
- GitHub のリポジトリの名前は、すでに `ZiVRA` になっている。
- 版（0.1.0）は変えない。
- 画面の文字は、埋め込んだフォントから描く（`src/font/ttf_rasterizer.zig`）。「ZiVRA」の英字のために、フォントや文字の表を足す必要はない。
- Windows・macOS の実機での確かめは、利用者が行う（012・013 と同じ）。
- アイコンの SVG は、利用者が用意したもの（2026-12-18、`C:\Users\USER\Downloads\zvr_icon.svg`、21,303 バイト）で、リポジトリに入れてよい。中は線・多角形・円・グラデーション・ぼかしだけで、スクリプトや外部への参照は無い。
