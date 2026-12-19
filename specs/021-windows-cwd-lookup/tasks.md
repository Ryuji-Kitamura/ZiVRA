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
- [X] T018 [US2] `src/platform/dialog.zig`: Windows で `std.os.windows.getSystemDirectoryWtf16Le()` から UTF-8 のシステムのフォルダを作り、`buildArgv` に渡す。ファイルが無ければ起動せずに次の手段へ（今の `std.process.run` の失敗と同じ扱い、`:93-103`）。T017 が緑。根拠: FR-006、`research.md` 5 節

**Checkpoint**: US2 だけで確かめられる。

---

## Phase 5: US3 — 作業フォルダの DLL が読まれない（P3）

**Goal**: 起動の最初に、DLL を探す順から作業フォルダを外す。

**Independent Test**: Linux では何もしないこと、Windows 向けのビルドが通ること（実機での見分けは `quickstart.md` 4 の注意のとおり）。

- [X] T019 [P] [US3] `src/platform/dll_search.zig`（新規。`src/platform/root.zig` から公開する）: `excludeWorkingDirectory()`。Windows では `extern "kernel32" fn SetDllDirectoryW(?[*:0]const u16) callconv(.winapi) BOOL` に空の文字列を渡し、失敗は捨てる。ほかの OS では何もしない。Linux で呼んで何も起きない試験を 1 つ置き、`zig build test` に入ることを確かめる。根拠: FR-007、`research.md` 6 節
- [X] T020 [US3] `src/root.zig`（`platform_dialog` などと同じ形で `platform_dll_search` を公開）・`src/main.zig`: `main` の最初の文で `zvr.platform_dll_search.excludeWorkingDirectory()` を呼ぶ。根拠: FR-007、`contracts/messages.md` 6

**Checkpoint**: US3 だけで確かめられる。

---

## Phase 6: 仕上げ

- [ ] T021 [P] `specs/current/spec.md`: EXP-014（Windows の PATH の探し方、区切りの無い名前に退避しないこと）、EXP-015（失敗の文の PATH の注記、`none`、試したものが無いときは理由だけを出すこと）、PowerShell の行（今 `:253`）、Vulkan のローダーの記述（作業フォルダを外すこと）を直す。根拠: FR-009
- [ ] T022 [P] `README.md` の「動画の書き出しと ffmpeg」: Windows では PATH の `ffmpeg.exe` だけを探すこと、`.cmd`・`.bat` は `--ffmpeg`・`ZVR_FFMPEG` で指定すること、`--ffmpeg ffmpeg` のような区切りの無い名前の指定は今と同じに動く（作業フォルダも探される）こと。根拠: FR-009、spec の Clarifications
- [ ] T023 [P] `specs/backlog.md`: macOS の Vulkan のローダーを名前だけで `dlopen` している件（`src/platform/window.zig:185-196`）を、新しい項目として足す。根拠: FR-009
- [ ] T024 `zig build test --summary all` がすべて通る。試験の数を T001 と比べて記録に書く。根拠: SC-005・SC-006
- [ ] T025 5 つのクロスビルド（`quickstart.md` 2）が通る。根拠: SC-007、憲章 VI
- [ ] T026 `quickstart.md` 3 の文書の確かめ。根拠: FR-009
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

（実装のときに、試験の数、期待値を変えた試験とその理由、確かめた結果を書く。）
