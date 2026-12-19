# Implementation Plan: Windows で、作業フォルダに置かれたプログラムを動かさない（`021-windows-cwd-lookup`）

**Branch**: `021-windows-cwd-lookup` | **Date**: 2026-12-19 | **Spec**: [spec.md](./spec.md)

**Input**: `specs/021-windows-cwd-lookup/spec.md`

## Summary

Windows で、作業フォルダに置かれたプログラムや DLL が、ZiVRA から動かないようにする。

- ffmpeg: PATH に `ffmpeg.exe` が無いとき、区切りの無い名前 `ffmpeg` を候補に入れない。候補が 0 件でも内蔵の形式の書き出しは通す。失敗の文には、試した候補と、PATH で見つからなかったことを出す。起動の手前でも、指定でない区切りの無い名前は起動しない。
- PowerShell（ダイアログの予備の経路）: システムのフォルダの `WindowsPowerShell\v1.0\powershell.exe` を絶対パスで起動する。
- DLL: 起動の最初に、DLL を探す順から作業フォルダを外す。

Linux と macOS の振る舞いは変えない（`research.md`）。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Zig の標準ライブラリ（`std.os.windows.getSystemDirectoryWtf16Le`、`std.fs.path.isAbsoluteWindows`）。kernel32 の `SetDllDirectoryW` を自前の `extern` で宣言する（今の `LoadLibraryA` と同じ形）。新しい外部の依存は足さない。

**Storage**: 変わらない。

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、5 つのクロスビルド。Windows の振る舞いは、`windows` を引数にした関数を Linux で試す。今の 8 つの Quint のモデルは書き換えず、今のまま通ることを確かめる。Windows の実機の確かめは利用者（spec SC-008、`quickstart.md` の 4）。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）。振る舞いが変わるのは Windows だけ。

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: 新しい目標は無い。

**Constraints**:

- Linux と macOS の候補・探し方・失敗の文は変えない（spec FR-005）。
- `--ffmpeg`・`ZVR_FFMPEG`・探す順（EXP-014）・出どころの表示は変えない（spec FR-008）。
- 起動の時間（憲章 IV の 0.2 秒）に効く処理は足さない。足すのは Windows の起動の最初の `SetDllDirectoryW` 1 回と、ダイアログの予備の経路に入ったときにシステムのフォルダを読む 1 回だけ（PEB から読むので、OS を呼ばない）。
- MCP の応答の JSON の形は変えない（`contracts/messages.md` の 3）。

**Scale/Scope**: 変えるファイルは、`src/export/ffmpeg_locator.zig`、`src/export_config/export_config.zig`、`src/media/ffmpeg_job.zig`、`src/media/frame_sink.zig`、`src/mcp/tool_options.zig`、`src/mcp/server.zig`、`src/cli/commands.zig`、`src/studio/studio_host.zig`（書き出しの部分）、`src/ui/ui_state.zig`・`src/ui/studio_overlay.zig`（確かめの画面の「探した場所」の行）、`src/platform/dialog.zig`、`src/platform/root.zig`、`src/root.zig`、`src/main.zig`。新しいファイルは `src/platform/dll_search.zig` の 1 つ。文書は `specs/current/spec.md`・`README.md`・`specs/backlog.md`。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。新しく呼ぶ OS の関数は kernel32 の `SetDllDirectoryW` だけで、今の `LoadLibraryA` と同じく `extern` で宣言する。
- II（明示的なメモリ制御）: 適合。PowerShell のパスは今の `buildArgv` の arena に作る。`Resolved` の並びは今と同じく呼び出し元の arena に作る。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 読み込みと再生の状態の移り変わりは変わらないので、新しいモデルは作らない。今の 8 つが今のまま通ることを確かめる。
  - ファジング: 新しい解析の処理は無い。
  - Vulkan: shader と描画は変えない。ローダーを読む前に DLL を探す順を変えるだけ。
- IV（0.2 秒の起動・CLI ファースト）: 適合。CLI のサブコマンドとフラグは変えない。失敗の文の `tried ffmpeg` の行だけが、Windows で PATH に無いときに変わる（spec の Assumptions に書いた、main から変わる出力）。
- V（Spec Kit のループ）: 適合。spec（Fable の見直しと利用者の答えを Clarifications に記録）→ plan（この文書）→ tasks → 実装の順。
- VI（3 OS・OS 依存は薄い層に）: 適合。
  - DLL を探す順の設定は `src/platform/dll_search.zig` に置き、Windows のほかでは何もしない関数にする。
  - PowerShell の場所は `src/platform/dialog.zig` の Windows の部分で取る。
  - 候補の作り方と起動の手前の確かめは、`windows` を引数にして OS に依存しない形で試す。
  - 5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-19）**: `research.md`・`data-model.md`・`contracts/messages.md`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

## Project Structure

### Documentation (this feature)

```text
specs/021-windows-cwd-lookup/
├── spec.md
├── plan.md              # この文書
├── research.md          # Phase 0
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/
│   └── messages.md      # Phase 1（失敗の文・ダイアログ・DLL）
├── checklists/
│   └── requirements.md
└── tasks.md             # /speckit-tasks で作る
```

### Source Code (repository root)

```text
src/
├── main.zig                         # 起動の最初に dll_search.excludeWorkingDirectory()
├── root.zig                         # platform_dll_search を公開
├── platform/
│   ├── dll_search.zig               # 新規: SetDllDirectoryW("")（Windows のみ）
│   ├── root.zig                     # dll_search を公開
│   └── dialog.zig                   # PowerShell をシステムのフォルダから起動
├── export/ffmpeg_locator.zig        # Resolved（candidates・path_missing）、Windows の PATH の扱い
├── export_config/export_config.zig  # 候補 0 件を許す、ffmpeg_path_missing
├── media/
│   ├── ffmpeg_job.zig               # chooseFfmpeg に windows、起動の手前の確かめ
│   └── frame_sink.zig               # chooseFfmpeg の呼び出し
├── mcp/
│   ├── tool_options.zig             # writeTriedFfmpeg に PATH の注記と none
│   └── server.zig                   # ffmpeg_path_missing を持ち回る
├── cli/commands.zig                 # resolveFfmpegCandidates の返り値、失敗の文
├── studio/studio_host.zig           # GUI の確かめの画面に path_missing を渡す
└── ui/
    ├── ui_state.zig                 # FallbackPrompt.path_missing
    └── studio_overlay.zig           # 「探した場所: PATH（ffmpeg.exe は見つかりませんでした）」の行
```

**Structure Decision**: 今の構成のまま。OS に依存する処理は `src/platform/` に置く（憲章 VI）。試験は、今と同じく各ファイルの末尾の `test` に足す。

## Complexity Tracking

違反は無いので空。
