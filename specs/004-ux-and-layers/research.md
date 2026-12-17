# Phase 0 Research & Design Decisions: `004-ux-and-layers`

## 1. Pure-Zig `.tar` / `.tar.gz` / `.tgz` / 単一 `.gz` アーカイブ直接展開設計

- **Decision**:
  - 外部Cライブラリ（`zlib`, `libarchive` 等）や外部 `tar`/`gzip` コマンド、一時ファイル展開を一切使わず、`src/io/tar_source.zig` を新設して `src/data/dataset_sequence.zig` に統合する。
  - **Zig `0.17.1` Gzip ストリーム解凍方式**:
    - 既存 `src/io/zip_source.zig`（L263–289）で実証済みの Zig `0.17.1` 標準 `std.compress.flate` パターンに準拠し、コンテナ種別に `.gzip` を指定する：
      ```zig
      const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
      defer gpa.free(window_buf);
      var in_reader: std.Io.Reader = .fixed(compressed_bytes);
      var decomp: std.compress.flate.Decompress = .init(&in_reader, .gzip, window_buf);
      ```
    - `decomp.reader.readSliceShort` で `max_total_uncompressed_bytes`（既定 `2 GiB`）または単一 `.gz` の `max_entry_bytes`（既定 `512 MiB`）までチャンク読み出しを行い、上限到達時はさらに `1 byte` プローブ読み出しを行って超過ストリーム（Gzip Bomb）を OOM 前に `error.EntryTooLarge` として即座に遮断する。
  - **TAR ヘッダ走査（POSIX ustar / PAX / GNU LongLink）**:
    - 512 バイトブロック単位で走査し、連続2ブロックのゼロブロック（または EOF）で終端とする。
    - ヘッダチェックサム検証（オフセット `148..156` を空白 `0x20` 8バイトとして符号なし加算検証）を行い、破損データや非 tar バイナリを `error.InvalidTar` で確実に弾く。
    - 長大パス名対応として GNU `typeflag == 'L'`（`././@LongLink`）および POSIX.1-2001 PAX 拡張ヘッダ `typeflag == 'x'`（`<len> path=<utf8>\n` レコード）を解決し、深いディレクトリ階層のシミュレーション結果も欠落なく読み取る。
    - 通常ファイル（`typeflag == '0'` または `0`）のみを対象とし、ディレクトリ（`'5'`）、シンボリックリンク（`'2'`）、macOS AppleDouble メタファイル（basename が `._` 始まり、`__MACOSX/` 配下、`.DS_Store`）を自動除外する。
  - **マジックバイト＆二重拡張子判定**:
    - 先頭2バイトが `0x1F 0x8B` の場合は Gzip ストリームと判定する。Gzip 解凍後（または非圧縮ファイル）において、オフセット `257..262` が `"ustar"` であるか、ファイル名が `.tar` / `.tar.gz` / `.tgz` で終わる場合は `TarArchive` として複数ステップ（またはアーカイブ内 `.pvd`）を構築する。
    - それ以外の `.gz`（例: `flow.vtk.gz`, `mesh.vtu.gz`, `points.csv.gz`）は `.gz` を除いた基底ファイル名から `detectMeshFormat` と `vtu_xml.DatasetKind.fromExtension` を解決し、単一ステップのインメモリバッファソース（`EntrySource.owned_bytes`）として保持する。
- **Rationale**:
  - Linux / HPC 環境で標準的な `.tar.gz`（ユーザー実機データ `rbc_vtk.tar.gz` 含む）および単一 `.vtk.gz` を Windows 上でも解凍ソフト不要・一時ファイルゼロで直接高速表示でき、Constitution Principle I（FFIゼロ）と Principle III（5,000回以上のファジング耐性）を完全に満たす。

---

## 2. 連番 VTK 複数ファイル一括投入・フォルダ投入・ダブルクリック起動・D&D バッチ処理

- **Decision**:
  - **`DatasetSequence.openPaths(io, gpa, paths)` の新設**:
    - `paths.len == 1` の場合は `DatasetSequence.open(io, gpa, paths[0])` へ委譲する（単一ファイル、フォルダ、`.zip`、`.tar.gz`、`.pvd`、`.vtk.gz` すべて対応）。
    - `paths.len > 1` の場合は、渡されたパス群から対応データセットファイルを抽出し、既存の自然順比較器（`step_2.vtk` < `step_10.vtk`）でソートして `SourceKind.file_list` の1つの時系列 `DatasetSequence` を構築する。
  - **引数なしダブルクリック起動とエクスプローラー D&D 起動 (`src/cli/commands.zig`)**:
    - `args.len <= 1` のとき、`printUsage` で終了していた従来の挙動を改め、`runView` を初期パスなし（ウェルカム画面）で直接起動する。
    - `args[1]` が `--help` / `-h` / `help` のときは従来通り CLI ヘルプを出力して終了コード `0` で終了する。
    - `args[1]` が既知サブコマンド（`inspect`, `slice`, `convert`, `view`, `export`, `mcp`）でも `-` 始まりのフラグでもない場合、`args[1..]` 全体を初期パス群として `runView` へ渡す。これにより Windows エクスプローラー上で `p3.exe` アイコンにファイル・フォルダ・複数連番 VTK をドロップして起動する標準操作がそのまま機能する。
  - **ウィンドウ D&D の複数ファイル一括イベント化 (`src/platform/window.zig`)**:
    - Win32 `WM_DROPFILES` ハンドラで `DragQueryFileW(hdrop, 0xFFFFFFFF, null, 0)` によりドロップ総数 $N$ を取得し、$0..N-1$ の全 UTF-16 パスを UTF-8 化して1回のバッチドロップ（複数パスの場合は連番 `openPaths`、単一フォルダなら `openDirectory`）として `VkContext` へ渡す。Linux XCB `Xdnd` の `text/uri-list` 複数行 URI も同様に一括収集する。
- **Rationale**:
  - CLI ツールとしての既存サブコマンド体系・スクリプト互換性を 100% 保ったまま、一般デスクトップアプリとして当然期待される「ダブルクリックで開く」「アイコンやウィンドウにフォルダや連番ファイルをまとめて投げる」体験を実現する。

---

## 3. Windows HiDPI 対応と滲みのない高精細文字レンダリング

- **Decision**:
  - **文字がぼやけて「32bit ソフトのように見えた」3つの根本原因と対策**:
    1. **Windows DWM による DPI ビットマップ拡大ぼかし**: プロセスが DPI Unaware 扱いだったため、Windows 拡大率 125% / 150% 環境で論理解像度のフレームバッファが OS 側でバイリニア拡大されていた。
       - 対策: `src/platform/window.zig` の `Win32Native.open` 冒頭（`CreateWindowExW` の前）で `user32.dll` から `SetProcessDpiAwarenessContext` を `std.DynLib` 解決し、`DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2`（`@as(isize, -4)`）を設定する（古い Windows ビルド向けに `SetProcessDPIAware` をフォールバック呼び出し）。あわせて `GetDpiForSystem` / `GetDpiForWindow` で実効 DPI スケールを取得し、論理初期サイズ（`1280x800`）を物理ピクセルへスケールする。
    2. **グリフ頂点のサブピクセル小数座標**: `StudioOverlay.emitTextLeft` でセンタリング計算（`rect.x + (rect.w - text_w) * 0.5`）の結果が `0.3px` や `0.5px` の端数を持ち、`VK_FILTER_LINEAR` アトラスサンプラで隣接テクセルが混色していた。
       - 対策: `emitTextLeft` の各グリフクワッド左上座標 `gx`, `gy` に `@round(...)` を適用し、グリフテクセルと物理フレームバッファピクセルを 1:1 整列させる。
    3. **小サイズ文字のアルファ減衰（細り・コントラスト不足）**: 線形カバレッジ値をそのままブレンドすると日本語の細画が背景に沈んで眠く見える。
       - 対策: `shaders/ui.frag` の `UI_MODE_GLYPH` でサンプルしたアルファ `a` に対し `a = pow(clamp(a, 0.0, 1.0), 0.72);` のガンマ/ステム強調補正を適用し、`glslangValidator -V` と `spirv-val` で `shaders/spv/ui.frag.spv` を再生成する。
- **Rationale**:
  - OS スケーリング層・CPU レイアウト座標層・GPU フラグメントシェーダ層の3段すべてでぼやけ要因を除去することで、64bit ネイティブ Vulkan アプリにふさわしいカミソリのように鮮明な日本語 UI 文字を実現する。

---

## 4. 脱「AI っぽい UI」のプロ仕様デスクトップスタジオ刷新

- **Decision**:
  - 現行 `src/ui/design_tokens.zig` の「Tailwind 風の青みスレート背景（`#12161F`〜`#2A3244`）＋高彩度ネオンシアン（`#4CC9F0`）＋大きな丸角（`14px`）とピル型ボタン（`999px`）の多用＋大半径ドロップシャドウ（`16px / 32px`）」を廃止し、Blender / DaVinci Resolve / VS Code / Figma 等のプロ向けデスクトップ制作・解析ツールに共通する **無彩色ニュートラルチャコール＋シャープな構造階層** へ刷新する：
    - **ダークテーマ配色（無彩色グレー階層・色かぶりゼロ）**:
      - `surface_canvas`: `#16171A`（3D ビューポート背景連動時にも Viridis / Plasma 等のカラーマップ知覚を歪めない低彩度チャコール）
      - `surface_card`: `#1E2024`（alpha `0.94`）
      - `surface_modal`: `#24262B`（alpha `0.98`）
      - `surface_control`: `#2C2F36`（alpha `0.96`）
      - `surface_row_alt`: `#22242A`（alpha `0.80`）
      - `border_hairline`: `rgba(255, 255, 255, 0.11)` / `border_strong`: `rgba(255, 255, 255, 0.24)`
      - `accent_primary`: `#3B82F6`（落ち着いたスタジオブルー）、`accent_container`: `#1E3A5F`、`text_on_accent`: `#FFFFFF`
    - **形状・影スケールの引き締め**:
      - 角丸: `radius_sm = 4.0`, `radius_md = 6.0`, `radius_lg = 8.0`（従来の `6 / 10 / 14` および汎用ボタンでの `radius_pill = 999.0` を廃止し、矩形ベースの端正なコントロールへ統一）
      - シャドウ: `shadow_blur_card = 8.0`, `shadow_blur_modal = 16.0`, `shadow_color = rgba(0, 0, 0, 0.32)` に抑え、影ではなく 1px ヘアライン境界と明度差で階層を表現する。
    - **上部ツールバーの機能グループ構造化**:
      - 横一列に均質なピルが並んでいた構成を改め、1px 縦セパレータで **① データ入力（開く／レイヤー）｜② カメラ視点｜③ 可視化制御（表現モード／変数／表示設定／断面）｜④ システム＆出力（テーマ／書き出し〔プライマリ強調〕）** の4グループに視覚整理する。
- **Rationale**:
  - AI 生成 Web ダッシュボード特有の安っぽさを一掃し、科学技術計算のカラーマップを正確に観察できるプロ用デスクトップツールとしての品格と視認性を両立する。

---

## 5. Win32 ネイティブ Explorer ダイアログ・アプリ内ピッカー刷新・YouTube 風 FPS ポップアップ

- **Decision**:
  - **コンソールちらつきゼロの Win32 ネイティブダイアログ (`src/platform/dialog.zig`)**:
    - 従来の PowerShell サブプロセス起動では環境によってコンソール抑制や STA 制約でダイアログが出ないケースがあったため、`native_os == .windows` 時は `dialog.show` の先頭で Win32 共通ダイアログ DLL を `std.DynLib` で直接呼び出す：
      - ファイル選択（`.open_file`）: `comdlg32.dll` の `GetOpenFileNameW`（`OPENFILENAMEW` ABI 明示定義、フラグ `OFN_EXPLORER | OFN_PATHMUSTEXIST | OFN_FILEMUSTEXIST | OFN_ALLOWMULTISELECT | OFN_NOCHANGEDIR`、バッファ `64 KiB` UTF-16、フィルタに `.vtk;*.vtu;*.vtp;*.vti;*.vts;*.vtr;*.pvd;*.csv;*.zip;*.tar;*.tar.gz;*.tgz;*.gz` を登録）。複数選択時は `dir\0file1\0file2\0\0` 形式を複数フルパス配列へ展開して返す。
      - フォルダ選択（`.pick_folder`）: `shell32.dll` の `SHBrowseForFolderW` + `SHGetPathFromIDListW`（`BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE`）および `ole32.dll` の `CoTaskMemFree` で選択フォルダパスを取得する。
    - **既存単体テスト互換性の維持**:
      - `dialog.zig:244` の `backendsFor(.windows)` テスト（フォールバックコマンド列の検証）はそのまま維持し、Win32 DLL 呼び出しはその前段のネイティブ高速パスとして実装する。
      - `studio_overlay.zig:4421` の単体テスト（`StudioOverlay` 単体で `[フォルダを選択]` を押した際に `isFilePickerOpen() == true` になる検証）を壊さないよう、`StudioOverlay` 自体は `.open_file` / `.open_folder` / `.choose_export_folder` アクションを返しつつ、`VkContext` の実ウィンドウイベントループ側で先に `dialog.show` を呼び、`.selected` / `.cancelled` ならアプリ内ピッカーを閉じたまま即時反映し、`.unavailable` のときのみアプリ内ピッカーを表示する二段構えとする。
  - **アプリ内ファイルピッカーの全面改善 (`src/ui/studio_overlay.zig`)**:
    - **ソート切替（デフォルト：更新日時・新しい順）**: `FilePickerSortOrder = enum { modified_desc, name_asc }`（既定 `.modified_desc`）を持たせ、ディレクトリ走査時に各エントリの `mtime`（ナノ秒タイムスタンプ）を取得する。常にディレクトリをファイルより先に並べた上で、ヘッダ右上のソート切替ボタン（`[並び順: 更新日時 ▼]` / `[並び順: 名前順 ▲]`）で1クリック切替する。
    - **Windows パス対応 `navigateUp`**: `'/'` と `'\\'` の双方を区切り文字として認識し、`C:\Users` → `C:\`、`C:\` → ルート維持として Windows パスでも確実に親移動できるように修正する。
    - **エクスプローラー風操作性**: 右端のドラッグ対応スクロールバー＋総件数表示、種別バッジ（フォルダアイコン、`VTK`, `XML`, `TAR/GZ`, `ZIP`, `CSV`）、上部の絞り込みフィルタ＆パス直接入力バー、現在開いているディレクトリ自体を連番として開く `[このフォルダを開く]` ボタンを追加する。
  - **YouTube 風 FPS ポップアップ (`src/ui/studio_overlay.zig`)**:
    - タイムライン右の `[15 fps]` ボタンをクリックすると、1段階ずつ巡回するのではなくボタン直上に6項目（`5 / 15 / 24 / 30 / 60 / 120 fps`）のポップアップカードを展開する。現在値にチェックマークを表示し、任意の項目をクリックすると `UiAction{ .set_fps = chosen_fps }` を発火してポップアップを即座に閉じる。Quint モデル `layer_sync.qnt` の `popupExclusivityInv` に従い、モーダルオープン時やメニュー外クリック時は即座に閉じる。
- **Rationale**:
  - Windows 実機では慣れ親しんだ本物のエクスプローラーがちらつきゼロで開き、WSLg やヘッドレス環境でもエクスプローラー並みに使いやすいファイルピッカーが機能し、再生速度変更も YouTube と同じ直感操作になる。

---

## 6. 書き出し周囲 UI（HUD）個別指定・ベクター SVG 面法線陰影・進捗＆完了モーダル

- **Decision**:
  - **`ExportHudOptions` の導入**:
    - 従来の単一 `include_hud: bool` を `ExportHudOptions = struct { colorbar: bool = true, gizmo: bool = true, info: bool = true }` へ拡張する（`--no-hud` や `show_hud: false` は3フィールドすべて `false` にマップして後方互換性を100%維持）。
    - 書き出しモーダルに3つの個別トグルボタン（`[✓ カラーバー]` `[✓ 方位ギズモ]` `[✓ 情報・時刻]`）を配置し、`StudioOverlay.buildExportHudVertices`・`video_exporter.ExportConfig`・SVG 出力のすべてに貫通させる。
  - **ベクター SVG の面法線ライティング陰影 (`src/export/video_exporter.zig`, `src/export/svg_writer.zig`)**:
    - 現行 `buildSvgPrimitivesAlloc` は頂点スカラーの平均色をそのままフラットに出力していたため、3D メッシュの凹凸や傾きが消えて実画面と大きく乖離していた。
    - 各投影対象三角形 $(\mathbf{v}_0, \mathbf{v}_1, \mathbf{v}_2)$ についてビュー空間（またはカメラ基準ワールド空間）での面法線 $\mathbf{n} = \text{normalize}((\mathbf{v}_1 - \mathbf{v}_0) \times (\mathbf{v}_2 - \mathbf{v}_0))$ を計算し、カメラ右上前方からの正規化ライト方向 $\mathbf{l} = \text{normalize}(0.35, 0.45, 0.82)$ との両面内積 $|\mathbf{n} \cdot \mathbf{l}|$ を用いて輝度係数 $I = \text{clamp}(0.32 + 0.68 |\mathbf{n} \cdot \mathbf{l}|, 0.0, 1.0)$ を乗算する。これにより `mesh.frag` の3Dシェーディングと視覚的に調和した立体的なベクター `<polygon>` SVG が得られる。
    - さらに `prepareSvgFrame` でも `ExportHudOptions.colorbar` と `ExportHudOptions.info` を参照し、OFF 指定された凡例・時刻テキストを確実に抑止する。
  - **1フレーム事前フラッシュ付き「書き出し中...」＆「書き出し完了」モーダル (`layer_sync.qnt` `exportProgressFlushInv` 準拠)**:
    - GUI で `[書き出し実行]` が押されたフレームでは、まだ `video_exporter.exportMedia` を呼ばず、`StudioOverlay` を `.exporting_progress`（「書き出し中... しばらくお待ちください」）状態へ遷移させて `pending_gui_export = true` を立て、そのフレームを確実にスワップチェーンへ `vkQueuePresentKHR` する。
    - 次フレームの冒頭（`export_progress_flushed == true` 後）で `video_exporter.exportMedia` を実行し、成功時は保存先フルパスを格納した `.export_complete`（「書き出し完了」モーダル＋フルパス表示＋`[OK / 閉じる]` ボタン）へ、失敗時はエラー理由を示す `.export_error` モーダルへ遷移させて即座に再描画する。
- **Rationale**:
  - 動画や連番書き出し中の「固まったのか動いているのか分からない不安」と「本当にどこへ保存されたか確認したい要望」、そして「SVG出力だけ見た目が変わりすぎる問題」を一挙に解決する。

---

## 7. お絵かきソフト風マルチレイヤーアーキテクチャと Vulkan `GpuMeshSlot` 設計

- **Decision**:
  - **GPU バッファのレイヤースロット化 (`GpuMeshSlot`)**:
    - `VkContext` 内の単一メッシュ用バッファ群（`xs_buf`, `ys_buf`, `zs_buf`, `scalars_buf`, `normals_buf`, `index_buf`, `line_index_buf`, `edge_index_buf`, 各要素カウント, `mesh_bbox`, `scalar_range`, `mesh_color_from_scalar`, `representation`, `visible`）を `GpuMeshSlot` 構造体として切り出し、`VkContext` は `layer_slots: std.ArrayList(GpuMeshSlot)` を保持する。
    - 既存の単一メッシュ API（`uploadSoaMesh`）は `layer_slots[0]` を自動確保・更新するラッパーとして維持するため、既存の全ユニットテスト・CLI 単一ファイル経路は1行も壊れない。
    - 描画パス（スワップチェーン描画およびオフスクリーン書き出し描画の双方）では、単一の `VkRenderPass`（共有カラー＋共有 `D32_SFLOAT` 深度バッファ）内で `layer_slots` を走査し、`slot.visible` かつ頂点数 $> 0$ の全レイヤーについて、共通カメラ MVP・共通スライス平面と、レイヤー固有の `scalar_range` / `mesh_color_from_scalar` / `resolveDrawPlan(slot.representation, ...)` を Push Constants に詰めて連続 `vkCmdDrawIndexed` / `vkCmdDraw` する。これによりレイヤー間の前後関係（オクルージョン）がハードウェア深度バッファでピクセル単位に正しく合成される。
  - **`LayerManager` と異種タイムステップ同期規則 (`layer_sync.qnt` `multiLayerStepSyncInv` 準拠)**:
    - 各 `Layer` は固有の `id`、`name`（ファイル/フォルダ名）、`seq: DatasetSequence`、`visible: bool = true`、`representation: RepresentationMode = .auto`、`active_scalar_idx: ?usize = null`、`uploaded_step: ?u32 = null` を持つ。
    - グローバル総ステップ数は `global_total_steps = max(1, max_{layer} layer.seq.stepCount())` とする。
    - グローバルステップ `global_step` において、各可視レイヤー `i` が表示すべきステップは `target_step_i = @min(global_step, layer_i.seq.stepCount() - 1)` とする。`layer_i.uploaded_step == target_step_i` かつスライス/変数条件が変わっていなければそのレイヤーの CPU パース＆GPU 再アップロードをスキップする（例：1ステップの静止血管壁レイヤーと 100ステップの赤血球 `.tar.gz` レイヤーを重ねて再生する際、血管壁レイヤーは初回アップロードのみで毎フレーム再パースゼロで 60/120fps 合成される）。
    - カメラ自動フィット時は全可視レイヤーの `BoundingBox` の和集合（union AABB）を基準とし、カラーバーと変数セレクタは現在選択中の「アクティブレイヤー」の属性を表示・編集する。
- **Rationale**:
  - 複雑なノードグラフを一切導入せず、誰もが使ったことのある「お絵かきソフトのレイヤーリスト（＋追加・目アイコン・選択・削除）」のメンタルモデルで、静止形状＋非定常流体の重ね合わせ再生・書き出しを高効率かつ形式検証済みの安全性で実現する。
