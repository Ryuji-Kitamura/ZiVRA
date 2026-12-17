# Phase 0 Research & Design Decisions: `003-cross-platform`

## 1. デザインシステム導入と State Layer（触覚フィードバック）・モーダル即時閉鎖・ホバー追従

- **Decision**:
  - 参考記事（`https://blog.nijibox.jp/article/designsystem_case/`：Material Design 3、Apple HIG、デジタル庁デザインシステム、SmartHR Design System、IBM Carbon 等の体系的構築事例）の原則に基づき、UIハードコード色・余白を全廃し、`src/ui/design_tokens.zig` に **Semantic Design Tokens** を集約する。
  - **トークン階層**:
    - `Surface`: `canvas`（3D背景連動）、`surface_1`（フローティングカード）、`surface_2`（モーダル/ポップオーバー）、`surface_3`（入力コントロール/ピル軌道）、`scrim`（モーダル背面遮光）。
    - `Text & Icon`: `text_primary`（コントラスト比 $\ge 7:1$）、`text_secondary`（$\ge 4.5:1$）、`text_disabled`、`text_on_accent`。
    - `Accent & Border`: `accent_primary`、`accent_container`、`border_hairline`（1px 半透明境界）、`status_success` / `status_warning` / `status_error`。
    - `State Layer`: `Default (0%)`、`Hover (+8% overlay)`、`Pressed (+14% overlay + 1px scale/offset)`、`Active (accent container + primary border)`、`Disabled (38% opacity)`。
    - `Layout Scale`: 8px基準グリッド（`4 / 8 / 12 / 16 / 24 / 32 px`）、角丸スケール（`sm=6px`, `md=10px`, `lg=14px`, `pill=999px`）、SDFソフトドロップシャドウ（`ui.frag` での距離場減衰影）。
  - **ベクターアイコン**: フォント未収録記号やテキスト代用に頼らず、`src/ui/vector_icons.zig` で2Dプリミティブ（開くフォルダ、書き出し、再生/一時停止/コマ送り、太陽/月テーマ、面/線/点モード、閉じる `×`、チェックマーク）を鮮明に描画し、`Gen Interface JP` ラベルと併記する。
  - **モーダル閉鎖・ホバー追従バグの根治**:
    - `002` では `handlePointerDown` 内で `closeFilePicker()` を呼んで `none` を返した後、呼び出し側が「閉じた後の `isPointerOverUi`（= `false`）」を見ていたため `needs_redraw` が立たなかった。
    - `003` では `UiEventResult = struct { action: UiAction, consumed: bool, visual_changed: bool }` を返す設計とし、Quint モデル `ui_viewport.qnt` の不変条件 `uiRedrawConsistencyInv` に従い、`visual_changed == true`（モーダル閉鎖、ホバー遷移、押下開始/解除、テーマ切替）のすべてで無条件に `needs_redraw = true` を発火させる。また非ドラッグ中の `PointerMove` イベントも常時 `StudioOverlay.handlePointerMove` へ転送する。
- **Rationale**:
  - 「クリックした感がない」「少しドラッグしないとウィンドウが消えない」という実機課題を設計レベル（形式検証＋トークン体系）で根絶し、初心者にも直感的でモダンな操作感を実現する。

## 2. 線分レンダリング（`hello.vtk` 対応）・表現モード切替・表示設定カード

- **Decision**:
  - `SoaMesh.extractRenderLines(gpa, mode)` を追加する：
    - `.explicit_lines_only`: `CellType.line`（2頂点）および `CellType.poly_line`（連続線分 `(v0,v1), (v1,v2), ...`）から線分インデックス列を抽出。
    - `.all_edges`: サーフェス・体積セル（三角形、四角形、四面体、六面体等）の外周エッジも含めて重複除去（または高速ペア抽出）したワイヤーフレーム線分インデックス列を抽出。
  - `VkContext` に3本のグラフィックスパイプラインを保持する：
    1. `surface_pipeline`: `VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST`（法線ライティング有効）
    2. `line_pipeline`: `VK_PRIMITIVE_TOPOLOGY_LINE_LIST`（アンリットまたはフラット発色、`wideLines` 対応時は `vkCmdSetLineWidth`、非対応環境でも視認性の高い高コントラスト発色）
    3. `point_pipeline`: `VK_PRIMITIVE_TOPOLOGY_POINT_LIST`（頂点シェーダの `gl_PointSize` に `DisplayConfig.point_size_px` をプッシュ定数経由で渡す）
  - **表現モード (`RepresentationMode`)**:
    - `Auto (自動)`: 三角形があれば `Surface`（＋明示的 `line`/`poly_line` セルも同時描画）、三角形が0で線分があれば `Wireframe/Lines`（これで `hello.vtk` が自動的に美しい線分で表示される）、両方0なら `Points`。
    - `Surface (面)` / `Wireframe (線)` / `Points (点・粒子)`: ユーザー選択により強制切替。
- **Rationale**:
  - `llvmpipe` を含む標準 Vulkan 1.4 環境すべてで `gl_PointSize` と `LINE_LIST` が確実に動作し、`hello.vtk` の不可視問題と表現切替ニーズを同時に解決できる。

## 3. 全主要 VTK 形式（Legacy 5種 ASCII/Binary ＋ XML 6種）・`CELL_DATA`・複数スカラー・時間変数選択

- **Decision**:
  - **Legacy `.vtk` (`src/parse/vtk_legacy.zig`)**:
    - `ASCII` に加え `BINARY`（VTK仕様準拠の Big-Endian `f32`/`f64`/`i32`/`u8` バイナリストリーム＋改行スキップ）を実装。
    - データセット種別として既存の `POLYDATA`, `UNSTRUCTURED_GRID`, `STRUCTURED_POINTS` に加え、`STRUCTURED_GRID`（`DIMENSIONS nx ny nz` + 明示 `POINTS` → 暗黙六面体/四角形/線分セル生成）および `RECTILINEAR_GRID`（`X_COORDINATES`, `Y_COORDINATES`, `Z_COORDINATES` の直積格子展開）を追加。
    - `FIELD FieldData N` 内の `TimeValue` / `TIME` 配列を読み取り、ステップ時刻メタデータとして保持。
  - **XML VTK (`src/parse/vtk_xml.zig` または `vtu_xml.zig` 拡張)**:
    - 既存の Base64 / Appended Raw / Zlib / LZ4 ブロックデコーダを共通基盤化し、`UnstructuredGrid (.vtu)` に加え `PolyData (.vtp: Verts/Lines/Strips/Polys)`、`ImageData (.vti: WholeExtent/Origin/Spacing)`、`StructuredGrid (.vts: WholeExtent + Points)`、`RectilinearGrid (.vtr: WholeExtent + Coordinates)` をすべて `SoaMesh` へ統一変換する。
  - **`CELL_DATA` ＆ 複数スカラー配列 (`ScalarFieldCatalog`)**:
    - `SoaMesh` に `scalar_fields: std.ArrayListUnmanaged(ScalarField)` を持たせ、`domain: enum { point, cell }`、`name: []const u8`、`values: []f32`（3成分ベクトル配列の場合は大きさ `|v|` も `<name>_mag` として自動登録可能）を格納する。
    - `cell` ドメインのスカラーが選択された場合、セルごとの値を構成頂点（フラット色付け用展開バッファまたは頂点平均バッファ）へ高速転写してGPUへアップロードする。
  - **時間変数 (`TimeAxisDescriptor`)**:
    - 候補ソース `field_time_value`（VTK `TimeValue`）、`pvd_timestep`（`.pvd` の `timestep`）、`csv_column:<col>`（CSV内の `time`/`t`/`step` または任意の数値列）、`sequence_index`（`0, 1, 2, ...`）を自動検出し、GUI/CLI/MCPから「どの変数を時間軸として使うか」を参照・切替可能にする。
- **Rationale**:
  - ParaView ユーザーが日常的に扱う主要 VTK ファミリーを単一バイナリ・FFIゼロで網羅し、属性・時間軸の透明性と制御性を両立する。

## 4. 多彩な静止画・アニメーション・動画エンコーダ設計（純粋Zig内蔵8形式 ＋ `ffmpeg` 4コーデック）

- **Decision**:
  - **内蔵静止画エンコーダ（FFIゼロ）**:
    1. `PNG` (`src/export/png_writer.zig` 拡張): `PngCompressionLevel` (`store` = 非圧縮ブロック, `fast`, `default`, `best`) を `std.compress.flate` パラメータ（およびPNGフィルタ選択）で制御。
    2. `JPG` (`src/export/jpeg_writer.zig` 新規): RGB→YCbCr変換、8x8 FDCT、量子化テーブルスケーリング（品質 `1..100`）、ジグザグ走査、標準ベースラインハフマン符号化による純粋Zig JFIF/JPEGエンコーダ。
    3. `PPM`: 既存 Binary P6。
    4. `SVG` (`src/export/svg_writer.zig` 新規):
       - 線分・ワイヤーフレーム・断面ポリゴン・点群（プリミティブ数 $\le$ 閾値 `max_vector_primitives`、既定 `25,000`）は現在のカメラMVP行列で2Dスクリーン投影＋奥行きソート（Painter法）を行い、純粋な `<line>` / `<polygon>` / `<circle>` として出力。
       - 閾値超過の大規模サーフェスメッシュ（または `--svg-mode hybrid` 指定時）は、Vulkanオフスクリーン描画のPNG Base64 `<image>` に、拡大しても一切ボケないベクター `<linearGradient>` カラーバーと `<text font-family="Gen Interface JP, sans-serif">` ラベルを重ねたハイブリッドSVGを出力。
  - **内蔵アニメーションエンコーダ（`ffmpeg` 不要・単一ファイル完結）**:
    5. `APNG` (`src/export/apng_writer.zig` 新規): PNG仕様準拠の `acTL`（総フレーム数・ループ回数）、各フレームの `fcTL`（`delay_num`/`delay_den`）＋ `IDAT`（先頭）/`fdAT`（2フレーム目以降、シーケンス番号付き）チャンクを生成。全モダンブラウザ対応・フルカラー可逆。
    6. `Animated GIF` (`src/export/gif_writer.zig` 新規): Median-Cut（またはOctree）256色パレット量子化＋ディザリングオプション＋可変長コード LZW 圧縮＋Netscape `2.0` ループ拡張ブロックによる GIF89a エンコーダ。
    7. `Animated SVG` (`src/export/svg_writer.zig` 内): JavaScript（`<script>`）を一切使わず、`<img>` タグやメール/Markdownプレビューでも安全に再生できる純粋 CSS `@keyframes` 方式（`<g class="frame" id="f0">...</g>` の `visibility`/`opacity` を `steps(1, end)` でフレーム切替）で生成。総ベクター要素数が安全上限（既定 `100,000`）を超える場合は各フレームをコンパクト埋め込みラスタまたは上限警告へ自動制御。
    8. `PNG Sequence`: 指定フォルダへの `frame_0000.png` 連番出力。
  - **`ffmpeg` パイプ連携動画エンコーダ（`src/export/video_exporter.zig` 拡張）**:
    9–11. コンテナ `MP4 (.mp4)` / `WebM (.webm)` / `MKV (.mkv)` × コーデック `H.264 (libx264)` / `H.265 (libx265)` / `VP9 (libvpx-vp9)` / `AV1 (libsvtav1 / libaom-av1)`、品質 `--crf <0..63>`（プリセット: 高画質 `18` / 標準 `23` / 高圧縮 `28`）、速度 `--encoder-preset <fast|medium|slow>` をサポート。`ffmpeg` 未検出時はクラッシュせず、`APNG` / `GIF` / `連番PNG` へのフォールバックまたは明快なガイドを返す。
- **Rationale**:
  - 論文用のベクターSVG、軽量共有用のJPG/GIF、高画質プレゼン用のAPNG/Animated SVG、本格動画用のH.264/H.265/VP9/AV1まで、外部Cライブラリを1つもリンクせずにフルカバーできる。

## 5. 3 OS クロスプラットフォーム抽象層（`src/platform/`）と `build.zig` ポータブル化

- **Decision**:
  - OS依存コードを以下の `src/platform/` モジュール群に完全隔離する：
    - `src/platform/mmap.zig`: POSIX (`linux`, `macos`) は `std.posix.mmap`、Windows (`windows`) は `kernel32` の `CreateFileMappingW` / `MapViewOfFile` / `UnmapViewOfFile` / `GetFileSizeEx`（明示的 `extern "system"` 宣言、`@cImport` ゼロ）を使用。
    - `src/platform/paths.zig`: ホーム・ダウンロード・ドキュメント等の既定フォルダ解決。Linux上のWSL環境（`/proc/version` に `microsoft` / `WSL` を含む、または `/mnt/c/Users` が存在）では `/mnt/c/Users/<user>/Downloads` を自動検出し、ファイルピッカーの `[ダウンロード (Win)]` / `[ダウンロード]` ショートカットとして提供する。
    - `src/platform/dialog.zig`: ネイティブ開く/保存先フォルダ選択（Linux: `zenity`/`kdialog` 非同期呼び出し、Windows: PowerShell/Win32 ダイアログまたはCOM境界、macOS: `osascript` `choose file` / `choose folder`、いずれも失敗・非対応時はアプリ内のモダンクリック式ピッカーモーダルへ100%シームレスにフォールバック）。
    - `src/platform/window.zig`: ウィンドウ生成・イベントポーリング・D&D・Vulkanサーフェス生成を統一 `PlatformWindow` インターフェースへ抽象化：
      - **Linux**: XCB動的ロード + `VK_KHR_xcb_surface` + `Xdnd` v5 D&D
      - **Windows**: `user32`/`shell32` (`CreateWindowExW`, `PeekMessageW`, `DragAcceptFiles`, `WM_DROPFILES`, `DragQueryFileW`) + `vulkan-1.dll` 動的ロード + `VK_KHR_win32_surface`
      - **macOS**: Objective-C runtime (`libobjc.A.dylib`: `objc_getClass`, `sel_registerName`, `objc_msgSend`) + Cocoa/QuartzCore (`CAMetalLayer`) + `libvulkan.1.dylib` / `libMoltenVK.dylib` 動的ロード + `VK_KHR_portability_enumeration` + `VK_EXT_metal_surface`
  - **`build.zig` のポータブル化**:
    - `/usr/bin/glslangValidator` と `/usr/bin/spirv-val` の固定パスを廃止し、`b.option([]const u8, "glslang", ...)` / `b.findProgram(&.{"glslangValidator"}, &.{})` でホスト `PATH` から解決する。
    - さらに検証済み `.spv` バイナリキャッシュ（`shaders/spv/*.spv`）もリポジトリに同梱し、ホストにシェーダコンパイラがある場合は再コンパイル＋`spirv-val` 検証を実行、シェーダツール未導入の純粋クロスビルド環境でも同梱検証済み `.spv` を用いて 3 OS ビルドが確実に通るようにする。
    - `mod.linkSystemLibrary("vulkan")` / `"xcb"` のハードコードを廃止し、ランタイム動的ロード（`std.DynLib`）に統一することで、Linuxホスト上から追加Sysrootなしで `zig build -Dtarget=x86_64-windows` や `zig build -Dtarget=aarch64-macos`（`-Dlink-libc=false` または Zig 内蔵 target libc）のクロスコンパイルを100%成功させる。
- **Rationale**:
  - Zig の最大の武器である「単一開発機からの3 OSクロスコンパイル」をシステムライブラリリンク制約に邪魔されずに実現し、Constitution Principle VI を完全に達成する。

## 6. GUI 自動統合テスト＆スクリーンショット視覚検証戦略

- **Decision**:
  - `PlatformWindow` から `StudioOverlay`＋`VkContext` へ渡す入力イベントを純粋データ型 `InputEvent`（`pointer_move`, `pointer_down`, `pointer_up`, `wheel`, `file_drop`, `window_close`, `resize`）として定義する。
  - これにより X11 サーバー不要の `zig build test` 内で、ヘッドレス `VkContext`（`llvmpipe`）＋`StudioOverlay` に対して合成マウスイベント列を注入し、
    1. 非ドラッグ `pointer_move` でボタン上に乗った瞬間に `needs_redraw == true` となり、オフスクリーン描画画像の該当ボタン領域ピクセル輝度が変化すること（Hover検証）
    2. `pointer_down` で Pressed トークン色に変化すること（Pressed検証）
    3. `[開く]` クリックでモーダルが出現し、右上 `×`・`[閉じる]`・外側クリックの3パターンすべてで **追加の `pointer_move` なしに直後の1フレーム** でモーダル領域ピクセルが消去されること（Modal即閉鎖検証）
    4. `hello.vtk` 相当の `LINES` メッシュで非背景色の連続線分ピクセルが描画されること
    を自動アサートする。
  - さらに統合検証ステップで主要画面（ウェルカム画面、ダーク/ライトテーマ、`hello.vtk` 線描画、開くモーダル、書き出し設定モーダル）を PNG 出力し、エージェントが `read_file` で視覚検査するゲートを `tasks.md` に組み込む。
- **Rationale**:
  - ロジックの単体テストだけでは見逃された「イベント配線漏れ・再描画フラグ漏れ・レイアウト崩れ」を自動テストと視覚検査の二重ゲートで確実に捕捉するため。
