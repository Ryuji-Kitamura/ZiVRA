# Research: Windows で、作業フォルダに置かれたプログラムを動かさない（`021-windows-cwd-lookup`）

調べた日: 2026-12-19。分岐元 `699133e`。Zig の標準ライブラリは、docker のイメージ `zvr-dev:latest` の `/opt/zig/lib/std`（`zig version` は 0.17.1）を読んだ。Windows の実機では確かめていない。

## 1. PATH の候補の作り方（FR-001）

- Decision: `ffmpeg_locator.resolve` で、`Inputs.windows` が真のとき、PATH の候補が見つからなければ候補を入れない。区切りの無い `"ffmpeg"` への退避は、`windows` が偽のときだけ残す。見つかったときの扱い（絶対パスの項目の `ffmpeg.exe` のファイルだけを見る）は今のまま。
- Rationale: 区切りの無い名前を Zig の標準ライブラリで起動すると、作業フォルダ → PATH の順に、PATHEXT の拡張子を付けて探す（`std/Io/Threaded.zig` の 16300〜16333 行・16607〜16626 行）。`exe` の指定（`.detect`・`.search`）を変えても、相対の名前はまず作業フォルダで探される（16077〜16081 行）。標準ライブラリの指定では避けられないので、絶対パスだけを渡す。
- Alternatives considered:
  - 一覧に残して起動の直前に飛ばす（spec の Clarifications の案 A）: 失敗の文に試していない候補が並ぶので採らない（利用者）。
  - `SearchPathW` で PATH を探す: Windows の API で、Linux で試験できない。今の `findOnPath` は OS によらず試験できる。

## 2. 候補が 0 件のとき（FR-003）

- Decision: `export_config.validateConfig` の「候補が 0 件ならエラー」（`export_config.zig:747`）を外す。「パスが空の候補があればエラー」（`:748`）は残す。動画の書き出しは、`chooseFfmpeg` が候補 0 件で `ffmpeg_not_found` を返す今の動き（ループを 1 回も回らず `any_answered` が偽）をそのまま使う。
- 0 件になるのは、Windows で指定が無く、実行ファイルのフォルダが取れず（`exe_dir` が `null`）、PATH にも無いときだけ。同梱の候補は、ファイルがあるかを見ずに並びに入る（`ffmpeg_locator.zig:91-93`）。そのため、同梱の ffmpeg が無いインストールでも、ふつうは `bundled <無いパス>` が並び、失敗の文は `tried ffmpeg: bundled <パス>, path (ffmpeg.exe not found on PATH)` と `ffmpeg not found` になる。
- Rationale: 確かめは形式を決める前に走る（`video_exporter.zig:208`）ので、0 件を許さないと内蔵の形式の書き出しまで失敗する。`chooseFfmpeg` と `checkVideoFfmpeg`（`ffmpeg_job.zig:178-251`）は、0 件でも `ffmpeg_not_found` を返し、`tried` は空になる。
- Alternatives considered: 動画のときだけ 0 件をエラーにする: 動画の失敗は `ffmpeg_not_found` として扱う決まり（GUI は尋ねる、CLI は終了コード 1）があるので、別のエラーにしない。

## 3. 起動の手前の確かめ（FR-002）

- Decision: `ffmpeg_job.chooseFfmpeg` に `windows: bool` を足す。真のとき、出どころが指定（`option`・`env`）でなく、Windows の絶対パス（`std.fs.path.isAbsoluteWindows`）でない候補は、起動せずに飛ばす。呼び出し元（`checkVideoFfmpeg`・`frame_sink.zig:226`・試験）は `builtin.os.tag == .windows` を渡す。
- Rationale: 製品の経路は `resolveFfmpegCandidates` で上書きするので、区切りの無い名前が届くのは試験だけ（spec の「調べたこと」）。それでも、既定の値（5 か所）が将来の経路で残ったときに作業フォルダを探さないよう、起動の手前の 1 か所で止める。`windows` を引数にすれば、Linux で試験できる。
- Alternatives considered: 既定の値（`default_candidates` など）を Windows で空にする: 0 件の確かめを外しても、既定の値を前提にした試験が多く、変更が広がる。手前の確かめで足りる。

## 4. PATH で見つからなかったことを出す（FR-004）

- Decision: `ffmpeg_locator.resolve` の結果を、候補の並びと「PATH を探して `ffmpeg.exe` が見つからなかった」の真偽（`path_missing`）の 2 つにする（`Resolved`）。`path_missing` は、Windows で指定が無く、PATH で見つからなかったときだけ真。CLI・MCP・GUI は、候補と一緒にこの真偽を持ち回る（`ExportConfig`・`StudioHost`・`McpServer` に欄を足す）。文の形は `contracts/messages.md`。
- Rationale: 候補の並びから「PATH の候補が無い」ことを読み取る形は、Linux の試験（PATH の候補を含まない並びを渡すもの。`tool_options.zig:425-435` など）の文を変えてしまい、FR-005 に反する。真偽を別に持てば、Linux では常に偽で、文は今と同じ。
- 配線の試験: `resolve` が `path_missing` を真にするのは `windows` が真のときだけで、製品の経路（`cli/commands.zig:68` の `resolveFfmpegCandidates`）は `builtin` で決まる。既定が `false` なので、3 つの経路（`commands.zig:1289` GUI、`:1907` export、`:2115` MCP）のどれかで欄を入れ忘れても、Linux の試験は通ってしまう。そこで `resolveFfmpegCandidates` の手前で `Inputs`（`windows` を含む）を差し替えられる形にし、CLI の標準エラー、MCP の text、GUI の `FallbackPrompt` の 3 つに、`path_missing` が真のときの試験を 1 つずつ置く。
- Alternatives considered:
  - パスの空の候補を「見つからなかった」の印として並びに入れる: `validateConfig` の空のパスの確かめと、`chooseFfmpeg` の起動に紛れ込む。
  - 印を持たず、文に何も足さない: 「PATH を探していない」のか「探して無かった」のかが文から分からない（利用者が足すと決めた）。

## 5. PowerShell の場所（FR-006）

- Decision: Windows では、標準ライブラリの `std.os.windows.getSystemDirectoryWtf16Le()`（`os/windows.zig:6019-6027`。`GetSystemDirectoryW` と同じ値で、PEB から読む）でシステムのフォルダを取り、`<システムのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` を作る。ファイルの有無は前もって見ない。そのパスにファイルが無ければ起動に失敗し、今の起動の失敗と同じく次の手段（`dialog.show` のループの `continue`）へ進む。システムのフォルダが取れないときは、`buildArgv` が `null` を返して PowerShell の経路を飛ばす。`buildArgv` はシステムのフォルダを引数で受け取る形にして、Linux で試験する。
- Rationale: 環境変数（`%SystemRoot%`）は利用者や親のプロセスが変えられる。`dialog.show` は環境変数を受け取っていない（`dialog.zig:89`）。標準ライブラリに関数があるので、新しく `extern` を書かずに済む。
- Alternatives considered:
  - `%SystemRoot%\System32\…`: 上の理由で採らない。
  - `System32` の直下の `powershell.exe`: ふつうそこには無い（Microsoft の文書では場所の記述を見つけられず、実機でも確かめていない。SC-008 で確かめる）。
  - 予備の経路をなくす: 現行仕様の画面の出し方が変わるので採らない（利用者）。

## 6. DLL を探す順から作業フォルダを外す（FR-007）

- Decision: Windows では、`main` の最初（`commands.run` より前）に、kernel32 の `SetDllDirectoryW` を空の文字列で 1 回呼ぶ。宣言は `src/platform/` の新しいファイル（`dll_search.zig`）に置き、Windows のほかでは何もしない関数にする。失敗しても起動は続ける。
- Rationale:
  - Microsoft Learn「SetDllDirectoryW」: 空の文字列を渡すと、作業フォルダを DLL を探す順から外す。アプリのフォルダ・システムのフォルダ・PATH は残るので、`zvr.exe` の隣や PATH に置いた `vulkan-1.dll` は今までどおり読める（spec の Clarifications）。
  - 名前だけで読むほかの DLL（`kernel32`・`user32`・`comdlg32`・`shell32`・`ole32`）も、KnownDLLs かどうかによらず、作業フォルダから読まれなくなる。
  - 標準ライブラリに `SetDllDirectoryW` の宣言は無い（`std` を grep して見つからなかった）。今の `LoadLibraryA` と同じく、自前で `extern "kernel32"` を書く。
- Alternatives considered:
  - `LoadLibraryExA` に `LOAD_LIBRARY_SEARCH_SYSTEM32`: `vulkan-1.dll` をシステムのフォルダだけから読む。隣や PATH の Vulkan が読めなくなるので採らない（利用者）。
  - `SetDefaultDllDirectories`: プロセス全体で PATH も外す。GPU のドライバが名前だけで読む DLL に効くおそれがある（未確認。実機が要る）。
- 子プロセス: Microsoft Learn「SetDllDirectoryA function」によると、パッケージ化されていない Win32 のプロセスでは、この設定は呼んだプロセスから起動した子プロセスの DLL を探す順にも効く。ZiVRA から起動する ffmpeg と PowerShell も、起動のときに作業フォルダの DLL を読まなくなる。空の文字列なので、ほかのフォルダを足すことは無く、害は無い見込み（実機では確かめていない）。
- 確かめられないこと: ドライバへの影響と、子プロセスで実際にどう効くかは、実機が要る（SC-008）。

## 7. `.bat`・`.cmd` の扱い（spec の Clarifications）

- Decision: PATH では `ffmpeg.exe` だけを探す（今の `findOnPath` のまま）。利用者が `--ffmpeg`・`ZVR_FFMPEG` で `.bat`・`.cmd` を指定したときの扱いは変えない。
- Rationale: Zig 0.17.1 の標準ライブラリは、`.bat`・`.cmd` を `cmd.exe /d /e:ON /v:OFF /c "…"` の形で起動し、引数を BatBadBut の報告で勧められている方法でエスケープする。NUL・LF・CR を含む引数はエラーにする（`Io/Threaded.zig` の `argvToScriptCommandLineWindows`・`ArgvToScriptCommandLineError`）。指定したときの安全は標準ライブラリに任せられる。

## 8. 検証の進め方（憲章 III・VI）

- Decision:
  - Quint: 状態の移り変わり（読み込みと再生の同期）は変わらないので、新しいモデルは作らない。今のモデルが今のまま通ることを確かめる。
  - ファジング: 新しい解析の処理は無いので、足さない。
  - Vulkan: shader と描画は変えない。`zig build test` を llvmpipe で流す。
  - 試験: `windows` を引数にした純粋な関数（候補の作り方、起動の手前の確かめ、PowerShell の引数、文の書き方）を Linux で試す。
  - 5 つのクロスビルドで、Windows 向けの `extern` と標準ライブラリの呼び出しがビルドできることを確かめる。
  - CI（`.github/workflows/release.yml`）は Windows でクロスビルドとインストーラーを作るだけで、Windows の上で `zig build test` は流さない。`builtin.os.tag == .windows` で分かれる所は、どこでも試験されない。そのため、Windows の分かれ目は `windows` の引数を受け取る関数に寄せ、`builtin` を読むのは呼び出しの 1 か所だけにする。
  - Windows の実機の確かめは利用者が行う（SC-008）。
