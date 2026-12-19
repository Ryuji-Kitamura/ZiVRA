# Feature Specification: Windows で、作業フォルダに置かれたプログラムを動かさない

**Feature Branch**: `021-windows-cwd-lookup`

**Created**: 2026-12-19

**Status**: Draft

**Input**: `specs/backlog.md` の「Windows で、作業フォルダに置かれた ffmpeg が動くことがある（2026-12-19）」と、「実施する feature の分け方（2026-12-19）」の 021。Windows では、PATH に ffmpeg が無いとき、区切りの無い名前 `ffmpeg` に退避するのをやめ、PATH で見つかった絶対パスだけを候補にする。同じ原因の `powershell.exe` と `vulkan-1.dll` も、作業フォルダから読まれないようにする。番号は backlog の予定どおり 021 にした（015 は別の所で進めているため。2026-12-19、利用者）。

## 調べたこと（2026-12-19。分岐元 `699133e`）

- ffmpeg の候補（`src/export/ffmpeg_locator.zig`）
  - 探す順は `--ffmpeg`、`ZVR_FFMPEG`、実行ファイルと同じフォルダ、PATH（`EXP-014`）。ファイルの冒頭のコメントは「実行ファイルのフォルダは実行ファイル自身のパスから取り、作業フォルダからは取らない」としている。
  - PATH で探すのは、絶対パスの項目にある `ffmpeg.exe`（Windows）・`ffmpeg`（ほか）のファイルだけ（`:72`・`:100-108`）。どの項目にも無いと、最後の候補が区切りの無い名前 `"ffmpeg"` になる（`:95`）。出どころは「PATH」と表示される。
  - 同梱の候補は、実行ファイルのフォルダが取れれば、ファイルが有るかを見ずに入る（`:91-93`）。
  - Zig 0.17.1 の Windows のプロセスの起動は、区切りの無い名前を、作業フォルダ → PATH の順に探し、PATHEXT の拡張子（`.com`・`.exe`・`.bat`・`.cmd` など）を付けて試す（`std/Io/Threaded.zig` の 16300〜16333 行・16607〜16626 行）。`.bat`・`.cmd` は cmd.exe を通して起動する。今の区切りの無い候補は、作業フォルダの `ffmpeg.exe`・`ffmpeg.bat`・`ffmpeg.cmd`・`ffmpeg.com` と、PATH の `.cmd`・`.bat`・`.com`、PATH の相対パスの項目にある ffmpeg も拾う。
  - 区切りの無い `"ffmpeg"` は、既定の値として 5 か所にある: `ffmpeg_locator.zig:57` の `default_candidates`、それを使う `export_config.zig:317`・`mcp/server.zig:110`・`studio/studio_host.zig:72`・`:1641`。ほかに `media/ffmpeg_job.zig:75`（`FfmpegJob.ffmpeg_path` の既定）。製品の経路（GUI `cli/commands.zig:1289`、`zvr export` `:1907`、MCP `:2115` → `mcp/server.zig:2190`）は、どれも `resolveFfmpegCandidates` の結果で上書きする。`FfmpegJob` にも選んだ候補のパスが入る（`media/frame_sink.zig:236`）。既定の値のまま起動するのは試験だけ。`mcp/tool_options.zig:433` は書式の試験のデータで、既定の値ではない。
  - 候補が 0 件だと、`export_config.zig:747` が `error.InvalidExportConfig` を返す。この確かめは形式を決める前に走る（`media/video_exporter.zig:208`）ので、0 件なら PNG などの書き出しも失敗する。`zvr export` は形式によらず候補を入れる（`cli/commands.zig:1907`）。
  - 書き出しに失敗したときの文は、渡した候補をすべて並べる（`cli/commands.zig:1994-1996` の `tried ffmpeg:`、`mcp/server.zig:2452-2454`、現行仕様の `EXP-015`）。ffmpeg の選び方は `media/ffmpeg_job.zig:178-203` の `chooseFfmpeg`。
  - 同梱の ffmpeg は libx264・libx265 を持たないので、H.264・H.265 を選ぶと同梱版が飛ばされ、PATH の候補が試される。ffmpeg を同梱しなかったインストーラーでは、どのコーデックでも PATH の候補が試される。
- PowerShell（`src/platform/dialog.zig`）
  - Windows のファイルとフォルダの画面は Win32 のダイアログを使う。次のときに、予備として `powershell.exe` を起動する（`:3-7`・`:152-154`）。
    - `comdlg32.dll`・`shell32.dll`・`ole32.dll` が使えないとき。
    - ファイルの画面が、取り消し（`0`）と選びすぎ（`FNERR_BUFFERTOOSMALL`）のほかのエラーで出せなかったとき（`:288-297`）。
    - フォルダの画面が、2 種類（`IFileOpenDialog`・`SHBrowseForFolderW`）とも出せなかったとき（`:591-593`）。
  - 名前だけで起動しているので、ffmpeg と同じく作業フォルダから探される。PowerShell の起動に失敗すると次の手段へ進み、最後はアプリの中の選択画面になる（`:98-103`）。
  - `powershell.exe` は、ふつう `System32\WindowsPowerShell\v1.0\` にある（`System32` の直下には無い）。Microsoft の文書では場所の記述を見つけられず、実機でも確かめていない。
- Vulkan のローダー（`src/platform/window.zig`）
  - Windows では `vulkan-1.dll` を `LoadLibraryA` に名前だけで渡す（`:186`・`:623`）。読めないと `error.LibraryNotFound`（`:206`）。
  - Microsoft Learn「Dynamic-link library search order」による今の探す順（安全な探し方が有効なとき）は、アプリのフォルダ → システムのフォルダ → Windows のフォルダ → 作業フォルダ → PATH。システムに Vulkan のローダーが無いと、作業フォルダの DLL が読まれ得る。
  - インストーラー（`packaging/windows/zivra.iss`）は `vulkan-1.dll` を同梱していない。
- ほかに名前だけで読み込む DLL: `kernel32.dll`（`cli/commands.zig:299`・`:321`）、`user32.dll`（`platform/window.zig:1562`、`dialog.zig:689`）、`comdlg32.dll`・`shell32.dll`・`ole32.dll`（`dialog.zig:533`・`:538`・`:595`・`:597`）。どれも System32 にあり、上の探す順で作業フォルダより先に見つかる。安全な探し方が無効（レジストリの `SafeDllSearchMode` が 0）だと、作業フォルダがアプリのフォルダの次に上がる。
- ほかにプロセスを起動する所は、`dialog.zig:99`、`ffmpeg_job.zig:61`、`frame_sink.zig:246` だけ。`ShellExecute`・`CreateProcess` の直接の呼び出しは無い。Linux の `zenity`・`kdialog` と macOS の `osascript` は、PATH だけから探す（PATH に `.` や空の項目があるときを除く）。
- 範囲の外で気づいたこと: macOS では `libvulkan.1.dylib`・`libMoltenVK.dylib` などを名前だけで `dlopen` に渡す（`window.zig:187-195`）。名前だけのときに作業フォルダを探すかは、今の macOS では確かめていない（実機が要る）。021 は Windows の feature なので入れず、backlog の候補にする。

## Clarifications

### Session 2026-12-19

- Q: Windows で PATH に ffmpeg が無いとき、区切りの無い `ffmpeg` の候補をどう止めるか？ → A: 候補の一覧から外す（案 B）。一覧に残して起動の直前に飛ばす案（案 A）は、失敗の文に試していない候補が並び、原因の切り分けを誤らせるので採らない。一覧が 0 件でも動画でない書き出しは通す。失敗の文には、PATH を探して見つからなかったことを出す（利用者）。
- Q: PATH で `ffmpeg.cmd`・`ffmpeg.bat` も探すか？ → A: 探さない。`ffmpeg.exe` だけ。探し方と試験が単純になり、`.cmd`・`.bat` の中で何をするかを ZiVRA から見られないので失敗の切り分けも難しくならないため。使っている人は `--ffmpeg` か `ZVR_FFMPEG` で指定する（利用者）。最初は「書き出し先のファイル名の記号が cmd.exe で命令として読まれるおそれがある」を理由にしていたが、Zig 0.17.1 の標準ライブラリは `.bat`・`.cmd` の引数を BatBadBut の報告で勧められている方法でエスケープしていた（`std/Io/Threaded.zig` の `argvToScriptCommandLineWindows`）。理由を直し、利用者が決定はそのままとした（2026-12-19）。
- Q: `vulkan-1.dll` をどこから読むか？ → A: 起動のときに、DLL を探す順から作業フォルダだけを外す（案 A）。アプリのフォルダと PATH に置いた `vulkan-1.dll` は今までどおり読める。名前だけで読むほかの DLL も同時に作業フォルダから読まれなくなる。システムのフォルダだけから読む案（案 B）は、アプリの隣や PATH に置いた Vulkan（GPU の無い仮想マシンなど）が読めなくなるので採らない（利用者）。
- Q: ダイアログの予備の PowerShell の経路は？ → A: 残し、Windows のシステムのフォルダの PowerShell を絶対パスで起動する（案 A）。予備の経路をなくす案（案 B）は、現行仕様の画面の出し方が変わるので採らない（利用者）。
- Q: `--ffmpeg ffmpeg`・`ZVR_FFMPEG=ffmpeg` のように、利用者が区切りの無い名前を指定したときは？ → A: 利用者が選んだ値なので、今と同じくそのまま起動する。作業フォルダから探されることを README に書く。

## User Scenarios & Testing *(mandatory)*

### User Story 1 — 作業フォルダの ffmpeg が書き出しで動かない（Priority: P1）

Windows の利用者が、他人から受け取った zip を展開したフォルダを作業フォルダにして ZiVRA を使い、H.264 の動画を書き出す。そのフォルダに `ffmpeg.exe`・`ffmpeg.bat`・`ffmpeg.cmd`・`ffmpeg.com` が混ざっていても、それは動かない。使える ffmpeg が無ければ、今と同じく、GUI は連番PNG で書き出すかを尋ね、CLI はエラーで終わり、MCP はエラーを返す。失敗の文には、実際に試した ffmpeg と、PATH で見つからなかったことが出る。

**Why this priority**: 混ざっていたプログラムが利用者の権限で動くことを防ぐのが、この feature の目的だから。

**Independent Test**: Windows 向けとして候補を作る処理に、`ffmpeg.exe` を持たない PATH を与え、候補がすべて絶対パスで、区切りの無い名前が入らないことを確かめる。候補が 0 件のときの書き出しと失敗の文も、試験で確かめる。

**Acceptance Scenarios**:

1. **Given** Windows で、PATH のどのフォルダにも `ffmpeg.exe` が無く、実行ファイルのフォルダが取れる、**When** ffmpeg の候補を作る、**Then** 候補は実行ファイルのフォルダの `ffmpeg.exe` の 1 つだけで、区切りの無い名前は入らない。
2. **Given** Windows で、PATH のあるフォルダに `ffmpeg.exe` がある、**When** ffmpeg の候補を作る、**Then** PATH の候補はそのフォルダの絶対パスになる（今と同じ）。
3. **Given** Windows で、PATH のあるフォルダに `ffmpeg.cmd` だけがある、**When** ffmpeg の候補を作る、**Then** それは候補にならない。
4. **Given** Windows で、同梱の ffmpeg（H.264 を持たない）だけがあり、PATH に無い、**When** H.264 で書き出す、**Then** 理由は今と同じ「ffmpeg has no encoder for h264」で、試した ffmpeg は同梱の 1 つだけが並び、PATH で見つからなかったことが出る。
5. **Given** Windows で、候補が 0 件（実行ファイルのフォルダが取れず、PATH にも無い）、**When** 内蔵の形式（現行仕様 EXP-012 の 8 形式: PNG・JPG・PPM・SVG・APNG・GIF・Animated SVG・連番PNG）で書き出す、**Then** 今と同じく書き出せる。
6. **Given** 5 と同じ、**When** 動画を書き出す、**Then** 理由は「ffmpeg not found」で、GUI は連番PNG で書き出すかを尋ね、CLI は終了コード 1 で終わり、MCP はエラーを返す。
7. **Given** Linux か macOS、**When** ffmpeg の候補を作る、**Then** 今と同じ候補になる（PATH に無いときの区切りの無い名前を含む）。

---

### User Story 2 — 作業フォルダの powershell.exe がダイアログの予備の経路で動かない（Priority: P2）

Windows でファイルやフォルダを選ぶ画面が出せず、予備の PowerShell の経路に入ったときも、作業フォルダに置かれた `powershell.exe` は動かず、Windows のシステムのフォルダの PowerShell が動く。

**Why this priority**: 予備の経路に入るのは Win32 のダイアログが出せないときだけで、起きにくいから。

**Independent Test**: PowerShell の起動の引数を作る処理に、システムのフォルダを与え、最初の引数が `<システムのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` になることを確かめる（Linux で試験できる形にする）。

**Acceptance Scenarios**:

1. **Given** Windows で、予備の PowerShell の経路に入った、**When** ダイアログを開く、**Then** 起動するのは `<システムのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` で、区切りの無い名前ではない。
2. **Given** システムのフォルダが取れないか、そこに `powershell.exe` が無い、**When** 予備の経路に入る、**Then** PowerShell を起動せず、アプリの中の選択画面になる（今の、起動に失敗したときと同じ）。

---

### User Story 3 — 作業フォルダの DLL が読まれない（Priority: P3）

Windows で ZiVRA を起動したとき、`vulkan-1.dll` をはじめ、ZiVRA が名前だけで読む DLL は、作業フォルダからは読まれない。アプリのフォルダ・システムのフォルダ・PATH からは、今までどおり読まれる。

**Why this priority**: システムに Vulkan が無いときだけ起き、そのとき ZiVRA はもともと動かないので、利用者が出会うことは少ないから。

**Independent Test**: 手元の Linux では確かめられない。Windows 向けのクロスビルドが通ることと、起動の最初に設定する処理があることをコードで確かめ、実機の確かめは利用者が行う。

**Acceptance Scenarios**:

1. **Given** Windows でシステムに Vulkan のローダーがある、**When** ZiVRA を起動する、**Then** 今と同じく起動する。
2. **Given** Windows で、`vulkan-1.dll` を `zvr.exe` と同じフォルダか PATH に置いている、**When** ZiVRA を起動する、**Then** 今と同じくそれを読んで起動する。
3. **Given** Windows で、システム・アプリのフォルダ・PATH のどこにも Vulkan のローダーが無く、作業フォルダに `vulkan-1.dll` がある、**When** ZiVRA を起動する、**Then** 作業フォルダの DLL は読まず、今のローダーが無いときと同じエラー（`error.LibraryNotFound`）になる。

---

### Edge Cases

- PATH の項目が相対パスか空のとき: 今と同じく飛ばす。Windows の絶対パスの判定は、`\bin` のようなドライブの無いパスも絶対と見る（今のドライブで決まる）。これは今と同じで、変えない。
- `--ffmpeg` や `ZVR_FFMPEG` に区切りの無い名前を書いたとき: 今と同じくそのまま起動する。このときは作業フォルダから探されることを README に書く。
- `--ffmpeg` や `ZVR_FFMPEG` に `.bat`・`.cmd` を指定したとき: 今と同じく起動する（利用者が選んだ値）。
- PATH に `ffmpeg.exe` という名前のフォルダがあるとき: 今と同じく、ファイルでないものは候補にしない。
- 実行ファイルのフォルダが取れないとき: 今と同じく、その候補を飛ばす。PATH にも無ければ、候補は 0 件になる（US1 のシナリオ 5・6）。

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Windows で ffmpeg の PATH の候補を作るときは、PATH の絶対パスの項目にある `ffmpeg.exe` のファイルだけを見る。どこにも無ければ、PATH の候補を入れない（区切りの無い名前に退避しない）。見つかったときは、今と同じくその絶対パスを候補にする。
- **FR-002**: Windows では、利用者が `--ffmpeg`・`ZVR_FFMPEG` で指定したものを除き、絶対パスでない ffmpeg を起動しない。候補の一覧に入っていなくても、起動の手前で同じ確かめをする（試験の既定の値などから区切りの無い名前が届いたときの備え）。
- **FR-003**: ffmpeg の候補が 0 件でも、内蔵の形式（現行仕様 EXP-012 の 8 形式）の書き出しは今と同じに行う。動画の書き出しは「ffmpeg not found」として、今の ffmpeg が見つからないときと同じ扱い（GUI は連番PNG で書き出すかを尋ねる、CLI は終了コード 1、MCP はエラー）にする。書き出しの前の確かめ（GUI）も同じ。
- **FR-004**: 書き出しに失敗したときの文と、GUI の確かめの画面は、実際に試した ffmpeg だけを並べる。PATH を探して `ffmpeg.exe` が見つからなかったときは、そのことも出す。候補が 0 件のときも、何も試していないことと、PATH で見つからなかったことが分かるようにする。CLI・MCP・GUI での書き方は `contracts/messages.md` に書く（MCP の応答の JSON の形は変えない）。例外: 起動の手前の確かめ（FR-002）で飛ばした候補は、起動に失敗した候補と同じに並ぶ。製品の経路ではこの候補は作られない。
- **FR-005**: Linux と macOS の ffmpeg の候補・探し方・失敗の文は変えない。
- **FR-006**: Windows のダイアログの予備の経路では、PowerShell を `<システムのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` の絶対パスで起動する。システムのフォルダは、環境変数ではなく Windows が返す値で決める。取れないとき、またはそこにファイルが無いときは起動せず、今の起動に失敗したときと同じく次の手段（最後はアプリの中の選択画面）へ進む。
- **FR-007**: Windows では、起動の最初（DLL を名前で読む前）に、DLL を探す順から作業フォルダを外す。アプリのフォルダ・システムのフォルダ・Windows のフォルダ・PATH は残す。設定に失敗しても起動は止めない（今と同じ探し方のまま続ける）。`vulkan-1.dll` が読めないときは、今と同じ `error.LibraryNotFound` にする。
- **FR-008**: `--ffmpeg` と `ZVR_FFMPEG` の扱い、探す順（`EXP-014`）、選んだ ffmpeg の出どころの表示は変えない。
- **FR-009**: 文書を直す。
  - 現行仕様（`specs/current/spec.md`）: `EXP-014` に、Windows では PATH の `ffmpeg.exe` だけを探し、作業フォルダは探さないことを足す。`EXP-015` の失敗の文の例を FR-004 に合わせ、試した ffmpeg が無いとき（候補が 0 件で連番PNG に切り替えたとき）は理由だけを出すことを足す。PowerShell の予備の経路（`:253` の「→ PowerShell → アプリ内ピッカー」）に、システムのフォルダから起動することを足す。Vulkan のローダーを作業フォルダから読まないことを足す。
  - README の「動画の書き出しと ffmpeg」: Windows では PATH の `ffmpeg.exe` だけを探すこと、`.cmd`・`.bat` は `--ffmpeg` か `ZVR_FFMPEG` で指定すること、区切りの無い名前を指定すると作業フォルダから探されることを足す。
  - backlog: macOS の名前だけの `dlopen` の件を候補として足す。

### Key Entities

- **ffmpeg の候補**: 書き出しで試す ffmpeg の絶対パス（指定のときは指定のまま）と、その出どころ（指定・環境変数・同梱・PATH）の並び。Windows では 0 件になり得る。
- **PATH で探した結果**: PATH を探したか、探して `ffmpeg.exe` が見つかったか。失敗の文に出す。

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Windows 向けとして候補を作る試験で、PATH に `ffmpeg.exe` が無いとき、候補に区切りの無い名前が 0 件であること。PATH に `ffmpeg.cmd` だけがあるときも 0 件であること。
- **SC-002**: 候補が 0 件のとき、動画でない書き出しが成功し、動画の書き出しが「ffmpeg not found」として扱われることを、試験で確かめること。
- **SC-003**: 失敗の文の試験で、試した候補だけが並び、PATH で見つからなかったことが出ること。
- **SC-004**: PowerShell の起動の引数の試験で、最初の引数が `<システムのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` であること。システムのフォルダが取れないときは起動しないこと。
- **SC-005**: Linux と macOS の候補と失敗の文の試験の期待値が、今と同じであること。
- **SC-006**: 既存の試験が、期待値を変えたものを除き、すべて通ること。期待値を変えた試験は、名前と理由を記録に書く。
- **SC-007**: 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）が通ること。
- **SC-008**: Windows の実機で、利用者が次を確かめること（012 の実機の確かめと一緒に行える。手順は `quickstart.md` の 4）。
  - 作業フォルダに置いた偽の `ffmpeg.exe` が、H.264 の書き出しで動かない。
  - PATH に入れた本物の ffmpeg（winget などで入れたものを含む）で、H.264 の書き出しができる。
  - 同梱の ffmpeg で、VP9・AV1 の書き出しが今と同じにできる。
  - ZiVRA が今と同じに起動し、ファイルとフォルダの画面が今と同じに出る（回帰の確かめ）。
  - FR-006（PowerShell）と FR-007（DLL）は、ふつうの PC では直す前と後を見分けられない。Vulkan の無い環境や、Win32 のダイアログが出せない環境が無ければ、「未確認（理由）」として記録する。

## Assumptions

- 手元には Windows の実機が無い。Windows の振る舞いは、試験とクロスビルドで確かめられる所までにし、実機の確かめは利用者に頼む（SC-008）。
- Windows で ffmpeg を作業フォルダにだけ置いて使っていた人、PATH に `.cmd`・`.bat`・`.com` だけを置いていた人、PATH の相対パスの項目に置いていた人は、`--ffmpeg` か `ZVR_FFMPEG` で指定する必要がある。そういう使い方をしている人はまだいないものとする（2026-12-19、利用者）。
- PATH の `ffmpeg.exe` は、今の `fileExists`（`statFile`）で見つかる形のファイルかリンクであるものとする。winget のリンクのように、`statFile` が「ファイル」と見ない種類のリンクがあると、今は区切りの無い名前への退避で動いていたものが、021 のあとは見つからなくなる。実機でしか確かめられない（SC-008）。
- main から変わる出力は、Windows で PATH に `ffmpeg.exe` が無いときの失敗の文と GUI の確かめの画面の、試した ffmpeg の一覧（FR-004）だけ。ログの数え方や監視に効くものは無い。
- 利用者が `--ffmpeg`・`ZVR_FFMPEG` で `.bat`・`.cmd` を指定したときの引数は、Zig 0.17.1 の標準ライブラリが `cmd.exe /d /e:ON /v:OFF /c` の形でエスケープする（BatBadBut への対処。改行などのエスケープできない文字はエラーにする）。021 ではこの扱いを変えない。
