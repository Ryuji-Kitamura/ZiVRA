# Implementation Plan: 配布ライセンスと動画書き出しの見直し（`007-license-and-video`）

**Spec**: `specs/007-license-and-video/spec.md`

**Baseline**: コミット `2d45750` と 006 の変更

## Summary

p3 を GPL-3.0-or-later で配布し、LGPL の構成でビルドした ffmpeg（VP9・AV1 のエンコーダだけ）を同梱する。動画の既定のコーデックを MP4・MKV は AV1、WebM は VP9 にする。ffmpeg は `--ffmpeg`・`P3_FFMPEG`・同梱・PATH の順に探す。使った ffmpeg を CLI・MCP・GUI に出し、H.264・H.265 を選んだときは注意書きを出す。

## Technical Context

- 言語と版: Zig 0.17.1（憲章 I）。p3 のビルドと試験は `p3-dev` の Docker で行う。
- ffmpeg のビルド: `tools/ffmpeg/Dockerfile` のイメージ `p3-ffmpeg-build`（Ubuntu 26.04、gcc・mingw-w64・aarch64 のクロスコンパイラ・nasm・cmake・Zig 0.17.1）と `tools/ffmpeg/build.sh`。macOS 向けは `zig cc` でクロスコンパイルする。
- 固定するソース: FFmpeg 9.1（FFmpeg のリリース鍵の署名を確かめた）、libvpx 1.17.0、libaom 3.15.3、SVT-AV1 4.3.0。sha256 は `tools/ffmpeg/sources.txt`。
- 変えるファイル:
  - `src/export/ffmpeg_locator.zig`（新規）: 候補の並びを決める。
  - `src/export/video_exporter.zig`: 既定のコーデック、候補から ffmpeg を選ぶ `chooseFfmpeg`、`ExportResult.ffmpeg`。
  - `src/cli/commands.zig`・`src/main.zig`: `--ffmpeg`、環境変数の受け渡し、結果の `ffmpeg:` 行、標準エラーの注意書き。
  - `src/mcp/server.zig`: 起動時に決めた候補、応答の `ffmpeg_source`・`ffmpeg_path`・`warnings`。
  - `src/ui/studio_overlay.zig`・`src/render/vk_context.zig`: 書き出しモーダルの注意書き、書き出し完了の ffmpeg の行。
  - `LICENSE`・`README.md`・`licenses/`・`tools/package.sh`（新規）。
- 試験: `zig build test`、`tools/ffmpeg/e2e.sh`（同梱の ffmpeg を使う別の試験）、オフスクリーン PNG、5 つのクロスビルド。

## Constitution Check

- I（Zig 単一・FFI 境界ゼロ）: ffmpeg は別のプロセスとして起動し、p3 にはリンクしない。p3 のコードは Zig のまま。
- III（検証ゲート）: 状態の並行制御は変えないため、Quint のモデルは変えない。`zig build test` と Vulkan の validation を通す。
- VI（3 OS）: 5 つのターゲットで p3 と ffmpeg をビルドする。

## Design

1. 候補の並び（EXP-014）: `ffmpeg_locator.resolve` が `[]Candidate{path, source}` を返す。
   - `--ffmpeg` か `P3_FFMPEG` があれば、その 1 つだけ。
   - 無ければ、実行ファイルのフォルダの `ffmpeg`（`std.process.executableDirPathAlloc` から決める。カレントディレクトリは見ない）と、PATH で見つかった `ffmpeg` の順。どちらも無ければ、素の `ffmpeg`。
2. 選び方: `video_exporter.chooseFfmpeg` が、候補を順に `-encoders` で調べ、選んだコーデックのエンコーダを持つ最初の候補を使う。指定した候補は、エンコーダが無くてもそれだけを使う。理由は、どれかが応答すれば `encoder_unavailable`、どれも起動できなければ `ffmpeg_not_found`。
3. 表示（EXP-015）:
   - CLI: `ffmpeg: <source> <path>` の行。
   - MCP: `ffmpeg_source`・`ffmpeg_path`。
   - GUI: 書き出し完了のモーダルの左下に「ffmpeg: 同梱（<path>）」。
   - 連番PNG に切り替えたときも、試した ffmpeg を出す。
4. 注意書き（EXP-016）:
   - CLI: 標準エラーに `warning: <文面>`。
   - MCP: `warnings` の配列。
   - GUI: 書き出しモーダルのコーデックの行のすぐ下に、2 行分の欄を足して出す。CRF と速度プリセットの行は、この欄の分だけ下にずらす。欄は動画の形式のあいだ常に空けておき、コーデックを切り替えても行が動かないようにする。カードの高さは 586px にして、800x600 の窓に収める。
5. 環境変数: `main` が `std.process.Init.environ_map` を `commands.setProcessEnviron` で渡す。試験では渡さないため、`P3_FFMPEG` と PATH を読まない。
6. 配布物（PLAT-007）: `tools/package.sh <target>` が、p3、同梱の ffmpeg、`LICENSE`、`README.md`、`licenses/`（ffmpeg の configure の引数を含む）を zip（Windows）か tar.gz にまとめる。

## Risks

- macOS 向けの ffmpeg が、Apple の SDK なしの `zig cc` で作れないおそれがある。作れなければ、そこで止めて相談する（007/C2 の回答）。
  - 結果: 作れた。手を入れたのは次の 4 点。
    - `zig cc` のラッパーで、ffmpeg の configure が付ける `-Wl,-dynamic,-search_paths_first` を取り除く。
    - SVT-AV1 の `__DATE__` を、エラーではなく警告にする（`-Wno-error=date-time`）。
    - シンボルの頭の `_` を configure が見分けられるよう、`llvm-nm` を渡す。strip には、arm64 の ad-hoc 署名を作り直す `llvm-strip` を使う。
    - x86_64 では、Zig のリンカが FFmpeg 9 の実験的な swscale の x86 アセンブリ（`ops_int.o`・`ops_float.o`）で落ちるため、`--disable-unstable` を付ける。
  - macOS の実機が無いため、起動は確かめていない。依存先が `libSystem.B.dylib` だけであることと、arm64 版の ad-hoc 署名のハッシュが中身と合うことは確かめた。
- AV1 のエンコードは H.264 より遅い。既定の preset（`medium`）での書き出しの時間は、e2e の試験で見る。
- VP9・AV1 の MP4 は、古い再生環境で再生できないことがある（README に書く）。
