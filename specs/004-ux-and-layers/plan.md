# Implementation Plan: P3 Pro Desktop Studio UX, Native Explorer & Archive Workflow, Crisp HiDPI Typography, Export Feedback & Multi-Layer Synchronized Overlay (`004-ux-and-layers`)

**Branch**: `004-ux-and-layers` | **Date**: 2026-12-11 | **Spec**: [spec.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/spec.md)

**Input**: Feature specification from [specs/004-ux-and-layers/spec.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/spec.md)

## Summary

`003-cross-platform`（コミット `003f51a`）の単一バイナリ基盤（Zig `0.17.1` + Vulkan `1.4` + `Gen Interface JP` 同梱）に対し、Windows 実機評価で合意した **全11項目** を手戻りのない **依存関係順の6フェーズ** で統合設計する：

1. **Phase 1 — データ入力基盤（アーカイブ＆連番読込）**: 純粋Zig（`std.compress.flate` `.gzip` + POSIX ustar/PAX/GNU LongLink）による `.tar` / `.tar.gz` / `.tgz` / 単一 `.gz` インメモリ直接展開（一時ファイルゼロ）と、複数連番ファイルを自然順ソートで束ねる `DatasetSequence.openPaths` およびフォルダ一括読込。
2. **Phase 2 — 起動体験・高精細 HiDPI 文字・脱「AI っぽい UI」刷新**: 引数なし（`p3.exe` ダブルクリック）直接 GUI 起動＆ファイル/フォルダ/複数連番 D&D 起動、Win32 Per-Monitor DPI Awareness V2 ＋ `@round` 整数ピクセルスナップ ＋ `ui.frag` ガンマ補正による文字滲み根絶、および青みスレート＋蛍光シアン＋ピル乱用を廃した無彩色チャコール階層・`4/6/8px` 角丸・機能グループ区切りツールバーへのプロ仕様 UI 刷新。
3. **Phase 3 — ファイル選択・タイムライン操作 UI**: コンソールちらつきゼロの Win32 ネイティブ Explorer ダイアログ（`comdlg32.dll` `GetOpenFileNameW` 複数選択 ＋ `shell32.dll` `SHBrowseForFolderW`）、フォールバック用アプリ内ピッカー全面刷新（**更新日時・新しい順デフォルト** ⇔ 名前順切替、Windows `\`・ドライブルート対応 `navigateUp`、スクロールバー、拡張子バッジ、検索・パス入力）、および YouTube 風の上向きワンクリック FPS ポップアップ（`5 / 15 / 24 / 30 / 60 / 120 fps`）。
4. **Phase 4 — 書き出し機能・ベクター SVG 陰影・進行/完了モーダル**: 周囲 UI 要素（カラーバー／方位ギズモ／情報・時刻）の個別 ON/OFF（`ExportHudOptions`）、ベクター SVG `<polygon>` への面法線環境光＋両面拡散光ライティングと HUD 連動、および1フレーム事前描画保証付きの **「書き出し中...」** → フルパス明示 **「書き出し完了」** モーダルダイアログ。
5. **Phase 5 — お絵かきソフト風マルチレイヤー重ね合わせ＆同期再生**: `VkContext` のメッシュバッファを `GpuMeshSlot` 配列へ一般化し、複数 VTK / アーカイブ / 連番フォルダを独立レイヤー（表示 ON/OFF 目アイコン・個別表現モード・個別スカラー変数・削除）として共通カメラ・共通深度バッファ・共通タイムライン（`min(global_step, stepCount_i - 1)`）上で同時描画・同時再生・同時書き出しする `LayerManager` と「レイヤー」パネル。
6. **Phase 6 — Spec-Kit 全検証ゲート＆Windows 実機バイナリ生成**: `glslangValidator` + `spirv-val`、`quint` 形式検証、`zig build test`（`validation_errors: 0`）、5,000回以上の `std.testing.fuzz`（新規 `tar_source` / `gzip` 含む）、3 OS / 5 ターゲットクロスビルド、および `ReleaseFast` `p3.exe` 生成。

## Technical Context

**Language/Version**: Zig `0.17.1`（外部 C/C++ ライブラリ FFI ゼロ、`@cImport` 不使用、OS 境界のみ `src/platform/` 内の明示的 `extern "system"` ABI 宣言＋`std.DynLib`）

**Primary Dependencies**: Vulkan `1.4`（ランタイム動的ロード）、GLSL 450（`glslangValidator -V` + `spirv-val` 検証済み SPIR-V `shaders/spv/*.spv` 同梱）、同梱 `Gen Interface JP` (SIL OFL 1.1)、Zig 標準ライブラリ `std.compress.flate`（Gzip/Deflate）

**Storage**: ローカルファイルシステム（読み取り専用 `src/platform/mmap.zig` + `ArenaAllocator` / 上限ガード付きインメモリ解凍、一時ファイル生成ゼロ）

**Testing**:
- `quint run` (1,000 samples) & `quint verify` (Apalache 10 steps) on [layer_sync.qnt](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/layer_sync.qnt)（検証通過済み: `[ok] No violation found`）
- `zig build test --summary all`（全単体テスト + 合成GUIイベント→ピクセル差分統合テスト + マルチレイヤー合成＆SVG陰影＆HUD個別出力検証）
- `zig build test -Doptimize=ReleaseSafe --fuzz=5K`（`tar_source` / `gzip` デコーダ追加、既存 VTK/XML/PVD/CSV/ZIP/TTF/MCP 全ファザー継続）
- `spirv-val` + `VK_LAYER_KHRONOS_validation` (`validation_errors: 0`)
- 5ターゲットクロスビルド（`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos`）
- オフスクリーン UI スクリーンショット PNG 視覚検査（プロ仕様ニュートラルチャコール UI・鮮明文字・レイヤーパネル・FPSポップアップ・刷新ピッカー・書き出し完了モーダル）

**Target Platform**: Windows (`x86_64` ネイティブ HiDPI & Explorer 連携)、Linux (`x86_64`, `aarch64` / WSLg 含む)、macOS (`aarch64`, `x86_64` via MoltenVK)

**Project Type**: Cross-Platform Desktop 3D Scientific Visualization Studio + High-Speed CLI + Built-in MCP Server (Single Self-Contained Binary `p3` / `p3.exe`)

**Performance Goals**: CLI コールドスタート `< 0.2s`、GUI 操作（ソート切替・FPSポップアップ・モーダル開閉・レイヤー表示切替）`1 frame` 即応、静止レイヤー再アップロードゼロでの 60〜120fps マルチレイヤー再生

**Constraints**: C/C++ サードパーティ FFI ゼロ、`VK_LAYER_KHRONOS_validation` エラー `0` 件、Windows ネイティブダイアログ呼び出し時の黒いコンソールちらつきゼロ、クロスビルド阻害ハードコードゼロ

## Constitution Check

*GATE: Passed before Phase 0 research and re-verified after Phase 1 design & Quint symbolic verification.*

| Principle | Gate Verification | Status |
|-----------|-------------------|--------|
| **I. 単一言語＋GPU構成による FFI 境界ゼロ設計（Zig + Vulkan）** | `.tar` / `.tar.gz` / `.tgz` / `.gz` 展開、Win32 DPI/Explorer 動的ロード、SVG 面法線シェーディング、マルチレイヤー Vulkan 描画のすべてを純粋 Zig + Vulkan 1.4 で完結し、`@cImport` や外部 C ライブラリ追加はゼロ。 | PASS |
| **II. 明示的メモリ制御と SoA データ指向設計** | 各レイヤーのメッシュは既存の連続 SoA (`xs`, `ys`, `zs`, `scalars`, `normals`) と `GpuMeshSlot` をそのまま保持し、TAR/Gzip 展開も明示的バイト上限ガード付きスライス管理で一時ファイルと暗黙アロケーションを排除。 | PASS |
| **III. 形式検証・ファジング・Vulkan 検証ゲート** | マルチレイヤー異種ステップ同期・ポップアップ/モーダル排他・書き出し前1フレーム進捗フラッシュをモデル化した [layer_sync.qnt](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/layer_sync.qnt) が `quint run` および Apalache `quint verify` を `No violation found` で通過済み。新規 `tar_source` に 5,000回以上の `std.testing.fuzz`、`ui.frag.spv` に `spirv-val`、マルチレイヤー描画に `validation_errors: 0` を課す。 | PASS |
| **IV. 0.2秒起動・CLI ファースト** | 引数なし起動のみ GUI へ直行し、全 CLI サブコマンド（`inspect`, `slice`, `convert`, `view`, `export`, `mcp`）の `< 0.2s` 高速起動を維持したまま `.tar.gz`・`--layer`・`--no-colorbar/--no-gizmo/--no-info` を CLI & MCP 双方へ公開。 | PASS |
| **V. Spec Kit 自律実装ループ** | `spec.md` → `layer_sync.qnt` 形式検証 → `research.md` / `data-model.md` / `contracts/` / `plan.md` → `tasks.md` → 実装 → 検証ゲートの順序を厳守。 | PASS |
| **VI. クロスプラットフォーム第一級サポート（Windows / macOS / Linux）** | Win32 HiDPI (`user32.dll`)・Explorer ダイアログ (`comdlg32.dll` / `shell32.dll` / `ole32.dll`)・マルチファイル `WM_DROPFILES` をすべて `src/platform/` 内に隔離し、5ターゲットクロスビルド通過を完了ゲートに設定。 | PASS |

## Project Structure

### Documentation (this feature)

```text
specs/004-ux-and-layers/
├── spec.md                      # 全11項目統合 機能仕様書（US1〜US5, FR-001〜FR-012, SC-001〜SC-005）
├── checklists/
│   └── requirements.md          # 全11項目トレーサビリティ＆品質チェックリスト
├── layer_sync.qnt               # マルチレイヤー同期・ポップアップ排他・進捗フラッシュ保証 Quint 形式仕様（検証通過済み）
├── plan.md                      # 本実装計画書（6フェーズ構成＋Zig 0.17.1 自己完結ガイド＋既存不変条件）
├── research.md                  # Phase 0 技術設計判断（TAR/GZ・HiDPI・脱AI UI・Win32 Explorer・SVG陰影・マルチレイヤー）
├── data-model.md                # Phase 1 エンティティ・トークン・マルチレイヤー GPU スロット定義
├── quickstart.md                # Phase 1 ビルド・アーカイブ・マルチレイヤー・個別HUD書き出し検証手順
├── contracts/
│   └── cli-and-mcp.md           # Phase 1 CLI 拡張（引数なし起動 / --layer / 個別HUD）& MCP 11ツール契約
└── tasks.md                     # Step 3 で作成する依存関係順タスク分解チェックリスト
```

### Source Code Touchpoints (repository root)

```text
shaders/
├── ui.frag                      # 更新: UI_MODE_GLYPH カバレッジコントラスト/ガンマ補正 (pow(a, 0.72))
└── spv/
    └── ui.frag.spv              # 再生成: glslangValidator -V + spirv-val 検証済みバイナリ（クロスビルド組込用）

src/
├── root.zig                     # 更新: tar_source / layer_manager 等の新規単体・ファズ・GUI統合テスト登録
├── io/
│   └── tar_source.zig           # 新規: Pure-Zig .tar / .tar.gz / .tgz / .gz インメモリ展開器 (+ 5K fuzz)
├── data/
│   └── dataset_sequence.zig     # 拡張: tar_archive / 単一 .gz 対応、openPaths（複数連番自然順結合）追加
├── platform/
│   ├── paths.zig                # 拡張: 対応データセット/アーカイブ拡張子判定ヘルパ共通化 (.tar/.tar.gz/.tgz/.gz)
│   ├── window.zig               # 拡張: Win32 Per-Monitor DPI V2 設定 + DPI初期サイズ、WM_DROPFILES / Xdnd 複数ファイル一括ドロップ
│   └── dialog.zig               # 拡張: Win32 comdlg32 GetOpenFileNameW (複数選択) + shell32 SHBrowseForFolderW 動的ロード
├── ui/
│   ├── design_tokens.zig        # 刷新: 無彩色チャコール階層、スタジオブルーアクセント、4/6/8px 角丸、控えめシャドウ
│   ├── vector_icons.zig         # 拡張: レイヤーアイコン、目（表示/非表示）アイコン、ソート方向アイコン追加
│   └── studio_overlay.zig       # 拡張: @round 文字スナップ、4グループ区切りツールバー、刷新ピッカー（更新日時順既定/Windows navigateUp/スクロールバー/検索）、YouTube風FPSポップアップ、個別HUDトグル、書き出し中/完了モーダル、レイヤーパネル
├── render/
│   └── vk_context.zig           # 拡張: GpuMeshSlot 配列化（マルチレイヤー同時描画）、LayerManager 同期再生、dialog.show 接続、1フレーム進捗フラッシュ書き出しフロー
├── export/
│   ├── svg_writer.zig           # 拡張: ExportHudOptions（カラーバー / 情報・時刻 個別制御）対応
│   └── video_exporter.zig       # 拡張: ExportHudOptions 対応、buildSvgPrimitivesAlloc 面法線ライティング陰影、マルチレイヤーオフスクリーン/ベクター合成書き出し
├── cli/
│   └── commands.zig             # 拡張: 引数0個直接GUI起動、パス直接渡し連番/フォルダ起動、--layer、--no-colorbar/--no-gizmo/--no-info
└── mcp/
    └── server.zig               # 拡張: .tar.gz/連番 paths 対応、個別HUDオプション、p3_add_layer / p3_configure_layer 追加
```

---

## Dependency-Ordered 6-Phase Execution Architecture

タスク分解（`tasks.md`）および実装は、手戻りが一切発生しない以下の依存順序で進める：

1. **Phase 1: データ入力基盤（項目 1, 2）**
   - `src/io/tar_source.zig` → `src/platform/paths.zig` → `src/data/dataset_sequence.zig` (`open` の `.tar`/`.tar.gz`/`.tgz`/`.gz` 対応 + `openPaths`)。
   - *理由*: 対応拡張子と複数パス読込 API を最初に確定させることで、後続の CLI 起動・D&D・Win32 ダイアログフィルタ・アプリ内ピッカー・マルチレイヤー追加のすべてが同じ API を一度で再利用できる。
2. **Phase 2: 起動体験・文字鮮明化・脱「AI っぽい UI」デザイン刷新（項目 3, 4, 5）**
   - `src/cli/commands.zig`（引数なし GUI 起動＆パス直接起動）、`src/platform/window.zig`（Win32 Per-Monitor DPI V2 ＋複数ファイル `WM_DROPFILES`）、`shaders/ui.frag` & `shaders/spv/ui.frag.spv`、`src/ui/design_tokens.zig`、`src/ui/studio_overlay.zig`（`@round` スナップ＋グループ区切りツールバー）。
   - *理由*: 新しいトークン寸法（角丸 `4/6/8px`・余白・文字描画）を先に固めることで、Phase 3〜5 で追加するポップアップ・モーダル・レイヤーパネルを最初から新デザインで組める。
3. **Phase 3: ファイル選択（ネイティブ Explorer ＋ アプリ内ピッカー）＆ YouTube 風 FPS UI（項目 6, 7）**
   - `src/platform/dialog.zig`（Win32 `comdlg32` / `shell32`）、`src/ui/studio_overlay.zig`（`modified_desc` 既定ソート切替・Windows `navigateUp`・スクロールバー・検索・FPS ポップアップ `5..120`）、`src/render/vk_context.zig` イベント配線。
4. **Phase 4: 書き出し個別 HUD・ベクター SVG 陰影・進捗＆完了モーダル（項目 8, 9, 10）**
   - `ExportHudOptions` 貫通（`studio_overlay.zig` / `svg_writer.zig` / `video_exporter.zig` / `commands.zig` / `server.zig`）、`buildSvgPrimitivesAlloc` 面法線シェーディング、`VkContext` 1フレーム進捗描画フラッシュ → 完了モーダル。
5. **Phase 5: マルチレイヤー VTK 重ね合わせ＆同時再生・一括書き出し（項目 11）**
   - `VkContext` の `GpuMeshSlot` 配列化、`LayerManager`（異種ステップ `min(global_step, stepCount_i - 1)` 同期・統合 BoundingBox）、`StudioOverlay` 「レイヤー」パネル、`video_exporter` / CLI `--layer` / MCP `p3_add_layer`・`p3_configure_layer` 統合。
6. **Phase 6: Spec-Kit 検証ゲート＆Windows `ReleaseFast` バイナリ反映**
   - `spirv-val` → `quint` → `zig build test` → `fuzz` → 5ターゲットクロスビルド → `p3.exe` ビルド＆ `/mnt/c/Users/kitamura/Downloads/p3.exe` コピー。

---

## Self-Contained Implementation Guardrails (Zig `0.17.1` & Existing Test Invariants)

*Zig コンパイラや Spec-Kit CLI が入っていない別環境・別モデルで本ドキュメント群を読む場合でも、手戻りやビルドエラーを起こさないための必須実装規約：*

### 1. Zig `0.17.1` API Rules Used in This Repository
- **`std.ArrayList(T)` は Unmanaged 仕様**: 初期化は `var list: std.ArrayList(T) = .empty;` とし、`try list.append(gpa, item)` / `list.deinit(gpa)` のように毎回 `Allocator` を渡す（`.init(gpa)` は存在しない）。
- **新しい `std.Io` インターフェース**: ファイル・ディレクトリ操作は `io: std.Io` を受け取り、`std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true })` 等を使用する。メモリバッファからの `Reader` は `var r: std.Io.Reader = .fixed(slice);` を用いる。
- **`std.compress.flate` 解凍**: `var decomp: std.compress.flate.Decompress = .init(&in_reader, .gzip, window_buf);`（`window_buf` は `flate.max_window_len` バイト）とし、`decomp.reader.readSliceShort(buf)` で読み出す（`src/io/zip_source.zig:263-288` 参照）。
- **配列初期化**: `**` 繰り返し演算子は廃止されているため、固定値埋めには `@splat(val)` を使用する。
- **C FFI 禁止と動的ロード**: `@cImport` は一切使用しない。Win32 DLL（`user32.dll`, `comdlg32.dll`, `shell32.dll`, `ole32.dll`）は `src/platform/` 内で `if (builtin.os.tag == .windows)` ガード付きの `extern "system"` 関数ポインタ型と `std.DynLib.openZ` / `lookup` で呼び出し、Linux からの5ターゲットクロスコンパイルを常に通す。

### 2. Existing Test Invariants That MUST Be Preserved
1. **`src/platform/dialog.zig:244` (`backendsFor(.windows)` 単体テスト)**:
   - 既存テストが `backendsFor(.windows)` の戻り値として `.{ .powershell }` を検証しているため、`backendsFor` 関数自体は変更せず、`dialog.show` の冒頭で `if (native_os == .windows)` のときに Win32 ネイティブ DLL ダイアログ（`GetOpenFileNameW` / `SHBrowseForFolderW`）を優先実行し、DLL 呼び出し不能時のみ既存の `backendsFor` ループへフォールバックする構造にする。
2. **`src/ui/studio_overlay.zig:4421` (`[フォルダを選択]` 単体テスト)**:
   - `StudioOverlay` 単体のテストでは、書き出しカード内の `[フォルダを選択]` クリック時に `ov.isFilePickerOpen() == true` かつ `ov.pickerMode() == .choose_folder` となることを検証している。そのため `StudioOverlay` 単体のメソッド挙動は維持したまま（または新規 `UiAction` 通知を併用し）、`VkContext` の実ウィンドウイベント処理側でネイティブ `dialog.show` が成功/キャンセルされた場合にピッカーを閉じて結果を即適用する。
3. **`shaders/spv/*.spv` 同梱キャッシュの同期**:
   - クロスコンパイル時は `shaders/spv/ui.frag.spv` が `@embedFile` されるため、`shaders/ui.frag` を変更した際は必ず `glslangValidator -V shaders/ui.frag -o shaders/spv/ui.frag.spv` と `spirv-val shaders/spv/ui.frag.spv` を実行してバイナリを更新する。

## Complexity Tracking

Constitution 違反・例外は **0 件**（該当なし）。
