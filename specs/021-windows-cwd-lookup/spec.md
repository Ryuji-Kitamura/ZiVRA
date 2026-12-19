# Feature Specification: Windows で、作業フォルダに置かれたプログラムを動かさない

**Feature Branch**: `021-windows-cwd-lookup`

**Created**: 2026-12-19

**Status**: Draft

**Input**: `specs/backlog.md` の「Windows で、作業フォルダに置かれた ffmpeg が動くことがある（2026-12-19）」と、「実施する feature の分け方（2026-12-19）」の 021。Windows では、PATH に ffmpeg が無いとき、区切りの無い名前 `ffmpeg` に退避するのをやめ、PATH で見つかった絶対パスだけを候補にする。同じ原因の `powershell.exe` と `vulkan-1.dll` も、作業フォルダから読まれないようにする。番号は backlog の予定どおり 021 にした（015 は別の所で進めているため。2026-12-19、利用者）。

## 調べたこと（2026-12-19。分岐元 `699133e`）

- ffmpeg の候補（`src/export/ffmpeg_locator.zig`）
  - 探す順は `--ffmpeg`、`ZVR_FFMPEG`、実行ファイルと同じフォルダ、PATH（`EXP-014`）。ファイルの冒頭のコメントは「実行ファイルのフォルダは実行ファイル自身のパスから取り、作業フォルダからは取らない」としている。
  - PATH のどのフォルダにも ffmpeg が無いと、最後の候補が区切りの無い名前 `"ffmpeg"` になる（`:95`）。候補の出どころは「PATH」と表示される。
  - Zig 0.17.1 の Windows のプロセスの起動は、区切りの無い名前を、作業フォルダ → PATH の順に探す（`std/Io/Threaded.zig` の 16300〜16333 行。backlog の記録）。
  - 区切りの無い `"ffmpeg"` は、ほかに既定の値として 6 か所にある: `ffmpeg_locator.zig:57` の `default_candidates`、それを使う `export_config.zig:317`・`mcp/server.zig:110`・`studio/studio_host.zig:72`、`mcp/tool_options.zig:433`、`media/ffmpeg_job.zig:75`。これらが実際の書き出しで使われるかは、plan で確かめる。
  - 同梱の ffmpeg は libx264・libx265 を持たないので、H.264・H.265 を選ぶと同梱版が飛ばされ、PATH の候補が試される。ffmpeg を同梱しなかったインストーラーでは、どのコーデックでも PATH の候補が試される。
- PowerShell（`src/platform/dialog.zig`）
  - Windows のファイルとフォルダの画面は Win32 のダイアログを使う。`comdlg32.dll`・`shell32.dll`・`ole32.dll` が使えないときだけ、予備として `powershell.exe` を起動する（`:3-7`・`:152-154`）。名前だけで起動しているので、ffmpeg と同じく作業フォルダから探される。
- Vulkan のローダー（`src/platform/window.zig`）
  - Windows では `vulkan-1.dll` を `LoadLibraryA` に名前だけで渡す（`:186`・`:623`）。システムに Vulkan のローダーが無いと、作業フォルダの DLL が読まれ得る。
- ほかに名前だけで読み込む DLL: `kernel32.dll`（`cli/commands.zig:299`・`:321`）、`user32.dll`（`platform/window.zig:1562`、`dialog.zig:689`）、`comdlg32.dll`・`shell32.dll`・`ole32.dll`（`dialog.zig:533`・`:538`・`:595`・`:597`）。これらは Windows の KnownDLLs に入っていて、システムのフォルダから読まれる見込み（未確認。Windows の実機が要るため。plan で文書を確かめる）。
- ほかに名前だけで起動するプログラム: `zenity`・`kdialog`（Linux）、`osascript`（macOS）。Linux と macOS のプロセスの起動は、区切りの無い名前を PATH だけから探すので、作業フォルダからは探さない（PATH に `.` や空の項目があるときを除く）。

## User Scenarios & Testing *(mandatory)*

### User Story 1 — 作業フォルダの ffmpeg.exe が書き出しで動かない（Priority: P1）

Windows の利用者が、他人から受け取った zip を展開したフォルダを作業フォルダにして ZiVRA を使い、H.264 の動画を書き出す。そのフォルダに `ffmpeg.exe` が混ざっていても、それは動かない。PATH に ffmpeg が無ければ、今と同じ「ffmpeg が見つからない」の案内になる。

**Why this priority**: 混ざっていたプログラムが利用者の権限で動くことを防ぐのが、この feature の目的だから。

**Independent Test**: Windows 向けの候補を作る処理に、ffmpeg を持たない PATH と、`ffmpeg.exe` のあるフォルダを作業フォルダとして与え、候補に区切りの無い名前が入らないことを確かめる。

**Acceptance Scenarios**:

1. **Given** Windows で、PATH のどのフォルダにも `ffmpeg.exe` が無い、**When** ffmpeg の候補を作る、**Then** 候補は実行ファイルと同じフォルダの絶対パス（あれば）だけで、区切りの無い名前は入らない。
2. **Given** Windows で、PATH のあるフォルダに `ffmpeg.exe` がある、**When** ffmpeg の候補を作る、**Then** PATH の候補はそのフォルダの絶対パスになる（今と同じ）。
3. **Given** Windows で、使える ffmpeg がどこにも無い、**When** GUI・CLI・MCP で動画を書き出す、**Then** 今と同じく、GUI は連番PNG で書き出すかを尋ね、CLI はエラーで終わり、MCP はエラーを返す。
4. **Given** Linux か macOS、**When** ffmpeg の候補を作る、**Then** 今と同じ候補になる（PATH に無いときの区切りの無い名前を含む）。

---

### User Story 2 — 作業フォルダの powershell.exe がダイアログの予備の経路で動かない（Priority: P2）

Windows で Win32 のダイアログが使えず、予備の PowerShell の経路に入ったときも、作業フォルダに置かれた `powershell.exe` は動かず、Windows のシステムのフォルダの PowerShell が動く。

**Why this priority**: 予備の経路に入るのは Win32 のダイアログが使えないときだけで、起きにくいから。

**Independent Test**: Windows 向けに PowerShell の起動の引数を作る処理を呼び、最初の引数がシステムのフォルダの絶対パスであることを確かめる。

**Acceptance Scenarios**:

1. **Given** Windows で、予備の PowerShell の経路に入った、**When** ダイアログを開く、**Then** 起動するプログラムはシステムのフォルダの `powershell.exe` の絶対パスで、区切りの無い名前ではない。
2. **Given** システムのフォルダの場所が分からない、**When** 予備の経路に入る、**Then** PowerShell を起動せず、ダイアログが使えないときと同じ扱い（アプリの中の選択画面）になる。

---

### User Story 3 — 作業フォルダの vulkan-1.dll が読まれない（Priority: P3）

Windows で ZiVRA を起動したとき、Vulkan のローダーはシステムのフォルダからだけ読まれる。システムに Vulkan が無いときは、作業フォルダに `vulkan-1.dll` があっても読まず、今の「Vulkan のライブラリが見つからない」と同じ扱いになる。

**Why this priority**: システムに Vulkan が無いときだけ起き、そのとき ZiVRA はもともと動かないので、利用者が出会うことは少ないから。

**Independent Test**: Windows 向けのビルドで、Vulkan のローダーを読む呼び出しがシステムのフォルダだけを探す指定になっていることを、試験かビルドの確かめで見る。実機の確かめは利用者が行う。

**Acceptance Scenarios**:

1. **Given** Windows でシステムに Vulkan のローダーがある、**When** ZiVRA を起動する、**Then** 今と同じく起動する。
2. **Given** Windows でシステムに Vulkan のローダーが無く、作業フォルダに `vulkan-1.dll` がある、**When** ZiVRA を起動する、**Then** 作業フォルダの DLL は読まず、ローダーが無いときと同じエラーになる。

---

### Edge Cases

- PATH の項目が相対パスか空のとき: 今と同じく飛ばす（`findOnPath` は絶対パスの項目だけを見ている）。
- `--ffmpeg` や `ZVR_FFMPEG` に区切りの無い名前（`ffmpeg`）を書いたとき: 利用者が選んだ値なので、今と同じくそのまま使う。この feature では変えない。
- PATH に `ffmpeg` という名前のフォルダがあるとき: 今と同じく、ファイルでないものは候補にしない。
- 実行ファイルのフォルダが取れないとき: 今と同じく、その候補を飛ばす。Windows では PATH にも無ければ、候補は空になり、「ffmpeg が見つからない」の扱いになる。
- 区切りの無い `"ffmpeg"` の既定の値（6 か所）が書き出しまで届く経路があるとき: その経路でも Windows で作業フォルダを探さないようにする（FR-002）。

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Windows で ffmpeg の候補を作るとき、PATH のどのフォルダにも ffmpeg が無ければ、PATH の候補を入れない（区切りの無い名前に退避しない）。PATH で見つかったときは、今と同じくその絶対パスを候補にする。
- **FR-002**: Windows で、利用者が `--ffmpeg`・`ZVR_FFMPEG` で指定したときを除き、区切りの無い名前の ffmpeg を起動しない。既定の値として置いた区切りの無い名前が書き出しまで届く経路があれば、その経路も対象にする。
- **FR-003**: Windows で使える ffmpeg が無いときの GUI・CLI・MCP の振る舞い（尋ねる、エラーで終わる、エラーを返す）と案内の文は、今と同じにする。
- **FR-004**: Linux と macOS の ffmpeg の候補と探し方は変えない。
- **FR-005**: Windows のダイアログの予備の経路では、PowerShell をシステムのフォルダの絶対パスで起動する。システムのフォルダが分からなければ起動せず、ダイアログが使えないときと同じ扱いにする。
- **FR-006**: Windows で Vulkan のローダー（`vulkan-1.dll`）は、システムのフォルダからだけ読む。読めなければ、今のローダーが無いときと同じエラーにする。
- **FR-007**: `--ffmpeg` と `ZVR_FFMPEG` の扱い、探す順（`EXP-014`）、書き出しの結果に出す ffmpeg の出どころの表示は変えない。
- **FR-008**: 現行仕様（`specs/current/spec.md`）の ffmpeg を探す順の記述に、Windows では PATH に無いとき作業フォルダを探さないことを足す。README の「動画の書き出しと ffmpeg」の節も同じにする。

### Key Entities

- **ffmpeg の候補**: 書き出しで試す ffmpeg のパスと、その出どころ（指定・環境変数・同梱・PATH）の並び。

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Windows 向けの候補を作る試験で、PATH に ffmpeg が無いとき、候補に区切りの無い名前が 0 件であること。
- **SC-002**: 既存の試験が、期待値を変えたもの（区切りの無い名前を前提にした Windows の試験）を除き、すべて通ること。期待値を変えた試験は、名前と理由を記録に書く。
- **SC-003**: 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）が通ること。
- **SC-004**: Linux と macOS の候補を作る試験の期待値が、今と同じであること。
- **SC-005**: Windows の実機で、作業フォルダに置いた偽の `ffmpeg.exe` が H.264 の書き出しで動かないこと（利用者が確かめる。012 の実機の確かめと一緒に行える）。

## Assumptions

- 手元には Windows の実機が無い。Windows の振る舞いは、試験とクロスビルドで確かめられる所までにし、実機の確かめは利用者に頼む。
- `kernel32.dll`・`user32.dll`・`comdlg32.dll`・`shell32.dll`・`ole32.dll` は KnownDLLs としてシステムのフォルダから読まれるものとして、この feature では変えない。plan で Microsoft の文書を確かめ、違えば相談する。
- ffmpeg を PATH の外の作業フォルダにだけ置いて使っていた利用者は、`--ffmpeg` か `ZVR_FFMPEG` で指定する必要がある。使っている人はまだいないものとする（014 で古い名前を残さなかったときと同じ判断）。
- 振る舞いが変わるのは Windows で ffmpeg が PATH に無いときだけで、ログや監視の数え方に効くものは無い。
