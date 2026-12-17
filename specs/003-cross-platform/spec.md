# Feature Specification: P3 Modern Design System, Full VTK, Multi-Format Media Export & Cross-Platform Native Support (`003-cross-platform`)

**Feature Branch**: `003-cross-platform`

**Created**: 2026-12-09

**Status**: Implemented

**Input**: User description: "デザインシステム導入（セマンティックトークン・State Layer触覚フィードバック・ベクターアイコン・ダーク/ライトテーマ・モーダル即閉鎖・ホバー追従修正）、線分描画＆表現モード切替（自動/面/線/点・粒子）＆表示設定カード（背景色・粒子サイズ・線幅）、全主要VTK形式（Legacy ASCII/Binary 5種＋XML VTU/VTP/VTI/VTS/VTR/PVD）・CELL_DATA・複数スカラー変数切替・時間変数（TimeValue/任意列）選択、保存先指定＆多彩な静止画（PNG圧縮度/JPG品質/PPM/SVG）・動画/アニメーション（APNG/Animated GIF/CSS Animated SVG/連番PNG、およびffmpeg H.264/H.265/VP9/AV1＋CRF品質/速度制御）出力、WSLgダウンロードショートカット、3 OS（Windows/macOS/Linux）ネイティブ抽象層＆クロスビルド対応、ならびにGUIイベント→再描画自動統合テスト＆UIスクリーンショット視覚検証（合意済み全20項目統合）。"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - デザインシステム準拠の触覚的モダン日本語GUIと即時応答操作 (Priority: P1)

初めてまたは日常的にP3を使うユーザーが、モダンなデザインシステム（Material Design / Apple HIG / デジタル庁デザインシステム / SmartHR / Carbon 等の体系的原則を参照）で統一された美しい日本語UI（`Gen Interface JP`＋ベクターアイコン＋ダーク/ライトテーマ）を操作する際、マウスを重ねればボタンやリスト行が即座にハイライトされ、クリックすれば押下感（State Layer）が明確に伝わり、モーダルの `×` ボタンや外側クリックでドラッグ操作なしに1フレームで即座にウィンドウが閉じ、WSLg環境でもワンクリックでWindows側の「ダウンロード」フォルダにアクセスできる。

**Why this priority**: 実機GUI試験で判明した「ボタンを押した感がない」「ホバーが効かない」「モーダルが少しドラッグしないと消えない」「WSLgでWindowsファイルを開きにくい」というUX上の直接的な不満を解消し、すべての機能操作の土台となるため。

**Independent Test**: GUIおよび自動イベント注入テストで、ホバー移動・ボタン押下・モーダル開閉（`[閉じる]` / 右上 `×` / カード外クリック）・ダーク/ライトテーマ切替・WSLgダウンロードショートカット遷移を実行し、すべて追加ドラッグなしで1フレーム以内に画面へ反映され、オフスクリーン出力画像のピクセル差分および視覚スクリーンショット検査で検証できる。

**Acceptance Scenarios**:

1. **Given** GUIが表示されている状態, **When** ユーザーがドラッグせずにマウスカーソルをボタン・ピル・スライダー・ファイル行の上へ移動・押下・解放する, **Then** `Default → Hover → Pressed → Active / Disabled` の視覚状態（State Layer・1pxヘアライン境界・ソフトドロップシャドウ）が即座に再描画される。
2. **Given** 「ファイルを開く」または「書き出し設定」モーダルが開いている状態, **When** ユーザーが右上 `×` ボタン、`[閉じる]` ボタン、またはモーダル外側の背景領域をクリックする, **Then** マウスをドラッグすることなくそのクリック直後のフレームでモーダルが完全に消去される。
3. **Given** ユーザーがダークテーマまたはライトテーマを切り替えた状態, **When** 画面全体（ツールバー、カード、モーダル、カラーバー目盛、3D背景連動プリセット）を確認する, **Then** セマンティックデザイントークン（Surface階層・Text階層・Accent・8pxグリッド余白・角丸スケール）が一貫して適用され、文字とアイコンの視認性（コントラスト）が維持される。
4. **Given** WSLg（Linux on Windows）環境でアプリ内ファイルピッカーを開いた状態, **When** ショートカットバーの `[ダウンロード]` をクリックする, **Then** Linux側の `~/Downloads` だけでなくWindows側の `/mnt/c/Users/<user>/Downloads` も自動検出されてワンクリックで一覧表示され、ターミナル風のパス手入力なしで目的のファイルを開ける。

---

### User Story 2 - 線分描画・表現モード切替（面/線/点・粒子）と表示カスタマイズ (Priority: P1)

ユーザーが `hello.vtk` のようなポリライン（線分のみ・三角形ゼロ）データ、点群（粒子）データ、あるいは3Dメッシュデータを読み込んだ際、データ構造に応じて線や面が確実に可視化されるとともに、ワンクリックで「自動 / 面（サーフェス） / 線（ワイヤーフレーム・ライン） / 点・粒子」の表示表現を切り替え、背景色や粒子の大きさ・線の見やすさをリアルタイムに調整できる。

**Why this priority**: `hello.vtk`（`POLYDATA` `LINES`）が表示されない問題を根本解決し、科学可視化ビューアとして不可欠な「粒子で見るか、線で見るか、面で見るか」「背景色や点サイズを変える」基本表現力を完成させるため。

**Independent Test**: `LINES` のみを持つ `.vtk`（`hello.vtk` 相当）および3Dメッシュを読み込み、`Auto / Surface / Wireframe(Lines) / Points(Particles)` の4表現モード切替、背景色プリセット変更、粒子サイズ変更をGUI・CLI・MCPそれぞれから実行し、非空の線分・面・粒子ピクセルが描画され `validation_errors: 0` であることで単独検証できる。

**Acceptance Scenarios**:

1. **Given** 三角形セルを1つも含まず `LINES` または `POLY_LINE` セルのみを持つ `.vtk` / `.vtp` データ（例: `hello.vtk`）を読み込んだ状態, **When** デフォルトの `Auto（自動）` モードで表示する, **Then** 微小な頂点だけでなく接続された線分ジオメトリとして鮮明に描画される。
2. **Given** 任意の3Dメッシュが読み込まれた状態, **When** ユーザーが表現モードを `自動 (Auto)` / `面 (Surface)` / `線 (Wireframe/Lines)` / `点・粒子 (Points)` の間で切り替える, **Then** 同一データから面・エッジ線分・頂点粒子が即座に切り替わって表示される。
3. **Given** 表示設定カード（またはCLIオプション / MCPツール）を操作する状態, **When** 背景色プリセット（ダーク / ライト / 純黒 / 純白 等）および粒子サイズスライダー（例: `1px〜24px`）・線幅設定を変更する, **Then** 3Dビューポートと書き出し画像・動画の双方に即座に反映され、背景明度に応じてカラーバーやラベルの可読性も保たれる。

---

### User Story 3 - 全主要VTK形式・CELL_DATA・複数スカラー変数・時間変数の自在な選択 (Priority: P2)

ユーザーが現場で使われる多様なVTKファイル（Legacy ASCII/Binary の5データセット種別すべて、および XML VTK の `.vtu` / `.vtp` / `.vti` / `.vts` / `.vtr` / `.pvd`）を変換の手間なく直接開け、`POINT_DATA` だけでなく `CELL_DATA` や複数の物理量（温度・圧力・流速大きさ等）を切り替えて色付けでき、時系列データでは「どの変数を時間とみなすか」（`TimeValue` / CSV任意列 / ステップ番号）を確認・変更できる。

**Why this priority**: 「VTKって色々種類があるけどどれに対応しているの？」「時系列データの場合どの変数を時間変数だと思うようにしているの？変更できないの？」というユーザーの疑問と実用上のデータ互換性ギャップを全面解消するため。

**Independent Test**: Legacy（ASCII / Big-Endian Binary）の `POLYDATA`, `UNSTRUCTURED_GRID`, `STRUCTURED_POINTS`, `STRUCTURED_GRID`, `RECTILINEAR_GRID` と XML の `.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`, `.pvd` の全形式サンプルをパース・描画し、`POINT_DATA` / `CELL_DATA` の複数スカラー切替と時間変数ソース切替がGUI・CLI・MCPで一致動作し、全パーサが各5,000回以上のファジングに無停止で通過することで単独検証できる。

**Acceptance Scenarios**:

1. **Given** Legacy `.vtk`（ASCII および Big-Endian BINARY の `POLYDATA` / `UNSTRUCTURED_GRID` / `STRUCTURED_POINTS` / `STRUCTURED_GRID` / `RECTILINEAR_GRID`）または XML VTK（`.vtu` / `.vtp` / `.vti` / `.vts` / `.vtr` / `.pvd`）ファイルがある状態, **When** P3で読み込む, **Then** いずれも正しい頂点座標・セル接続・スカラー配列として高速に構築され、3D表示・断面スライス・エクスポートできる。
2. **Given** 複数の名前付きスカラー配列（`POINT_DATA` および `CELL_DATA`、例: `temperature`, `pressure`, `cell_id`）を持つデータセットを読み込んだ状態, **When** GUIの変数セレクタ（またはCLI `--scalar` / MCP `p3_set_display`）で表示変数を切り替える, **Then** 選択した点スカラーまたはセルスカラーで即座に再カラーマッピングされ、カラーバーの変数名と最小値・最大値が更新される。
3. **Given** VTK `FieldData` の `TimeValue`、`.pvd` の `timestep`、または複数数値列（`t`, `time`, `step`, 任意列）を含むCSV/時系列データがある状態, **When** 時間変数情報を確認または別の時間ソース（`TimeValue` / CSV指定列 / ファイル連番インデックス）へ切り替える, **Then** 現在認識している時間変数名と時刻値が明示表示され、選択した時間軸に基づいてタイムライン順序・時刻表示が更新される。

---

### User Story 4 - 保存先指定と多彩な静止画・アニメーション/動画フォーマット＆圧縮・コーデック制御 (Priority: P2)

ユーザーが解析結果を書き出す際、どこに保存されるか迷うことなくGUIで出力フォルダとファイル形式を選べ、完了時に保存先フルパスを明確に確認でき、用途に応じて静止画（PNG圧縮レベル調整 / JPG品質調整 / PPM / ベクター＆ハイブリッドSVG）から、外部ツール不要のアニメーション（APNG / Animated GIF / JavaScript不要のCSS Animated SVG / 連番PNG）、さらに `ffmpeg` 連携の高圧縮動画（MP4 / WebM / MKV × H.264 / H.265 / VP9 / AV1 × CRF品質・速度プリセット）まで自在に出力できる。

**Why this priority**: 「どこに保存されているかわからない」「ファイル形式やコーデック・圧縮レベルを調節したい」「SVG / JPG / APNG / GIF / SVGアニメーションも出力したい」というエクスポート体験の核となる要望をすべて満たすため。

**Independent Test**: ヘッドレスCLI・GUI書き出しモーダル・MCPから、任意の出力先ディレクトリへの `PNG`（圧縮度4段階）・`JPG`（品質指定）・`PPM`・`SVG`（ベクター投影およびラスタ＋ベクター凡例ハイブリッド）・`APNG`・`GIF`・`Animated SVG`（CSS `@keyframes`）・連番PNG、および `ffmpeg` コマンドライン構築/パイプ出力（不在時の明確なフォールバック通知含む）を実行し、すべての出力ファイルが有効なフォーマットヘッダ・フレーム構造を持つことで単独検証できる。

**Acceptance Scenarios**:

1. **Given** GUIで `[書き出し]` ボタンをクリックした状態, **When** 書き出し設定モーダルで保存先フォルダ（前回選択フォルダを記憶）を選択して実行する, **Then** 指定フォルダへファイルが出力され、画面上の完了トースト/カードに保存されたフルパスが明瞭に表示される。
2. **Given** 静止画エクスポートを実行する状態, **When** フォーマットとして `PNG`（圧縮レベル: `無圧縮(store)` / `高速(fast)` / `標準(default)` / `高圧縮(best)`）、`JPG`（品質 `1〜100`）、`PPM`、または `SVG` を指定する, **Then** 外部Cライブラリ依存ゼロの純粋内蔵エンコーダによって指定パラメータ通りの有効な画像ファイルが出力される（`SVG` は線分・断面・軽量メッシュでは2D投影ベクター `<line>`/`<polygon>`＋ベクター文字/カラーバー、大規模メッシュでは高精細ラスタ `<image>`＋ベクター文字/カラーバーへ安全に構成される）。
3. **Given** `ffmpeg` がインストールされていない環境でアニメーション書き出しを実行する状態, **When** 内蔵アニメーション形式として `APNG`、`Animated GIF`、`Animated SVG`（JavaScript不使用のCSS `@keyframes` フレーム切替、巨大要素数時の安全上限ガード付き）、または `連番PNG` を選択する, **Then** 外部ツール一切不要・単一バイナリのみでブラウザやスライドにそのまま貼れるアニメーションファイルが生成される。
4. **Given** 動画コンテナ形式（`MP4` / `WebM` / `MKV`）とコーデック（`H.264` / `H.265` / `VP9` / `AV1`）、品質（CRFスライダーまたは高画質18 / 標準23 / 軽量28プリセット）、エンコード速度（`fast` / `medium` / `slow`）を指定した状態, **When** 書き出しを実行する, **Then** `ffmpeg` 存在時は該当コーデック・CRF・速度引数でパイプエンコードされ、不在時はクラッシュせず内蔵アニメーション形式（APNG / GIF / 連番PNG）への切替案内または安全フォールバックが行われる。

---

### User Story 5 - Windows / macOS / Linux 3 OS ネイティブ動作とクロスビルド保証 (Priority: P3)

ユーザーおよび開発者が、Linux (x86_64 / aarch64)・Windows (x86_64)・macOS (Apple Silicon / x86_64) のいずれの環境でも、OS固有パスのハードコードに阻まれることなく `zig build` でビルドでき、OSネイティブのメモリマップI/O・ウィンドウ・Vulkanサーフェス・ファイルダイアログ・ドラッグ＆ドロップを通じて同一のモダン日本語3Dビューア・CLI・MCP機能を利用できる。

**Why this priority**: Constitution Principle VI（クロスプラットフォーム第一級サポート）を満たし、WSLg越しだけでなくWindowsネイティブ（Explorerからの直接ドラッグ＆ドロップ対応）やmacOS環境でも単一コードベースで動作させるため。

**Independent Test**: `build.zig` から `/usr/bin/...` 固定パスが完全に排除された状態で、`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos` の全ターゲット向けクロスビルドが成功し、コアパーサ・UI・エクスポータ・MCPがOS依存層（`src/platform/`）から完全に分離されていることで単独検証できる。

**Acceptance Scenarios**:

1. **Given** リポジトリのソースコードがある状態, **When** `x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos` をターゲットにクロスコンパイルを実行する, **Then** シェーダツールパスのハードコードエラーやPOSIX専用API漏れを起こすことなく全3 OSターゲットのコンパイルが通過する。
2. **Given** OS抽象層（`src/platform/`）を介した実行構成, **When** 各OS向けのファイルマッピング（POSIX `mmap` / Win32 `CreateFileMappingW`+`MapViewOfFile`）、ウィンドウ＆サーフェス（Linux XCB / Windows Win32 `VK_KHR_win32_surface` / macOS Cocoa+MoltenVK `VK_EXT_metal_surface`+`VK_KHR_portability_enumeration`）、D&D（`Xdnd` / `WM_DROPFILES` / macOSドロップ）、ネイティブファイルダイアログ境界を呼び出す, **Then** パーサ・SIMD・SoA・断面計算・TTF/UIレイアウト・画像/アニメ書き出し・MCPの各モジュールが1行のOS分岐も持たずに共通動作する。

---

### Edge Cases

- **三角形0・線分のみ / 点のみデータセット**: `hello.vtk` のように `LINES` のみで面法線が存在しないデータでも、ゼロ除算や黒潰れを起こさず、非ライティング（またはライン専用シェーディング）で設定色/スカラー色により明瞭に描画される。
- **SVG / Animated SVG の巨大メッシュ出力**: 数十万ポリゴン以上のメッシュを純粋ベクター `<polygon>` として全フレームSVG化すると数百MBになりブラウザがフリーズするため、プリミティブ数上限閾値（設定可能、既定例: 単フレーム `25,000` 要素 / アニメ総計 `100,000` 要素）を超えた場合は自動的に「オフスクリーンラスタ `<image>` 埋め込み＋ベクターカラーバー/文字 `<text>` ハイブリッドSVG」へ切り替えるか警告付きで安全に出力する。
- **出力先書き込み権限エラー・ディスク不足**: 指定された保存先ディレクトリが存在しない・書き込み権限がない場合はクラッシュせず、日本語で具体的なエラー理由をUIトーストおよびCLI/MCPエラーとして返し、再選択を可能にする。
- **`CELL_DATA` と `POINT_DATA` に同名スカラーが存在する場合**: 変数識別子にスコープ（例: `point:pressure` / `cell:pressure`、UI上は `pressure (点)` / `pressure (セル)` バッジ表示）を持たせ、曖昧さなく選択・色付けできる。
- **Big-Endian Binary Legacy VTK のアライメント・破損データ**: Legacy Binary `.vtk` のビッグエンディアン数値列や改行混在、不正な要素数宣言に対して、境界チェック付きエンディアン変換を行い、破損入力でも絶対にパニックやバッファオーバーリードを起こさない。
- **クロスコンパイル時のホストシェーダツール有無**: ターゲットOS向けクロスビルド時にホスト上の `PATH` または `-Dglslang` / `-Dspirv-val` オプションからツールを解決し、絶対パス `/usr/bin/...` に依存しない。

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001 (体系的デザインシステム導入)**: GUIはセマンティックデザイントークン（Surface背景階層、Textコントラスト階層、AccentおよびSemanticステータス色、8px基準グリッドスペーシング、角丸半径スケール）で一元定義されなければならない（MUST）。
- **FR-002 (State Layer による触覚的UIフィードバック)**: すべてのボタン、ピル、スライダー、リスト行、閉じるアイコンは `Default / Hover / Pressed / Active / Disabled` の5状態を視覚的に区別して描画し、クリック感と選択中状態を一目で判別できなければならない（MUST）。
- **FR-003 (視覚ポリッシュ・ベクターアイコン・ダーク/ライトテーマ)**: カードUIは1pxヘアラインボーダー、SDFソフトドロップシャドウ、純粋ベクター描画アイコン＋`Gen Interface JP` 日本語ラベルを備え、ダークテーマとライトテーマを連動切替できなければならない（MUST）。
- **FR-004 (モーダル即時クローズとホバー追従)**: モーダルの右上 `×` ボタン、`[閉じる]` ボタン、およびカード外側クリック時はその場で `needs_redraw` を発火して追加ドラッグなしに次フレームでモーダルを消去しなければならず（MUST）、非ドラッグ中のポインタイベントでもホバー状態を追跡・再描画しなければならない（MUST）。
- **FR-005 (線分パイプラインと表現モード切替)**: `VK_PRIMITIVE_TOPOLOGY_LINE_LIST` パイプラインとセル線分抽出を実装して `LINES` / `POLY_LINE` データ（`hello.vtk` 等）を正確に線描画し、GUI・CLI・MCPのすべてで `Auto（自動）` / `Surface（面）` / `Wireframe/Lines（線）` / `Points/Particles（点・粒子）` の4表現モードを切り替えられなければならない（MUST）。
- **FR-006 (表示設定カード)**: 背景色プリセット（ダーク / ライト / ブラック / ホワイト等）、点・粒子サイズ（ピクセル径スライダー）、および線幅（対応デバイス時またはシェーダ表現）をGUIカード・CLI・MCPから変更できなければならない（MUST）。
- **FR-007 (保存先フォルダ選択・記憶・フルパス通知)**: GUI書き出し時にクリック操作で保存先フォルダを選択・前回フォルダを記憶でき、書き出し完了時に出力ファイルのフルパスを画面上に明示表示しなければならない（MUST）。
- **FR-008 (多彩な静止画形式と圧縮・品質制御)**: 外部Cライブラリ依存ゼロの純粋Zig実装により、`PNG`（圧縮レベル `store / fast / default / best`）、`JPG`（ベースラインJPEG、品質 `1..100`）、`PPM`（Binary P6）、および `SVG`（線分・軽量ポリゴンの2D投影ベクター出力＋大規模メッシュ向けラスタ `<image>` & ベクター凡例ハイブリッド出力）を書き出せなければならない（MUST）。
- **FR-009 (多彩なアニメーション・動画形式とコーデック制御)**:
  - 外部ツール不要の純粋Zig内蔵アニメーション出力として、`APNG`（`acTL`/`fcTL`/`fdAT`）、`Animated GIF`（256色量子化＋LZW＋ループ）、`Animated SVG`（JavaScript不使用のCSS `@keyframes` フレーム表示切替＋要素数上限ガード）、`連番PNG` をサポートしなければならない（MUST）。
  - `ffmpeg` パイプ連携出力として、コンテナ `MP4 / WebM / MKV`、コーデック `H.264 / H.265 / VP9 / AV1`、品質（CRF値指定またはプリセット `18 / 23 / 28`）、速度プリセット（`fast / medium / slow`）を選択可能とし、`ffmpeg` 不在時は明確な案内または内蔵形式への安全フォールバックを行わなければならない（MUST）。
- **FR-010 (WSLg対応ファイルピッカーショートカット)**: アプリ内ファイルピッカーにショートカットバーを設け、WSL環境ではWindows側のダウンロードフォルダ（`/mnt/c/Users/<user>/Downloads`）を自動検出して `[ダウンロード]` ワンクリックで移動できなければならない（MUST）。
- **FR-011 (全主要VTKフォーマット完全対応)**:
  - Legacy `.vtk`（ASCII および Big-Endian BINARY 双方）において、`POLYDATA`, `UNSTRUCTURED_GRID`, `STRUCTURED_POINTS`, `STRUCTURED_GRID`, `RECTILINEAR_GRID` の全5データセット種別を読み込めなければならない（MUST）。
  - XML VTK において、既存の `.vtu` (`UnstructuredGrid`)・`.pvd` に加え、`.vtp` (`PolyData`), `.vti` (`ImageData`), `.vts` (`StructuredGrid`), `.vtr` (`RectilinearGrid`)（Inline / Appended Raw / Base64 / Zlib / LZ4 圧縮含む）を読み込めなければならない（MUST）。
- **FR-012 (CELL_DATA対応と複数スカラー変数切替)**: `POINT_DATA` と `CELL_DATA` の双方から複数の名前付きスカラー配列（およびベクトルの大きさ自動導出または先頭成分）を保持し、GUI・CLI・MCPからアクティブな色付けスカラー変数を動的に切り替えられなければならない（MUST）。
- **FR-013 (時間変数の認識明示と選択切替)**: VTK `FieldData` 内の `TimeValue`（または `TIME`）、`.pvd` の `timestep`、CSV内の時刻候補列（`time`, `t`, `step` 等またはユーザー指定列）、およびファイル連番インデックスを時間変数候補として認識し、現在使用中の時間変数名を明示するとともにGUI・CLI・MCPから時間変数ソースを変更できなければならない（MUST）。
- **FR-014 (3 OS クロスプラットフォーム抽象層)**: メモリマップファイルI/O、ウィンドウ生成・ポインタ入力・Vulkanサーフェス生成、ネイティブファイル開く/保存ダイアログ、およびドラッグ＆ドロップを薄いOS抽象層（`src/platform/`）に隔離し、Linux (XCB) / Windows (Win32) / macOS (Cocoa + MoltenVK `VK_EXT_metal_surface` + `VK_KHR_portability_enumeration`) の3 OSアーキテクチャを備え、コア層を100% OS非依存に保たなければならない（MUST）。
- **FR-015 (ポータブルビルドと3 OSクロスビルドゲート)**: `build.zig` から `/usr/bin/glslangValidator` や `/usr/bin/spirv-val` 等のOS固定ハードコードパスを全廃し、`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos` のクロスコンパイルがすべて通過しなければならない（MUST）。
- **FR-016 (GUIイベント→再描画自動統合テストと視覚スクリーンショット検証)**: `zig build test` 内に合成ポインタイベント（移動・押下・解放・モーダル閉鎖）から `needs_redraw` 発火およびオフスクリーン描画ピクセル差分までを一貫検証する自動GUI統合テストを組み込み、さらに主要UI状態のオフスクリーンPNGスクリーンショットを生成して視覚検査できなければならない（MUST）。
- **FR-017 (Constitution品質ゲートの維持)**: 既存のQuint形式検証、新規・拡張パーサ群に対する各5,000回以上の `std.testing.fuzz`、`spirv-val`、`VK_LAYER_KHRONOS_validation` エラー `0` 件、およびコールドスタート `< 0.2s` をすべて維持しなければならない（MUST）。

### Key Entities

- **DesignTokens & ThemePalette（デザイントークン＆テーマ）**: ダーク/ライト両テーマのSurface階層色、Text階層色、Accent/Semantic色、State Layer不透明度（Hover/Pressed/Active/Disabled）、8pxスペーシング、角丸半径、影パラメータを保持するUI設計定数体系。
- **DisplayConfig（表示設定モデル）**: 表現モード（`auto | surface | wireframe | points`）、テーマ（`dark | light`）、背景色プリセット/RGBA、粒子サイズ（px）、線幅（px）、アクティブスカラー選択（`point:<name>` / `cell:<name>`）を保持するビューポート表示状態。
- **ScalarFieldCatalog（スカラー属性カタログ）**: メッシュ内の `POINT_DATA` および `CELL_DATA` に属する全名前付きスカラー配列のリスト、値範囲（min/max）、所属ドメイン（頂点/セル）を管理する構造。
- **TimeAxisDescriptor（時間軸記述子）**: 利用可能な時間変数候補（`field_time_value`, `pvd_timestep`, `csv_column:<name>`, `sequence_index`）と現在選択中の時間変数ソースおよび各ステップの解決済み時刻値列を保持する構造。
- **MediaExportOptions（拡張メディア書き出し設定）**: 保存先ディレクトリ/ファイルパス、静止画・動画フォーマット種別（`png | jpg | ppm | svg | apng | gif | animated_svg | png_sequence | mp4 | webm | mkv`）、PNG圧縮レベル、JPEG品質、SVGベクター上限閾値、動画コーデック（`h264 | h265 | vp9 | av1`）、CRF品質値、エンコード速度プリセットを保持する書き出し仕様。
- **PlatformBackend（OS抽象バックエンド）**: Linux / Windows / macOS それぞれのメモリマップファイル、ウィンドウイベント＆Vulkanサーフェス、D&D、ネイティブダイアログ・特殊フォルダ（Downloads等）検出を統一インターフェースで提供するプラットフォーム境界。

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001 (UI即応性と視覚品質)**: 合成GUIイベント統合テストにおいて、ホバー状態変化・ボタン押下・モーダル閉鎖（`×` / `[閉じる]` / 外側クリック）のすべてが追加ドラッグなしで **1イベントサイクル（1フレーム）以内** に `needs_redraw = true` と期待通りのピクセル変化を生じ、ダーク/ライト両テーマおよび `hello.vtk` 表示を含む視覚スクリーンショット検査を100%通過する。
- **SC-002 (全主要VTK＆表現モード網羅性)**: Legacy VTK 5種（ASCII & Binary）＋ XML VTK 6種（`.vtu/.vtp/.vti/.vts/.vtr/.pvd`）の全テストフィクスチャ（`hello.vtk` の線分データ、`CELL_DATA`・複数スカラー・`TimeValue` 付きデータを含む）が100%正常に読み込まれ、`Auto / Surface / Wireframe / Points` の全4モードで `validation_errors: 0` で描画される。
- **SC-003 (全11出力フォーマットの有効性)**: 単一バイナリ内蔵エンコーダのみで `PNG`（圧縮4段階サイズ差検証）・`JPG`・`PPM`・`SVG`・`APNG`・`GIF`・`Animated SVG`・`連番PNG` の8形式すべてが仕様準拠の有効ファイルとして出力され、さらに `ffmpeg` パイプ連携で `MP4 / WebM / MKV`（`H.264 / H.265 / VP9 / AV1` + CRF/preset）のコマンド構築・パイプ出力（および不在時フォールバック）が100%検証通過する。
- **SC-004 (3 OS クロスビルド完遂)**: ハードコードツールパスゼロの `build.zig` により、`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos` の全5ターゲットでコンパイルエラー `0` 件を達成する。
- **SC-005 (形式検証・ファジング・起動性能ゲート)**: 更新されたQuint形式仕様モデルが `No violation found` で検証通過し、拡張された全VTK/XML/CSV/ZIP/TTF/MCPパーサ群が各 **5,000回以上** のファジングでクラッシュ・リーク `0` 件、かつ10万点データのCLIコールドスタート走査が引き続き **0.2秒以内** に完了する。

## Assumptions

- `JPG` 出力はFFIゼロ原則（Constitution Principle I）を守るため、標準ベースラインDCT＋ハフマン符号化による純粋Zig JPEGエンコーダとして内蔵する。
- `APNG`・`Animated GIF`・`Animated SVG`（CSS `@keyframes` 方式、`<script>` タグ不使用）もすべて純粋Zigで内蔵し、`ffmpeg` が存在しない環境でも単一ファイルのアニメーション書き出しを完結できるようにする。
- macOS の Vulkan 実行時は MoltenVK（`libvulkan.1.dylib` / `libMoltenVK.dylib`）の動的ロードと `VK_KHR_portability_enumeration` / `VK_EXT_metal_surface` を使用し、クロスコンパイル時には外部macOS SDKヘッダなしでコンパイル可能な明示的ABI定義（Objective-C runtime `objc_msgSend` および Win32 API `extern "system"` 宣言）を `src/platform/` 内に閉じ込める。
