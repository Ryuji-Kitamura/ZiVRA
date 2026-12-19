# ZiVRA

VTK（`.vtk` / `.vtu` / `.vtp` / `.vti` / `.vts` / `.vtr`）・CSV・PVD・ZIP・TAR の科学データを読み込むツールです。読み込んだデータは 3D で表示でき、断面の計算と、画像・動画への書き出しもできます。MCP サーバーとしても使えます。仕様は `specs/current/spec.md` にあります。

## ライセンス

ZiVRA は GNU General Public License v3.0 or later（GPL-3.0-or-later）で配布します。全文は `LICENSE` にあります。

## 同梱しているもの

配布物（OS ごとの zip または tar.gz）には、次の第三者のソフトウェアが入っています。ライセンス文は `licenses/` にあります。

- Gen Interface JP（Medium）
  - ライセンス: SIL Open Font License 1.1（`licenses/GenInterfaceJP-OFL.txt`）
  - ZiVRA の実行ファイルに埋め込んでいます。
  - 入手先: https://github.com/yamatoiizuka/gen-interface-jp
- FFmpeg 9.1（`ffmpeg` / `ffmpeg.exe`。ZiVRA とは別の実行ファイルで、ZiVRA にはリンクしていません）
  - ライセンス: GNU Lesser General Public License 2.1 or later（`licenses/FFmpeg-COPYING.LGPLv2.1.txt`・`licenses/FFmpeg-LICENSE.md`）
  - 入手先: https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
- libvpx 1.17.0（FFmpeg に静的リンク。VP9 のエンコーダ）
  - ライセンス: BSD 3-Clause と特許の許諾（`licenses/libvpx-LICENSE.txt`・`licenses/libvpx-PATENTS.txt`）
  - 入手先: https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz
- libaom 3.15.3（FFmpeg に静的リンク。AV1 のエンコーダ）
  - ライセンス: BSD 2-Clause と Alliance for Open Media の特許の許諾（`licenses/libaom-LICENSE.txt`・`licenses/libaom-PATENTS.txt`）
  - 入手先: https://storage.googleapis.com/aom-releases/libaom-3.15.3.tar.gz
- SVT-AV1 4.3.0（FFmpeg に静的リンク。AV1 のエンコーダ）
  - ライセンス: BSD 3-Clause Clear と Alliance for Open Media の特許の許諾（`licenses/SVT-AV1-LICENSE.md`・`licenses/SVT-AV1-PATENTS.md`）
  - 入手先: https://gitlab.com/AOMediaCodec/SVT-AV1/-/archive/v4.3.0/SVT-AV1-v4.3.0.tar.gz
- BudouX v0.11.0 の日本語のモデル（`assets/budoux/ja.json`。GUI の折り返しで文節の切れ目を見つけるのに使います）
  - ライセンス: Apache License 2.0（`licenses/BudouX-LICENSE.txt`）。モデルの学習に使われた KNB コーパスは 3 条項 BSD（`licenses/KNBC-LICENSE.txt`）
  - ZiVRA の実行ファイルに、ビルドのときに表に直して埋め込んでいます。切れ目の計算は、BudouX の Python の `parse_boundaries` を Zig に書き直したものです。
  - 入手先: https://github.com/google/budoux/blob/v0.11.0/budoux/models/ja.json（sha256 `bbfb3a6e3bcfd4e808ce6cbd65518cfa4730d398de40692e0f7057d4d01b4dc3`）

同梱の FFmpeg は LGPL の構成でビルドしています（`--enable-gpl` と `--enable-nonfree` は使っていません）。入っているエンコーダは VP9（libvpx）と AV1（SVT-AV1・libaom）だけで、x264・x265 と、FFmpeg 自身の H.264・HEVC のデコーダとパーサーは入っていません。

### 同梱の FFmpeg の作り方と、ソースの入手

- ビルドの手順は `tools/ffmpeg/` にあります。使うソースの版と sha256 は `tools/ffmpeg/sources.txt` で固定しています。
- ビルドすると、`dist/ffmpeg/<target>/configure.txt` に FFmpeg の configure の引数が、`dist/ffmpeg/sources/` にビルドに使ったソースの tarball が出力されます。配布物を公開するときは、この 2 つも一緒に公開します。

```
docker build -t zvr-ffmpeg-build tools/ffmpeg
docker run --rm -v "$PWD":/work zvr-ffmpeg-build tools/ffmpeg/build.sh x86_64-linux
```

- 対象は `x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos` です（macOS 向けは `zig cc` でクロスコンパイルします）。
- 配布物は開発用の Docker イメージ `zvr-dev` の中で `tools/package.sh <target>` を実行して、`dist/packages/` に作ります。配布物の `licenses/FFmpeg-configure.txt` には同梱の FFmpeg の configure の引数が入っています。
- 同梱の FFmpeg を使った書き出しの試験は `tools/ffmpeg/e2e.sh` です（`zig build test` には入っていません）。

## 動画の書き出しと ffmpeg

- MP4・WebM・MKV の書き出しには ffmpeg を使います。既定のコーデックは、MP4 と MKV が AV1、WebM が VP9 です。
- ZiVRA は次の順に ffmpeg を探します。
  1. `--ffmpeg <path>`（`zvr view`・`zvr export`・`zvr mcp`・サブコマンドなしの起動）
  2. 環境変数 `ZVR_FFMPEG`
  3. ZiVRA の実行ファイルと同じフォルダの `ffmpeg`（Windows は `ffmpeg.exe`）
  4. `PATH` の `ffmpeg`
- 1 か 2 で指定したときは、その ffmpeg だけを使います。指定が無いときは、3・4 の順に探し、選んだコーデックのエンコーダを持つ ffmpeg を使います。
- Windows では、4 は `PATH` に書いたフォルダ（絶対パス）にある `ffmpeg.exe` だけを探します。作業フォルダは探しません。
  - `ffmpeg.cmd`・`ffmpeg.bat` を使うときは、`--ffmpeg` か `ZVR_FFMPEG` でパスを指定してください。
  - `--ffmpeg ffmpeg` のようにフォルダを含まない名前を指定したときは、Windows がその名前で探します。このときは作業フォルダも探されるため、フォルダを含むパスで指定してください。
- 書き出しの結果（CLI の出力、MCP の応答、GUI の書き出し完了の表示）には、使った ffmpeg が出ます。
- H.264・H.265 も選べます。同梱の ffmpeg にはこの 2 つのエンコーダが入っていないため、H.264・H.265 で書き出すときは、指定した ffmpeg か PATH にある ffmpeg を使います。どちらも特許の対象になっている形式のため、利用の条件はご自身で確かめてください。
- 使える ffmpeg が無いとき（見つからない、選んだコーデックのエンコーダが無い、書き出しの途中で失敗した）に、知らせないまま別の形式で書き出すことはありません。次のように扱います。
  - GUI: 書き出しを始める前（途中で失敗したときはその時点）に知らせ、連番PNG（`<名前>_frames`）で書き出すかを尋ねます。
  - CLI（`zvr export`）: エラーで終わります（終了コード 1）。`--ffmpeg-fallback png-seq` を付けたときだけ、連番PNG で保存します。
  - MCP（`zvr_export_media`）: エラーを返します。`ffmpeg_fallback: "png_sequence"` を付けたときだけ、連番PNG で保存します。
- 古い OS や、機能拡張を入れていない環境では、VP9・AV1 の MP4 を再生できないことがあります。
