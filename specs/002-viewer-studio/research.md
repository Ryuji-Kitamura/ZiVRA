# Phase 0 Research & Design Decisions: `002-viewer-studio`

## 1. 日本語フォント同梱と `< 0.2s` 起動時間の両立 (`Gen Interface JP`)

- **Decision**:
  - `Gen Interface JP`（SIL Open Font License 1.1）の `GenInterfaceJP-Medium.ttf`（または `Regular.ttf`、1ウェイト厳選）と `OFL.txt` を `assets/fonts/gen-interface-jp/` に配置し、`@embedFile` で単一バイナリに埋め込む。
  - TrueType (`glyf` / `loca` / `cmap` format 4 & 12 / `hmtx` / `head` / `hhea` / `maxp`) または OpenType (`CFF` が含まれる場合は TTF 版を優先選択) を純粋 Zig でパースする軽量ラスタライザ (`src/ui/ttf_rasterizer.zig`) と、オンデマンド梱包を行う Vulkan `R8_UNORM` 動的テクスチャアトラス (`src/ui/glyph_atlas.zig`, 例: `1024x1024` 棚割りパッキング) を実装する。
  - 数値表示（カラーバー目盛・タイムステップ・座標）には `Gen Interface JP` の欧文ベース（Inter）が持つ等幅数字メトリクス（または固定幅アドバンス描画オプション）を適用し、アニメーション再生中の桁ブレを防ぐ。
- **Rationale**:
  - C言語ライブラリ（FreeType / stb_truetype 等）への FFI をゼロに保ち（Constitution I）、起動時にはフォントテーブルオフセットのO(1)検証のみを行って実際に画面へ描画する数十〜百数十文字だけをオンデマンドでラスタライズするため、CLI時は `0.0ms` オーバーヘッド、GUI起動時も数ミリ秒で完了し `< 0.2s` 原則（Constitution IV）を完全に満たす。
- **Alternatives Considered**:
  - *事前焼き込み巨大ビットマップフォント*: 漢字を含む数千字を事前展開するとテクスチャ転送とバイナリサイズが肥大化し、拡大縮小時にボケるため却下。
  - *FreeType Cバインディング*: FFIゼロ・単一静的バイナリ原則に反するため却下。

## 2. 非ParaView・非ターミナル風の初心者向けモダンGUI設計

- **Decision**:
  - 複雑なツリービュー、プロパティテーブル、コマンド入力欄・パス手入力ボックスを一切持たない「フローティング・グラスカード型 2D UIオーバーレイ」を Vulkan 2D レンダーパス（角丸矩形 SDF + 動的グリフアトラス描画シェーダ `shaders/ui.vert`, `shaders/ui.frag`）で構築する。
  - 画面構成を以下の4要素に厳選する：
    1. **上部ミニマルツールバー**: `[開く]`、`[視点リセット / 正面 / 上面 / 側面]`、`[断面 ON/OFF]`、`[画像保存]`、`[動画書き出し]` のアイコン＋日本語ラベル付き角丸ボタン。
    2. **右上・右下補助ウィジェット**: 右上に **XYZ方位ギズモ**（クリックで軸視点スナップ可）、右端に **スカラー値カラーバー凡例**（物理量名 + 最大〜最小の等幅目盛）。
    3. **左サイド・ワンタッチ断面カード**（断面ON時のみ展開）: `[X] [Y] [Z]` 軸切替ピルボタンと、ドラッグしやすい大型スライダー1本＋現在位置表示。
    4. **下部タイムラインバー**（時系列データ時のみ表示、単一データ時は非表示でスッキリ保つ）: `[|<] [再生/一時停止] [>|]`、`[ループ]`、`[1x / 2x / 0.5x]`、およびステップシークバー。
  - ファイル選択は (a) ウィンドウへの **XDND (X11 Drag & Drop)** ドロップ、(b) `[開く]` ボタン押下時の OS ネイティブダイアログ (`zenity` / `kdialog` サブプロセス非同期呼び出し) またはフォールバック用の **視覚的クリック式ファイル選択モーダルカード**（マウスクリックのみでフォルダ移動・対象拡張子ファイルを選択、キーボードパス手入力不要）で完結させる。
- **Rationale**:
  - ユーザーの「ParaView風でなくてよい、初心者にわかりやすく」「ターミナル風UIは別物がよい」という要望を100%満たし、外部GUIツールキット（GTK/Qt/Dear ImGui C++）に依存せず単一バイナリで完結できる。

## 3. 一時ファイルなしの `.zip` 直接読み込みと時系列データモデル

- **Decision**:
  - Zig 標準ライブラリ (`std.zip` および `std.compress.flate`) を用いたインメモリ ZIP リーダー (`src/io/zip_source.zig`) を実装する。
  - `.zip` を `MappedFile` (`mmap`) でゼロコピーマップし、セントラルディレクトリを走査して `.vtk` / `.vtu` / `.csv` / `.pvd` エントリのみを抽出（`__MACOSX/` や隠しファイルを除外）し、自然順ソート (`step_2.vtk` < `step_10.vtk`) で `DatasetSequence` を構築する。
  - 各タイムステップは必要になった時点で対象エントリのみを `ArenaAllocator` バッファへ展開し、既存の `parseVtkLegacy` / `parseVtuXml` / `parseCsv`（元々 `[]const u8` スライス入力対応済み）へ直接渡す。
  - 防御策として、単一エントリ展開上限（デフォルト `512 MiB`、設定変更可）、圧縮率異常検知、CRC32検証、パストラバーサル文字列無視を実装し、`std.testing.fuzz` ターゲットを追加する。
- **Rationale**:
  - `/tmp` 等への一時ファイル展開をゼロにし、SSD書き込み負荷やゴミ残りを防ぎつつ、既存のスライスベース高速SIMDパーサー資産をそのまま再利用できる。

## 4. Vulkan オフスクリーン画像・動画エクスポート

- **Decision**:
  - オフスクリーン描画パイプラインを拡張し、3Dメッシュ（法線ライティング付き）＋カラーバー＋タイトル/時刻オーバーレイを任意解像度（例: `1920x1080`）でレンダリングして `vkCmdCopyImageToBuffer` でホストメモリへ読み戻す。
  - 静止画出力は純粋 Zig 実装の **PNG エンコーダ**（`zlib` 圧縮 `IDAT` チャンク生成、`src/export/png_writer.zig`）および PPM ライターを内蔵する（外部ライブラリ不要）。
  - 動画出力 (`src/export/video_exporter.zig`) は以下の3モードをサポートする：
    1. `timeseries`: 全タイムステップ（または指定範囲）を順次に描画
    2. `turntable`: カメラ方位角を $0^\circ \to 360^\circ$ まで等角回転させて描画
    3. `slice-sweep`: 指定軸のバウンディングボックス最小端から最大端まで断面をスイープ描画
  - `ffmpeg` バイナリが `PATH` に存在する場合は `ffmpeg -y -f rawvideo -pix_fmt rgba -s WxH -r FPS -i - -c:v libx264 -pix_fmt yuv420p out.mp4` へフレームバッファを直接パイプストリームし、存在しない場合は `out_frames/frame_0000.png` 連番出力へ自動フォールバックする。
- **Rationale**:
  - FFI ゼロ・単一バイナリ原則を守りつつ、ヘッドレス/ソフトウェアVulkan環境（`llvmpipe`）でも実GPU環境でも同一コードパスで高品質なPNG/MP4を生成できる。

## 5. AI操作連携 (`p3 mcp`)

- **Decision**:
  - `p3 mcp` サブコマンドで起動する MCP (Model Context Protocol) サーバー (`src/mcp/server.zig`) を純粋 Zig (`std.json`) で実装する（stdio トランスポート、改行区切り JSON-RPC 2.0）。
  - セッション内部にヘッドレス `VkContext`（最初の描画ツール呼び出し時に遅延初期化するため、統計走査のみなら `< 10ms` で応答）と `DatasetSequence` / `ViewportState` を保持する。
  - 提供ツール群：
    - `p3_load_dataset`: 単一ファイル / 連番 / `.pvd` / `.zip` を読み込み、ステップ数・バウンディングボックス・スカラー範囲を返す
    - `p3_inspect_dataset`: 現在または全タイムステップの頂点数・セル数・物理量最小/最大推移を走査して返す
    - `p3_set_camera`: 視点プリセット（`front`, `top`, `side`, `isometric`, `fit`）または `yaw_deg` / `pitch_deg` / `zoom` を設定する
    - `p3_set_slice`: 断面の有効/無効、軸（`x`, `y`, `z`）、正規化位置（`0.0`〜`1.0` または実座標）を設定する
    - `p3_set_timestep`: 対象タイムステップ番号へ移動する
    - `p3_render_snapshot`: 現在の状態をオフスクリーン描画し、MCP 標準の `image` コンテンツブロック（`mimeType: "image/png"`, Base64データ）および統計テキストとしてAIへ直接返却する（任意でファイル保存も可）
    - `p3_export_media`: 高解像度PNGまたは動画（`timeseries` / `turntable` / `slice-sweep`）を指定パスへ書き出す
- **Rationale**:
  - Claude Desktop / Cursor / Antigravity 等の任意のMCP対応AIエージェントから、`p3` 単一バイナリを登録するだけでデータの中身走査から視覚確認・動画生成まで一貫操作できる。

## 6. XCB スワップチェーンセマフォ競合 (`VUID-vkQueueSubmit-pSignalSemaphores-00067`) の解消

- **Decision**:
  - `src/render/vk_context.zig` の `runXcbWindow` において、現在単一インスタンスになっている `render_finished` セマフォを、スワップチェーンイメージ数と同じ要素数の配列 `render_finished_semaphores[swapchain_image_count]` に変更し、`vkAcquireNextImageKHR` が返した `img_index` でインデックス参照してシグナル・プレゼント待機させる。リサイズ（スワップチェーン再生成）時は `vkDeviceWaitIdle` 後にセマフォ配列も再生成する。
- **Rationale**:
  - Vulkan 検証レイヤが報告した `VUID-vkQueueSubmit-pSignalSemaphores-00067` を根本解消し、GUI モードでも `validation_errors: 0`（Constitution III）を達成するため。
