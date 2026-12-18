# Implementation Plan: 不具合の直しと、フォルダの再読み込み（`012-bugfix-and-reload`）

**Branch**: `012-bugfix-and-reload`（ブランチは作らず master で進める） | **Date**: 2026-12-17 | **Spec**: `specs/012-bugfix-and-reload/spec.md`

**Input**: `specs/012-bugfix-and-reload/spec.md`。調べたことと決めた理由は `research.md`、型と状態は `data-model.md`、決まりは `contracts/`、確かめ方は `quickstart.md`。

**Baseline**: 2026-12-17 の作業ツリー（011 の実装と、リファクタ（REFACTOR.md の手順 1〜5、R1〜R5）が乗ったもの）。行番号はこの作業ツリーのもの。試験は 702 件（`zig build test` の `702/702 tests passed`）。

## Summary

利用者が 2026-12-17 に報告した 4 つの不具合を直し、フォルダで開いたデータを手で読み直す［再読み込み］（F5）を足す。リファクタで見つけたバグ候補 F-001〜F-003 も片付ける。

- **ffmpeg が無いとき**: GUI は、描画を始める前に ffmpeg とエンコーダを確かめ、無ければ書き出しの画面の中で尋ねる。途中で失敗したときも尋ねる。CLI・MCP は、既定で失敗にし、指定（`--ffmpeg-fallback png-seq`・`ffmpeg_fallback: "png_sequence"`）があるときだけ連番PNG にする。書き出しの部品（`video_exporter`）の既定（`.png_sequence`）は変えず、3 つの入口が値を決めて渡す（`research.md` 1 節）。
- **フォルダの画面**: Windows のフォルダの選択を、`SHBrowseForFolderW` から `IFileOpenDialog`（`FOS_PICKFOLDERS`）に変える。出せないときは今の順に下がる（`research.md` 2 節）。
- **比較サマリ**: 呼び名を「比較サマリ」にそろえる。カードの行・見出し、ペインの名前の札に当たり判定を足す。
- **識別色**: スカラーのときは見本を薄くし、選択の枠を付けない。左パネルの行に識別色の丸を足す。
- **F-001〜F-003**: CLI の `--preset fit` を、向きを変えずに収める意味にする。F-002・F-003 は doc コメントだけを直す。
- **再読み込み**: フォルダで開いたレイヤーの一覧を作り直し、層の設定を保ったまま中身（`DatasetSequence`）だけを差し替える。今の世代番号（`epoch`）を進めて、古い読み込みの結果を捨てる（`research.md` 3 節）。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig の標準ライブラリ。新しい外部の依存は足さない。Windows の `IFileOpenDialog` は、今の `dialog.zig` と同じく、実行時に読み込む `ole32.dll`・`shell32.dll` の関数と、Zig で書く COM の関数表（vtable）の宣言で呼ぶ。

**Storage**: N/A（比較サマリの折りたたみは、起動の間だけメモリに持つ）

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、`quint`（新しい `reload.qnt` と、今の 6 つのモデル）、5 つのクロスビルド（Windows・macOS は実機を使えないので、クロスビルドと OS に依存しない部分の試験まで）。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: 新しい目標は無い。ffmpeg の事前の確かめは、書き出しを押したときに 1 回だけ、候補の数（多くて 4）だけ `ffmpeg -encoders` を動かす（今も書き出しの中で同じ数を動かしている）。再読み込みは押したときだけ、フォルダの名前の一覧を読む。

**Constraints**:

- shader と SPIR-V は変えない。
- 書き出しの画素は変えない。例外は、比較サマリのカードの見出しの文字（名前をそろえるため。今も「比較サマリ（…）」なので、文字は変わらない見込み。`research.md` 4 節）と、CLI の `--preset fit`（`research.md` 5 節）。
- CLI・MCP の振る舞いが変わるのは、spec の FR-005〜FR-005c（ffmpeg が無いとき）と FR-016（`--preset fit`）だけ。
- 起動の時間（憲章 IV の 0.2 秒）に効く処理は足さない。

**Scale/Scope**: `src/` の変わるファイル 17（下の Project Structure。doc コメントだけの `playback_controller.zig` を含む）、新しいファイル 1（`src/mesh/reload.zig`）。変わる試験は、既定が「失敗」になる CLI・MCP の試験 4 件（`research.md` 1.4 節）。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。`IFileOpenDialog` は `@cImport` を使わず、関数表を Zig の `extern struct` で宣言して呼ぶ（今の `BROWSEINFOW` などと同じ形）。
- II（明示的なメモリ制御）: 適合。再読み込みの一覧の作り直しは、今の `openDirectory` を呼び直すだけで、新しい確保の形を足さない。古い `DatasetSequence` は、差し替えた後に `deinit` する。COM の文字列は `CoTaskMemFree` で返す。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 新しいモデル `reload.qnt` を作る（下の「Quint のモデルの要否」）。今の 6 つのモデルは書き換えず、今のまま通ることを確かめる。
  - ファジング: 壊れた入力を読むパーサ・解凍器は足さない・変えない。CLI の新しい指定 `--ffmpeg-fallback` は、値の表の試験で確かめる（正しい値 2 つ、大文字、空、知らない値）。
  - Vulkan: shader は変えない。比較サマリを折りたたんだ画面、識別色の丸を足した左パネルを、`validation_errors: 0` の試験に入れる。
- IV（0.2 秒の起動・CLI ファースト）: 適合。起動の処理には何も足さない。新しい指定は CLI・MCP にも足し、GUI だけの機能にしない（再読み込みは、CLI が 1 回で終わるため GUI だけ。spec の Assumptions）。
- V（Spec Kit のループ）: 適合。spec → 利用者の答え（Q1: B、Q2: B）→ plan（この文書）→ tasks → 実装の順で進める。
- VI（3 OS・OS 依存は薄い層に）: 適合。`IFileOpenDialog` は `src/platform/dialog.zig` の Windows の部分の中だけ。ほかの層は今の `dialog.Request`・`Result` のままで、OS の違いを見ない。5 つのクロスビルドを完了のゲートにする。Windows の実機での確認は「未確認（実機が無い）」と記録する。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-17）**: `research.md`・`data-model.md`・`contracts/`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

### Quint のモデルの要否

新しいモデル `specs/012-bugfix-and-reload/reload.qnt` を作る。理由は次のとおり。

- 憲章 III は、非同期の読み込みとユーザーの操作が重なるときの同期を、モデルで確かめると決めている。再読み込みは、読み込みのスレッドが使っている層の中身（`DatasetSequence`）を差し替える、初めての操作になる。
- 今のモデルは、層を足すこと（005 の `layer_sync.qnt` の `addSecondLayer`）までで、同じ層の中身を差し替える場合を扱っていない。キャッシュ（`LayerStepCache.cached_step`・`WorkerGpuKey.local_step`）は、ステップの番号だけで当たりを決めるので、差し替えると、同じ番号の別のファイルを当たりと見る恐れがある（`research.md` 3.2 節）。
- 005 の `layer_sync.qnt` は書き換えない（経緯として残す）。

モデルの範囲:

- 状態: 層の一覧の世代（`list_gen`）、層の今の一覧（ファイル名の並び）、読み込みのスレッドの要求（`req_epoch`・番号・その時の `list_gen`）、キャッシュ（番号・`list_gen`）、確定した結果（番号・`list_gen`）、表示しているファイル名、`epoch`。
- 遷移: ステップを選ぶ、スレッドが読む、スレッドが確定する、UI が結果を受け取る、再読み込み（ファイルを足す・消す・中身を変える）、書き出しの間（再読み込みが入らない）。
- 不変条件:
  - 受け取った結果は、今の一覧の世代のものだけ（古い世代の結果は、表示に入らない）。
  - キャッシュが当たりになるのは、同じ世代の同じ番号だけ。
  - 再読み込みの後、表示しているファイル名は、消えていなければ前と同じ。消えていれば、前に残っているファイル（無ければ最初）。
  - 全体のステップは、どの時点でも `0..総数-1` の中（005 の `globalStepBoundsInv` と同じ形）。
- 到達の確認（witness）: 読み込みの途中で再読み込みして、古い結果が捨てられる道。表示していたファイルが消えて、前のファイルに移る道。
- 実装と照らす試験（`data-model.md` 4 節の表の全行）を `reload.zig` と `studio_host.zig` の試験に置く。

書き出しの画面に足す確かめの段階（`confirm_fallback`）は、UI のスレッドだけで変わる状態なので、新しいモデルは作らない。011 の `ui_shell.qnt` の不変条件（モーダルの間は一時的な物が無い、Esc は 1 層だけ閉じる）に、同じ形で当てはまることを表の試験で確かめる（`data-model.md` 1.3 節）。

## Project Structure

### Documentation (this feature)

```text
specs/012-bugfix-and-reload/
├── spec.md
├── plan.md                  # この文書
├── research.md              # Phase 0: 調べたこと、決めた理由
├── data-model.md            # Phase 1: 型と状態
├── quickstart.md            # Phase 1: 確かめ方
├── contracts/
│   ├── cli-and-mcp.md       # --ffmpeg-fallback、ffmpeg_fallback、--preset fit、エラーの文
│   └── gui-behavior.md      # 確かめの画面、フォルダの画面、比較サマリ、識別色、再読み込みの文と動き
├── reload.qnt               # 実装の最初（W0）で作って検証する
├── checklists/
│   └── requirements.md
└── tasks.md                 # speckit-tasks が作る（この plan では作らない）
```

### Source Code (repository root)

```text
src/
├── media/
│   └── video_exporter.zig   # 変更なしの見込み（既定 .png_sequence は残す）。必要なら事前の確かめを公開するだけ
├── media/ffmpeg_job.zig     # 変更: 事前の確かめに使う関数を公開する（chooseFfmpeg を包む）
├── media/frame_sink.zig     # 変更: ffmpeg の起動に create_no_window（Windows でコマンドプロンプトを出さない。FR-027）
├── export_config/
│   └── export_config.zig    # 変更: FfmpegFallback の文字列の読み取り（CLI・MCP 共通）
├── studio/
│   └── studio_host.zig      # 変更: 書き出しの前の確かめ、確かめの答えの処理、再読み込みの命令、比較サマリ・名前の札の操作
├── ui/
│   ├── ui_state.zig         # 変更: ExportModalPhase に confirm_fallback、UiAction の 2 つ、確かめの文
│   ├── studio_overlay.zig   # 変更: 確かめの画面、比較サマリの行・見出し・折りたたみ、名前の札の当たり判定、識別色の丸と薄い見本、呼び名
│   ├── overlay_layout.zig   # 変更: WidgetKind の追加、比較サマリの行の矩形
│   ├── help_texts.zig       # 変更: 「比較表」→「比較サマリ」
│   └── menu_model.zig       # 変更: 命令 reload、F5、ファイルメニューの項目
├── mesh/
│   ├── reload.zig           # 新規: 再読み込みの純粋な決まり（ファイル名で今のステップを探す、消えた数）
│   ├── layer_manager.zig    # 変更: 層の中身だけを差し替える replaceSeq
│   └── dataset_sequence.zig # 変更: フォルダで開いたことを覚える（opened_from_directory）
├── platform/
│   └── dialog.zig           # 変更: Windows の choose_folder を IFileOpenDialog に、今のものは切り替え先へ
├── cli/
│   ├── commands.zig         # 変更: --ffmpeg-fallback、失敗の文、--preset fit の処理
│   └── flags.zig            # 変更: parsePreset（fit を別の値に）、使い方の文、activeLayerRow は対象外
├── mcp/
│   ├── server.zig           # 変更: ffmpeg_fallback の入力、エラーの文、tools/list のスキーマ
│   └── tool_options.zig     # 変更: parseExportMediaOptions に ffmpeg_fallback
└── render/
    └── camera.zig           # 変更: CameraPreset に fit を足す（向きを変えずに収める）

README.md                    # ffmpeg が無いときの説明（spec の差分）
specs/current/spec.md        # 012 の差分の反映（実装の後）
```

F-002・F-003 の doc コメントは、`src/ui/ui_state.zig`（`activeLayerRow`）、`src/mesh/playback_controller.zig`（`SliceConfig.eql`）、`src/mesh/layer_manager.zig`（`LayerStepCache.clear`・`effectiveLayerScalarRange`）、`src/export_config/export_config.zig`（`defaultCodecFor`）の 5 か所。

**Structure Decision**: 今の 1 つのプロジェクトの構成のまま進める。再読み込みの決まり（ファイル名で探す、消えた数、前のファイルを選ぶ）は、`studio_host.zig` に積まず、純粋な小さなファイル `src/mesh/reload.zig` に分けて試験を置く。

## Design

### 1. ffmpeg が無いときの確かめ（US1、FR-001〜FR-005c）

- 書き出しの部品の既定（`ExportConfig.ffmpeg_fallback = .png_sequence`、`export_config.zig:303`）は変えない。GUI・CLI・MCP の 3 つの入口が値を決めて渡す。部品の試験（`video_exporter.zig` の 79 件）を変えずに済む（`research.md` 1.1 節）。
- GUI:
  1. ［書き出し］を押した（`.export_media`、`studio_host.zig:1960`）とき、形式が動画なら、`beginExportProgress` の前に、事前の確かめ（`ffmpeg_job` の新しい関数。中身は `chooseFfmpeg`）を、書き出しと同じ候補（`StudioOptions.ffmpeg_candidates`）とコーデックで呼ぶ。
  2. 使えれば、今と同じく書き出す。渡す値は `.fail`（確かめた後に ffmpeg が消えた、などの珍しい場合も、黙って切り替えない）。
  3. 使えなければ、`confirm_fallback` の段階へ移り、要求（`ExportRequest`）を `host.pending_fallback` に控える。
  4. ［連番PNG で書き出す］: 控えた要求の形式を `png_sequence` に変えて、今の書き出しの流れ（`beginExportProgress` → `pending_export`）に入れる。名前は `<名前>_frames`（今の切り替えと同じ）。
  5. ［やめる］・Esc: `configuring` に戻る。設定は、今の書き出しの画面の状態をそのまま残す。
  6. 書き出しの途中で `FfmpegFailed` が返ったら（書きかけは部品が消している、`video_exporter.zig:302-303`）、`failed` でなく `confirm_fallback`（理由 `ffmpeg_failed`）へ移る。答えは 4・5 と同じ。
- CLI・MCP: 指定が無ければ `.fail`、指定があれば `.png_sequence` を渡す。`FfmpegNotFound`・`FfmpegEncoderUnavailable`・`FfmpegFailed` を、`contracts/cli-and-mcp.md` の文に直して返す。
- 文と画面の形は `contracts/gui-behavior.md` 1 節。

### 2. フォルダの画面（US2、FR-006〜FR-008）

- `dialog.zig` の Windows の `chooseFolder` を、次の順にする: `IFileOpenDialog`（`FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST`）→ 今の `SHBrowseForFolderW` → PowerShell → アプリ内ピッカー。前の 2 つは同じ関数の中で、`CoCreateInstance` が失敗したら次へ下がる。
- 最初に見せるフォルダ: `SHCreateItemFromParsingName` で `req.start_dir` を `IShellItem` にして `SetFolder` に渡す。作れなければ渡さない（画面は出す）。
- 結果: `GetResult` → `IShellItem.GetDisplayName(SIGDN_FILESYSPATH)` → `CoTaskMemFree`。キャンセルは `HRESULT_FROM_WIN32(ERROR_CANCELLED)`（`0x800704C7`）で `.cancelled`。
- COM の初期化は今の `comInit`（STA）を使う。関数表の並びと GUID は `research.md` 2 節。並びの誤りは実機でしか分からないので、関数表の大きさ（項目の数）を試験で固定し、Windows の実機の確認を「未確認（実機が無い）」と記録する。

### 3. 比較サマリ（US3、FR-009〜FR-013）

- 呼び名: 左パネルのボタン・ヘルプの見出しと説明・ショートカットの一覧の文を「比較サマリ」に変える（`research.md` 4 節の 7 か所）。カードの見出しは今のまま（もう「比較サマリ（…）」）。
- 当たり判定（`studio_overlay.zig:2294` の `.card` の前に足す）:
  - 見出し（カードの上の 28px）: 新しい `WidgetKind.compare_hud_header` → 新しい `UiAction.toggle_compare_hud_collapsed`。overlay の中で `compare_hud_collapsed` を反転する（host は描き直すだけ）。
  - 行: 新しい `WidgetKind.compare_hud_row`（行の番号）→ 今の `.layer_set_active = id`（`:2812-2814` と同じ action）。行の矩形は、今の描画（`:6528-6529`）の式を `overlay_layout.zig` の関数に移して、描画と当たり判定の両方で使う。
  - ペインの名前の札: `paneLabelRects`（`:6401`）を当たり判定でも呼び、新しい `WidgetKind.pane_label` → `.layer_set_active`。
- 折りたたんだカード: 高さを見出しだけ（28px）にし、見出しの右に開閉の三角（011 で足したアイコン）を描く。状態は `StudioOverlay.compare_hud_collapsed`（overlay の中。CLI・MCP・書き出しの画像には持ち込まない。書き出しの HUD は今のまま開いた形）。

### 4. 識別色（US4、FR-014・FR-015）

- 見本（`studio_overlay.zig:4054-4063`）: `lv.color_mode == .scalar_colormap` のとき、色を透明度 0.35 で描き、選択の枠を描かない。当たり判定は今のまま（押すと単色になる）。
- 左パネルの行（`:4021-4041`）: 目のアイコンと名前の間に、直径 8px の識別色の丸を描く。`layerNameRect`（`:5161`）の x を 14px 右へずらす。行の当たり判定は今のまま。

### 5. F-001〜F-003（FR-016〜FR-018）

- `--preset fit`: `CameraPreset` に `fit` を足す（`camera.zig:7`）。`applyPreset(.fit)` は向きを変えない。書き出しでは、向き（`--yaw`・`--pitch`、無ければ既定の 0.65・0.45 ラジアン）を入れてから、`fitBoundsKeepOrientationAspect`（`camera.zig:151`）で収める。GUI の［全体表示］と MCP の `fit` が使う関数と同じ（`research.md` 5 節）。ヘルプの `--preset` に `fit` を足す。
- F-002・F-003: doc コメントだけ（上の Project Structure の 5 か所）。動きと試験は変えない。

### 6. 再読み込み（US5、FR-019〜FR-026）

- 命令: `menu_model.zig` の `Command.reload`、F5、「ファイル」メニューの「再読み込み」（「フォルダを開く…」の下）。ショートカットの一覧にも載せる。
- フォルダで開いたことの記録: `DatasetSequence` に `opened_from_directory`（bool）を足し、`openDirectory` で `true` にする（今の型 `SourceKind` と CLI・MCP の出力 `source_kind` に名前がぶつかるため、enum を足す案から変えた。`data-model.md` 4.1 節）。`.kind = .file_list` は変えない（`research.md` 3.1 節）。
- 手順（UI のスレッド、`handleStudioUiAction` の `.command` の分岐）:
  1. 書き出しの画面が `exporting_progress`・`confirm_fallback` なら何もしない（FR-025。今も書き出しの間は入力を捨てるので、念のため）。
  2. 鍵を取って、対象の層（`opened_from_directory == true`）の `source_path` と、今表示しているファイル名（`entries[local_step].label`）と、時間軸の名前（層 0 だけ）を控える。鍵を離す。
  3. 鍵の外で、対象の層ごとに `DatasetSequence.open(source_path)` を呼ぶ（今の決まり: open は鍵の外、`studio_host.zig:288-290`）。失敗した層は、前の一覧のまま残し、トーストの理由に数える（FR-023）。
  4. 鍵を取って、成功した層ごとに `LayerManager.replaceSeq(index, new_seq)` を呼ぶ。中身だけを差し替え、設定（配色・識別色・不透明度・ずらし・表現・表示・名前）を残す。`step_cache.clear`、`uploaded_step` と `gpu_keys[id]` を消す。スカラーの番号が新しい中身で範囲の外になったら 0 にする。
  5. `reload.zig` の関数で、控えたファイル名から新しい番号を求め（消えていれば前の残っているファイル）、全体のステップを決める。
  6. `resetDatasetShape` で総数と `epoch` を進め、未受け取りの結果を捨てる。層 0 を差し替えたら、`scan_requested` を立てて時間の候補を探し直し、控えた名前で時間軸を選び直す（今の `pending_time_var` と同じ流れ、`studio_host.zig:7196-7213`）。再生中だったら `setPlaying(true)` で続ける。
  7. 鍵を離して、ワーカーを起こす（`userUpdateViewportParams`）。トーストを出す（`contracts/gui-behavior.md` 5 節）。
- 同じ名前のファイルの中身が変わった場合（FR-026）: 4 でキャッシュを消すので、同じ番号でも読み直される。
- `undo_stash` に控えた（消した直後の）層は対象にしない。

## Complexity Tracking

（違反が無いので空）

## 作業の順序（tasks の目安）

tasks.md（2026-12-17）で、利用者が最初に挙げた不具合（ffmpeg）を MVP として先にする順に決めた。

1. W0: `reload.qnt` を作って検証する。書き換える試験（既定が「失敗」に変わる CLI・MCP の試験と、「比較表」の文字の試験）を数えて、tasks に書く。
2. 基礎（文字列の読み取り、事前の確かめの関数、`opened_from_directory`、UI の型の宣言）。
3. ffmpeg の確かめ（部品の関数 → CLI・MCP → GUI の段階）。
4. フォルダの画面（Windows。クロスビルドで確かめる）。
5. 比較サマリ・識別色（UI の中だけ）。
6. 再読み込み（`reload.zig` → `layer_manager` → `studio_host`）。
7. F-001〜F-003（小さく、ほかと関係が無い。5・6 と並べてよい）。
8. README と現行仕様（`specs/current/spec.md`）への反映、5 つのクロスビルド、試験の全数。

## 012 と関係の無い、見つけたこと

- UI のスレッドが、鍵（`loader.mutex`）を取らずに `loader.layers` を書き換えている所がある（`studio_host.zig:7245` の `setGlobalStep` など。ほかに `:7105-7138`・`:1912-1925`）。読み込みのスレッドは鍵を取って同じ層を読むので、競合の恐れがある。012 より前からの作り。012 では直さず、`research.md` 6 節と `.refactor/findings.md` に F-004 として記録した。利用者の判断（2026-12-17）で、後の feature で扱う。
