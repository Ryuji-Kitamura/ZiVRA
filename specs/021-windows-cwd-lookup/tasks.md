# Tasks: Windows で、作業フォルダに置かれたプログラムを動かさない（`021-windows-cwd-lookup`）

**Input**: `specs/021-windows-cwd-lookup/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/messages.md`・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。

**Tests**: 要る。振る舞いの変わる所は、試験を先に足して（または直して）赤にし、実装で緑にする（憲章 V）。Windows の分かれ目は、`windows` を引数で受け取る関数で Linux から試す（`research.md` 8 節。CI は Windows の上で試験を流さない）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] 説明（ファイルのパス）。根拠: FR・SC`。`[P]` は並べて進めてよいもの。`[US1]`〜`[US3]` は spec のユーザーストーリー（US1 ffmpeg、US2 PowerShell、US3 DLL）。
- 1 つのブランチ（`021-windows-cwd-lookup`）で進める。US1・US2・US3 は触るファイルが重ならない（US1: `src/export/`・`src/export_config/`・`src/media/`・`src/mcp/`・`src/cli/`・`src/studio/`・`src/ui/`。US2: `src/platform/dialog.zig`。US3: `src/platform/dll_search.zig`・`src/platform/root.zig`・`src/root.zig`・`src/main.zig`）。
- ビルド・試験は docker の中で流す（`.refactor/scripts/zrun.sh`。同時に動く箱は 2 つまで、箱ごとに 4.5GiB）。ボリュームは `zvr-021-*`。
- 行番号は 2026-12-19 の `699133e`。ずれていたら名前で探す。
- 期待値を変えた試験は、名前と理由を末尾の「記録」に書く（SC-006）。

---

## Phase 1: 準備

- [X] T001 分岐元で `zig build test --summary all` を流し、試験の数を記録に書く。根拠: SC-006
- [X] T002 [P] 今の 8 つの Quint のモデル（014 の `tasks.md` の T003 と同じ 8 つ）が書き換わっていないことを sha256 で確かめ、014 の記録と同じならその結果を使う。根拠: 憲章 III、`research.md` 8 節

---

## Phase 2: 基礎

なし（US1〜US3 は互いに依存しない）。

---

## Phase 3: US1 — 作業フォルダの ffmpeg が書き出しで動かない（P1）

**Goal**: Windows で、PATH に無い ffmpeg を区切りの無い名前で起動しない。候補が 0 件でも内蔵の形式は書ける。失敗の文に、PATH で見つからなかったことが出る。

**Independent Test**: `windows = true` を渡した試験で、候補に区切りの無い名前が無く、失敗の文が `contracts/messages.md` の 1・3・4 の例になる。`windows = false` では今と同じ。

### 試験を先に（赤を確かめる）

- [X] T003 [P] [US1] `src/export/ffmpeg_locator.zig` の試験: `resolve` の返り値を `Resolved`（`data-model.md` の `Resolved.candidates`・`Resolved.path_missing`）として、(a) Windows で PATH に `ffmpeg.exe` が無いと区切りの無い名前が 0 件で `path_missing` が真、(b) PATH に `ffmpeg.cmd` だけでも同じ、(c) PATH が `null` でも同じ、(d) Windows で `exe_dir` も `null` なら候補 0 件、(e) 指定があれば `path_missing` は偽、(f) Linux では今と同じ並び（区切りの無い `"ffmpeg"` を含む）で `path_missing` は偽。今の試験「no PATH hit keeps the bare name; Windows uses ffmpeg.exe」（`:195-205`）は、Linux の部分を残し Windows の部分を (a) に合わせて直す（記録に書く）。根拠: FR-001・FR-005、SC-001・SC-005
- [X] T004 [P] [US1] `src/export_config/export_config.zig` の試験: 候補 0 件の `ExportConfig` が `validateConfig` を通る。パスが空の候補はエラーのまま。`src/media/video_exporter.zig` の試験: 候補 0 件で PNG（内蔵の形式）が書け、動画（`fail`）は `FfmpegNotFound`、`png_sequence` では連番PNG に切り替わり `fallback.ffmpeg` が `null`。根拠: FR-003、SC-002、`data-model.md` の「ExportConfig の確かめ」
- [X] T005 [P] [US1] `src/media/ffmpeg_job.zig` の試験: `chooseFfmpeg`・`checkVideoFfmpeg` に `windows = true` を渡すと、区切りの無い `bundled`・`path` の候補は `probe_fn` を呼ばずに飛ばし、`option`・`env` の区切りの無い名前は呼ぶ。`windows = false` では今と同じに呼ぶ。候補 0 件で `ffmpeg_not_found`・`tried` が空。根拠: FR-002・FR-003、`data-model.md` の「起動の手前の確かめ」
- [X] T006 [P] [US1] `src/mcp/tool_options.zig` の試験: `writeTriedFfmpeg` に `path_missing` を渡す形にし、(a) 候補ありで真 → `…, path (ffmpeg.exe not found on PATH)`、(b) 0 件で真 → `none (ffmpeg.exe not found on PATH)`、(c) 偽 → 今と同じ（`:425-435` の今の期待値を変えない）。根拠: FR-004・FR-005、SC-003、`contracts/messages.md` 1
- [X] T007 [P] [US1] `src/ui/ui_state.zig`・`src/ui/studio_overlay.zig` の試験: `FallbackPrompt.init` に `path_missing`（`data-model.md` の `FallbackPrompt.path_missing`）を渡すと、試した候補の行の後に「探した場所: PATH（ffmpeg.exe は見つかりませんでした）」の行が出る。0 件ならこの 1 行だけ。偽なら今と同じ。行の数が `max_tried` 以内で、論理 800x600・拡大率 2.0 でモーダルに収まる。根拠: FR-004、`contracts/messages.md` 4

### 実装

- [X] T008 [US1] `src/export/ffmpeg_locator.zig`: `Resolved` を足し、`resolve` が返す。Windows で PATH に無ければ候補を入れず `path_missing` を真にする（`research.md` 1 節・4 節）。T003 が緑。根拠: FR-001
- [X] T009 [US1] `src/export_config/export_config.zig`: 候補 0 件のエラー（`:747`）を外し、`ExportConfig.ffmpeg_path_missing`（`data-model.md`）を足す。T004 の `export_config` の部分が緑。根拠: FR-003
- [X] T010 [US1] `src/media/ffmpeg_job.zig`: `chooseFfmpeg`・`checkVideoFfmpeg` に `windows: bool` を足し、起動の手前の確かめを入れる。製品の呼び出し元（`src/media/frame_sink.zig:226`、`src/studio/studio_host.zig:2779`・`:2795`）は `builtin.os.tag == .windows` を渡す。試験の呼び出し（`ffmpeg_job.zig`・`video_exporter.zig:538-562`）は `false` を渡し、期待値は変えない。T004・T005 が緑。根拠: FR-002・FR-003
- [X] T011 [US1] `src/mcp/tool_options.zig`: `writeTriedFfmpeg` に `path_missing` を足す。T006 が緑。根拠: FR-004
- [X] T012 [US1] `src/ui/ui_state.zig`・`src/ui/studio_overlay.zig`: `FallbackPrompt.path_missing` と「探した場所: PATH（…）」の行。T007 が緑。根拠: FR-004

### 配線（CLI・MCP・GUI）

- [X] T013 [US1] `src/cli/commands.zig`: `resolveFfmpegCandidates` が `Resolved` を返し、`Inputs` を試験から差し替えられる形にする（今の `process_environ` と同じく、試験では差し替えた値を使う）。3 つの呼び出し（`:1289` GUI、`:1907` export、`:2115` MCP）で、候補と `path_missing` を `StudioWindowOptions`・`ExportConfig`・`McpServer` に渡す。失敗の文（`:1994-1996`）で `cfg.ffmpeg_path_missing` を `writeTriedFfmpeg` に渡す。根拠: FR-004、`research.md` 4 節
- [X] T014 [US1] `src/mcp/server.zig`: `McpServer.ffmpeg_path_missing` を足し、失敗の文（`:2452-2454`）に渡す。成功の応答の `ffmpeg_source`・`ffmpeg_path` は `null` なら出さない（今の `:1325` のまま。0 件の切り替えで確かめる）。根拠: FR-004、`contracts/messages.md` 2a・3
- [X] T015 [US1] `src/studio/studio_host.zig`: `StudioWindowOptions`・`StudioHost` に `ffmpeg_path_missing` を足し、`studioVideoPrecheck`（`:2493`）と `studioFallbackPromptAfter`（`:2968`）から `FallbackPrompt.init` に渡す。0 件のとき完了の画面に ffmpeg の表示が出ないこと（`setExportResultFfmpeg` に `null`）を確かめる。根拠: FR-003・FR-004、`contracts/messages.md` 2a・4
- [X] T016 [US1] 配線の試験を 3 つ足す（既定が偽なので、入れ忘れは配線の試験でしか見つからない。`research.md` 4 節）: (a) CLI `zvr export` を `windows = true`・PATH に無い `Inputs` で動画（`fail`）にし、標準エラーの `tried ffmpeg:` の行が `contracts/messages.md` 1 の形、(b) MCP `zvr_export_media` の text が 3 の形、(c) GUI の `studioVideoPrecheck` が返す `FallbackPrompt` の `path_missing` が真。ファイル: `src/cli/commands.zig`・`src/mcp/server.zig`・`src/studio/studio_host.zig`。根拠: FR-004、SC-003

**Checkpoint**: US1 だけで、Windows の ffmpeg の件が直り、試験で確かめられる（MVP）。

---

## Phase 4: US2 — 作業フォルダの powershell.exe が動かない（P2）

**Goal**: ダイアログの予備の経路で、PowerShell をシステムのフォルダから絶対パスで起動する。

**Independent Test**: `buildArgv` にシステムのフォルダを渡した試験で、最初の引数が `<そのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` になる。

- [X] T017 [P] [US2] `src/platform/dialog.zig` の試験: `buildArgv` の `.powershell` にシステムのフォルダ（例 `C:\Windows\System32`）を渡すと、最初の引数が `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe` で、ほかの引数は今と同じ（`:896-909` の試験を直す。記録に書く）。システムのフォルダが無い（`null`）ときは `.powershell` の経路を飛ばす。根拠: FR-006、SC-004、`contracts/messages.md` 5
- [X] T018 [US2] `src/platform/dialog.zig`: Windows で `std.os.windows.getSystemDirectoryWtf16Le()` から UTF-8 のシステムのフォルダを作り、`buildArgv` に渡す。ファイルが無ければ起動に失敗して次の手段へ（今の `std.process.run` の失敗と同じ扱い、`:93-103`。前もってファイルの有無は見ない）。T017 が緑。根拠: FR-006、`research.md` 5 節

**Checkpoint**: US2 だけで確かめられる。

---

## Phase 5: US3 — 作業フォルダの DLL が読まれない（P3）

**Goal**: 起動の最初に、DLL を探す順から作業フォルダを外す。

**Independent Test**: Linux では何もしないこと、Windows 向けのビルドが通ること（実機での見分けは `quickstart.md` 4 の注意のとおり）。

- [X] T019 [P] [US3] `src/platform/dll_search.zig`（新規。`src/platform/root.zig` から公開する）: `excludeWorkingDirectory()`。Windows では `extern "kernel32" fn SetDllDirectoryW(?[*:0]const u16) callconv(.c) BOOL`（リポジトリの今の kernel32 の宣言と同じ `.c`。x86_64 の Windows では同じ規約） に空の文字列を渡し、失敗は捨てる。ほかの OS では何もしない。Linux で呼んで何も起きない試験を 1 つ置き、`zig build test` に入ることを確かめる。根拠: FR-007、`research.md` 6 節
- [X] T020 [US3] `src/root.zig`（`platform_dialog` などと同じ形で `platform_dll_search` を公開）・`src/main.zig`: `main` の最初の文で `zvr.platform_dll_search.excludeWorkingDirectory()` を呼ぶ。根拠: FR-007、`contracts/messages.md` 6

**Checkpoint**: US3 だけで確かめられる。

---

## Phase 6: 仕上げ

- [X] T021 [P] `specs/current/spec.md`: EXP-014（Windows の PATH の探し方、区切りの無い名前に退避しないこと）、EXP-015（失敗の文の PATH の注記、`none`、試したものが無いときは理由だけを出すこと）、PowerShell の行（今 `:253`）、Vulkan のローダーの記述（作業フォルダを外すこと）を直す。根拠: FR-009
- [X] T022 [P] `README.md` の「動画の書き出しと ffmpeg」: Windows では PATH の `ffmpeg.exe` だけを探すこと、`.cmd`・`.bat` は `--ffmpeg`・`ZVR_FFMPEG` で指定すること、`--ffmpeg ffmpeg` のような区切りの無い名前の指定は今と同じに動く（作業フォルダも探される）こと。根拠: FR-009、spec の Clarifications
- [X] T023 [P] `specs/backlog.md`: macOS の Vulkan のローダーを名前だけで `dlopen` している件（`src/platform/window.zig:185-196`）を、新しい項目として足す。根拠: FR-009
- [X] T024 `zig build test --summary all` がすべて通る。試験の数を T001 と比べて記録に書く。根拠: SC-005・SC-006
- [X] T025 5 つのクロスビルド（`quickstart.md` 2）が通る。根拠: SC-007、憲章 VI
- [X] T026 `quickstart.md` 3 の文書の確かめ。根拠: FR-009
- [ ] T027 Windows の実機の確かめ（`quickstart.md` 4）は利用者に頼む。結果が出るまで、FR-006・FR-007 を含めて「未確認（理由）」として記録に書く。根拠: SC-008

---

## Dependencies & Execution Order

- Phase 1 → US1・US2・US3（互いに独立。並べて進められる）→ Phase 6。
- US1 の中: T003〜T007（試験。並べてよい）→ T008 → T009 → T010 → T011・T012 → T013 → T014・T015 → T016。
  - T009 の `ExportConfig` の欄と T008 の `Resolved` が、T013 の配線の前に要る。
- US2: T017 → T018。US3: T019 → T020。
- T021〜T023 は実装と並べてよい。T024〜T026 はすべての実装の後。

## Parallel Example

```text
# US1 の試験を並べて書く
T003 ffmpeg_locator.zig / T004 export_config.zig・video_exporter.zig / T005 ffmpeg_job.zig / T006 tool_options.zig / T007 ui_state.zig・studio_overlay.zig

# ストーリーを並べる
US1（T003〜T016）と US2（T017〜T018）と US3（T019〜T020）
```

## Implementation Strategy

- MVP は US1（ffmpeg）。報告のあった件で、影響がいちばん大きい。
- US2・US3 は小さいので、US1 と並べて済ませる。
- 最後に文書・試験・クロスビルド（Phase 6）。push と PR は、頼まれてから。

---

## 記録

- T001: 分岐元（`699133e`）の写しを空のボリュームで流し、863/863 が通った（46/46 steps）。最初に作業ツリーで流した 1 回目は、流している間にファイルを書き換えたので使わない。
- T002: 8 つの Quint のモデルの sha256 の先頭は、014 の記録と同じ（001 977b1b2c7947f47c、002 cfa7b2be705fd619、003 5c7affd2d6576b64、005 2e06529e9cfec3cd、008 3f330c56b0f46c06、011 1d618432ff665bd5、012 728fa30a9062aa6c、013 9d6299cd66af7778）。モデルは書き換えていないので、前の結果をそのまま使う。
- 赤の確かめ: `ffmpeg_locator.zig` は単体の `zig test` で、`resolve` の返り値の形が無いことによるコンパイルエラーを確かめた。ほかのファイルはモジュールでつながっていて単体で流せないため、試験と実装をまとめて書き、全体のビルドで確かめた。
- 期待値を変えた試験（どれも、呼び出しの形が変わったため。期待する値は変えていない）:
  - `ffmpeg_locator.zig`「no PATH hit keeps the bare name; Windows uses ffmpeg.exe」: Linux の部分を「off Windows, no PATH hit keeps the bare name」として残し、Windows の部分は「on Windows, no PATH hit adds no bare name and sets path_missing」に移した（Windows では区切りの無い名前を入れなくなったため。FR-001）。
  - `ffmpeg_locator.zig` のほかの試験 3 つ: 返り値が `Resolved` になったので `.candidates` を読む形にした。
  - `ffmpeg_job.zig`・`video_exporter.zig` の `chooseFfmpeg`・`checkVideoFfmpeg` の呼び出し 12 か所: 引数 `windows` に `false` を渡す。
  - `tool_options.zig` の `writeTriedFfmpeg` の試験: 引数 `path_missing` に `false` を渡す。
  - `studio_overlay.zig` の `FallbackPrompt.init` の呼び出し 7 か所: 引数 `path_missing` に `false` を渡す。
  - `dialog.zig` の `buildArgv` の試験 4 つ: 返り値が `?` になり、引数 `system_dir` を足した（PowerShell は `C:\Windows\System32` を渡し、最初の引数の確かめを新しい試験に分けた）。
- 試験の途中で直したもの: T004 で足した「`out.mp4` の 0 件の設定が通る」の行は、動画に動きの設定が要るという別の確かめ（`FormatModeMismatch`）に当たったので外した。0 件の動画は llvmpipe の書き出しの試験で確かめている。
- MCP の配線の試験（T016b）は、`McpServer.ffmpeg_path_missing` を試験で直接入れて、そこから失敗の文と応答までを確かめた。`runStdio` の中の代入（`server.ffmpeg_path_missing = ffmpeg.path_missing`）と、`commands.zig` の `zvr mcp` の経路は、標準入出力の MCP の起動が要るので試験で通していない。端から端まで通したのは CLI の `zvr export` の経路（T016a）だけ。
- T015 の「0 件のとき完了の画面に ffmpeg を出さない」は、試験ではなく次の 2 つで確かめた。`setExportResultFfmpeg`（`studio_overlay.zig:1153-1158`）が `null` なら何も入れずに戻り、表示は中身が空なら描かない（`:7369`）ことをコードで読んだ。`video_exporter.zig` の試験で、0 件の書き出しの `res.ffmpeg` が `null` になることを確かめた。
- Windows の「絶対パス」の判定（`std.fs.path.isAbsoluteWindows`。`findOnPath` は Windows の上では同じ判定になる、`mayStart` もこれを使う）を Zig 0.17.1 で確かめた。`\tools\ffmpeg.exe`（ドライブ無し）は真、`C:ffmpeg.exe`・`C:tools` は偽、`C:\tools\ffmpeg.exe` と `\\srv\share\ffmpeg.exe` は真。PATH に `\tools` のようなドライブの無い項目があると、作業フォルダのあるドライブの `\tools` が探される。main と同じ振る舞いで、021 では変えていない（相談の項目にする）。
- GUI の配線の試験（T016c）は、`runStudioWindow` が `StudioWindowOptions` から `StudioHost` を作るのと同じ形を試験の中で作って確かめた。`runStudioWindow` の中の 1 行（`var host: StudioHost = .{ ... }`）そのものは、窓が要るので試験で通していない。
- T024: 空のボリューム（`zvr-021-final`）で 873/873 が通った（46/46 steps）。分岐元の 863 に、足した 10 個（`ffmpeg_locator` 3、`video_exporter` 1、`ffmpeg_job` 1、`tool_options` 1、`studio_overlay` 1、`studio_host` 1、`dialog` 1、`dll_search` 1）を足した数と合う。MCP と CLI の配線の試験は、既存の試験の中に足したので数は増えない。標準エラーの `failed command` の行は分岐元と同じ 3 つで、試験が出した記録の見出し（失敗ではない）。
- T025: x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos の `zig build -Dtarget=<t>` がすべて終了コード 0。
- T026: `specs/current/spec.md`（EXP-014・EXP-015、PowerShell の行、PLAT-001 の DLL、末尾の「021 の反映で分かった、main からの変化」）、`README.md`（Windows の探し方）、`specs/backlog.md`（macOS の名前だけの `dlopen`。`dlopen(3)` の文書で、制限の無いプロセスでは作業フォルダも探すことを確かめた）が入っている。
- T027: Windows の実機の確かめは未実施（利用者に頼む。`quickstart.md` 4）。FR-006（PowerShell）と FR-007（DLL）は、実機でも直す前と後を見分けにくい（`quickstart.md` 4 の注意）。それまでは、どちらも未確認（Windows の実機が無いため）。
- 2026-12-19 の相談の結果（利用者が了承）:
  - PATH のドライブの無い項目（`\tools` など）は、案 A（main と同じく、絶対パスとして扱う）のままにする。
  - Windows の実機が手元に無いので、`.github/workflows/release.yml` の `package-windows-installer`（windows-latest）に、別の作業フォルダから `zvr.exe --version` を 1 回起動し、終了コードが 0 であることを見る手順を足した。起動の最初（`SetDllDirectoryW`）が実際の Windows で動いて落ちないことまでを見る。T027 の代わりにはならない。このワークフローはタグの push と手動の実行（`workflow_dispatch`）でだけ動くので、PR では動かない。手元では YAML として読めることだけを確かめた（`actionlint` が無いため、ワークフローとしての確かめは未実施）。
