# Feature Specification: 配布ライセンスと動画書き出しの見直し（`007-license-and-video`）

**Feature Branch**: `007-license-and-video`（ブランチは作らず master で進める）

**Created**: 2026-12-12

**Status**: Draft

**Baseline**: `specs/current/spec.md`（006 の差分を反映したもの）

**Input**: 利用者の変更仕様（案）「配布ライセンスと動画書き出しの見直し」（2026-12-12）と、未決事項への回答（同日）。

- C1: GPL-3.0-or-later
- C2: ffmpeg はこのリポジトリでビルドする。macOS 向けが作れないときは、そこで相談する。
- C4: ffmpeg の場所は、CLI のオプションと環境変数の両方で指定できるようにする。使った ffmpeg を書き出しの結果に出す。
- C5: H.264・H.265 は選べるまま残し、注意書きを出す。
- インストーラーは範囲外。

この文書は、現行仕様（`specs/current/spec.md`）に対する差分だけを書く。差分に書かない要件は、現行仕様のまま変わらない。この文書は法律の助言ではない。

---

## User Scenarios & Testing *(mandatory)*

### User Story 1 — ffmpeg を別に入れなくても動画を書き出せる（Priority: P1）

利用者は、配布された p3 のフォルダを展開するだけで、ffmpeg を別にインストールしなくても、MP4・WebM・MKV を書き出したい。

**Why this priority**: 今は ffmpeg が無いと連番PNG に切り替わり、動画を作るには利用者が ffmpeg を探して入れる必要があるため。

**Independent Test**: PATH に ffmpeg が無い環境で、配布物（p3 と同梱の ffmpeg）だけを使って、MP4（AV1）・WebM（VP9）・MKV（AV1）を書き出し、別の ffprobe でコーデックとフレーム数を確かめる。

**Acceptance Scenarios**:

1. **Given** PATH に ffmpeg が無く、p3 の実行ファイルと同じフォルダに同梱の ffmpeg がある, **When** `p3 export model.vtu -o out.mp4 --mode turntable --frames 30` を実行する, **Then** 同梱の ffmpeg で AV1 の MP4 が書き出され、結果に「同梱」の ffmpeg とそのパスが出る。
2. **Given** 同じ環境, **When** `--format webm` と `--format mkv` で書き出す, **Then** WebM は VP9、MKV は AV1 で書き出される。
3. **Given** 同じ環境, **When** `--codec av1 --crf 30 --encoder-preset slow` を指定する, **Then** 指定の CRF と速度の引数が AV1 のエンコーダに渡される。

### User Story 2 — どの ffmpeg を使うかを決められ、使ったものが分かる（Priority: P1）

利用者は、自分で用意した ffmpeg を使いたいときに場所を指定でき、書き出しのあとで、どの ffmpeg が使われたかを知りたい。

**Why this priority**: 同梱の ffmpeg と利用者の ffmpeg が混ざると、どちらで書いたかが分からなくなるため。

**Independent Test**: 偽の ffmpeg（`-encoders` の出力と終了コードだけを返すスクリプト）を、指定・環境変数・同梱・PATH の各場所に置き、選ばれる順番と結果の表示を確かめる。

**Acceptance Scenarios**:

1. **Given** `--ffmpeg /opt/ff/ffmpeg` と環境変数 `P3_FFMPEG=/usr/local/bin/ffmpeg` の両方を指定した, **When** 動画を書き出す, **Then** `/opt/ff/ffmpeg` が使われ、結果に「指定（--ffmpeg）」とそのパスが出る。
2. **Given** `P3_FFMPEG` だけを指定した, **When** 動画を書き出す, **Then** その ffmpeg が使われ、結果に「指定（P3_FFMPEG）」とそのパスが出る。
3. **Given** 指定した ffmpeg に、選んだコーデックのエンコーダが無い, **When** 動画を書き出す, **Then** ほかの場所の ffmpeg は使わず、今と同じ「エンコーダが無い」ときの扱い（連番PNG への切り替え、または案内）になり、結果に指定した ffmpeg のパスが出る。

### User Story 3 — H.264・H.265 は選べるが、注意が分かる（Priority: P2）

利用者は、H.264・H.265 も選べるようにしておきたい。ただし、同梱の ffmpeg に入っていないこと、特許の対象になっている形式であることを、選んだときに知りたい。

**Why this priority**: 同梱物から H.264・H.265 を外しても、利用者の ffmpeg で書き出す道は残すため。

**Independent Test**: H.264 を選んだときに、GUI・CLI・MCP のそれぞれで注意書きが出ること、同梱の ffmpeg に無ければ PATH の ffmpeg が使われること、どちらにも無ければ連番PNG に切り替わることを確かめる。

**Acceptance Scenarios**:

1. **Given** 同梱の ffmpeg（H.264 なし）と、PATH に H.264 を持つ ffmpeg がある, **When** `--codec h264` で MP4 を書き出す, **Then** PATH の ffmpeg で書き出され、結果に「PATH」とそのパスが出て、標準エラーに注意書きが出る。
2. **Given** どの ffmpeg にも H.264 が無い, **When** `--codec h264` で書き出す, **Then** 今と同じく連番PNG に切り替わり（EXP-AC05 の扱い）、注意書きと切り替えの理由が出る。
3. **Given** GUI の書き出しモーダルを開いている, **When** コーデックで H.264 か H.265 を選ぶ, **Then** コーデックの選択肢の下に注意書きが出る。VP9・AV1 を選ぶと消える。

### User Story 4 — ライセンスと同梱物が分かる（Priority: P2）

利用者と再配布する人は、p3 のライセンスと、同梱している第三者のソフトウェアのライセンス・ソースの入手先を、配布物の中で確かめたい。

**Independent Test**: リポジトリの直下に `LICENSE`（GPL-3.0）があり、`licenses/` に同梱物のライセンス文がそろい、`README.md` に同梱物の一覧と入手先があることを確かめる。配布物の zip（tar.gz）に、同じものが入っていることを確かめる。

**Acceptance Scenarios**:

1. **Given** リポジトリ, **When** 直下を見る, **Then** GPL-3.0 の全文の `LICENSE` と、ライセンスを「GPL-3.0-or-later」と示す `README.md` がある。
2. **Given** 配布物, **When** `licenses/` を見る, **Then** Gen Interface JP（OFL 1.1）、FFmpeg（LGPL 2.1 以降）、libvpx（BSD）、libaom（BSD と AOM の PATENTS）、SVT-AV1（BSD-3-Clause-Clear と AOM の PATENTS）のライセンス文がある。

### Edge Cases

- 指定した ffmpeg（`--ffmpeg` / `P3_FFMPEG`）のパスに実行ファイルが無い、または起動できないときは、ほかの場所を探さず「ffmpeg が見つからない」の扱い（今の `ffmpeg_not_found`）にする。結果には指定したパスを出す。
- 実行ファイルと同じフォルダは、カレントディレクトリではなく、実行中の p3 自身のパス（`std.process.executablePath` 相当）から決める。カレントディレクトリに置かれた ffmpeg は、同梱とみなさない。
- MCP のツールには、ffmpeg のパスを渡す引数を足さない（クライアントが任意の実行ファイルを起動できないようにする）。`p3 mcp` は、起動したときの `--ffmpeg` と `P3_FFMPEG` を使う。
- 同梱の ffmpeg は、H.264・HEVC のデコーダとパーサーを含まないため、自分で書いた動画を読み戻せない。出力の検証は、試験の環境にある別の ffprobe で行う。
- VP9・AV1 の MP4 は、古い OS や機能拡張の無い環境で再生できないことがある（どの環境で再生できるかは未確認）。

## Requirements *(mandatory)*

### 追加する要件（ADDED）

- **PLAT-005（ライセンスの表示）**: リポジトリの直下に GPL-3.0 の全文を `LICENSE` として置き、p3 のライセンスを GPL-3.0-or-later とすることを `README.md` に書かなければならない（MUST）。同梱する第三者のソフトウェアのライセンス文は、配布元のソースの tarball から取り出したものを `licenses/` にまとめなければならない（MUST）。`README.md` には、同梱物の一覧（名前・版・ライセンス）と、ソースの入手先を書かなければならない（MUST）。
  - 同梱物: Gen Interface JP（OFL 1.1。`assets/fonts/gen-interface-jp/OFL.txt` はそのまま残し、`licenses/` には同じ文を置く）、FFmpeg（LGPL 2.1 以降）、libvpx（BSD）、libaom（BSD と AOM の PATENTS）、SVT-AV1（BSD-3-Clause-Clear と AOM の PATENTS）。
  - 出典: 007/C1。
- **PLAT-006（同梱する ffmpeg のビルド）**: このリポジトリに、同梱する ffmpeg をビルドする仕組み（Docker のビルド環境とスクリプト）を置かなければならない（MUST）。ビルドは次を満たさなければならない（MUST）。
  - LGPL の構成にする（`--enable-gpl` と `--enable-nonfree` を使わない）。外部ライブラリは静的にリンクし、ffmpeg を 1 つの実行ファイルにする。
  - 有効にするもの: 入力の `rawvideo`（デマルチプレクサとデコーダ）、プロトコルの `pipe`・`file`・`fd`（FFmpeg 9 は標準入力の `-` を `fd:` で開く）、エンコーダの `libvpx-vp9`・`libsvtav1`・`libaom-av1`、マルチプレクサの `mp4`・`webm`・`matroska`、p3 が使うフィルタ（`pad`、画素形式の変換に要る `scale`・`format` と、ffmpeg が自動で挿入するもの）。
  - 含めないもの: x264・x265、ffmpeg 自身の H.264・HEVC のデコーダとパーサー。その他の不要な部品は既定で無効にし、上の一覧だけを有効にする。
  - ソースの版は固定し、tarball の sha256 を照合してからビルドする。
  - 対象: `x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`。macOS 向けがこのリポジトリの Docker で作れないときは、作業を止めて相談する（007/C2 の回答）。
  - ビルドの設定（configure の引数）と、ビルドに使ったソースの tarball を、配布物と一緒に公開できる形で出力する。
  - 出典: 007/C2。
- **PLAT-007（配布物の構成）**: 配布物（OS ごとの zip または tar.gz）は、p3 の実行ファイル、同じフォルダに同梱の ffmpeg（Windows は `ffmpeg.exe`）、`LICENSE`、`README.md`、`licenses/` を含まなければならない（MUST）。インストーラーは作らない。
  - 出典: 007/C2・6。
- **EXP-014（ffmpeg の探し方）**: 動画の書き出しで使う ffmpeg は、次の順に探さなければならない（MUST）。
  1. CLI の `--ffmpeg <path>`（`view`・`export`・`mcp` と、サブコマンドなしの GUI 起動で受け付ける）。
  2. 環境変数 `P3_FFMPEG`。
  3. p3 の実行ファイルと同じフォルダの `ffmpeg`（Windows は `ffmpeg.exe`）。
  4. `PATH` の `ffmpeg`。
  - 1 か 2 で指定したときは、その ffmpeg だけを使う。エンコーダが無い・起動できないときも、ほかの場所は探さない。
  - 指定が無いときは、3・4 の順に、選んだコーデックのエンコーダを持つ最初の ffmpeg を使う（同梱の ffmpeg に H.264 が無ければ、PATH の ffmpeg を使う）。どれにも無いときは、今の `encoder_unavailable` / `ffmpeg_not_found` の扱いにする。
  - 出典: 007/C4・C5。
- **EXP-015（使った ffmpeg の表示）**: 動画を書き出したときは、使った ffmpeg の出どころ（`option`（--ffmpeg）/ `env`（P3_FFMPEG）/ `bundled`（同梱）/ `path`（PATH））とパスを、CLI の結果、MCP の `p3_export_media` の応答（`ffmpeg_source`・`ffmpeg_path`）、GUI の書き出し完了の表示に出さなければならない（MUST）。連番PNG に切り替えたときは、試した ffmpeg（指定したもの、または最後に試したもの）と切り替えの理由を出す。
  - 出典: 007/C4。
- **EXP-016（H.264・H.265 の注意書き）**: H.264 か H.265 を選んだときは、次の注意書きを出さなければならない（MUST）。GUI は書き出しモーダルのコーデックの選択肢の下、CLI は標準エラー、MCP は `p3_export_media` の応答の `warnings`（文字列の配列）に出す。
  - 文面: 「H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。どちらも特許の対象になっている形式のため、利用の条件はご自身で確かめてください。」
  - 出典: 007/C5。

### 変更する要件（MODIFIED）

- **EXP-002（動画とアニメーション）**: ffmpeg へのパイプ出力の項を、次に変える。「`ffmpeg` の標準入力へのパイプ（`-f rawvideo -pix_fmt rgba -i -`）で `MP4` / `WebM` / `MKV` を書き出す。ffmpeg は EXP-014 の順に探す。既定のコーデックは `MP4` と `MKV` が `AV1`、`WebM` が `VP9`。`--codec` で `H.264` / `H.265` / `VP9` / `AV1` を選べる（`WebM` は `VP9` / `AV1` だけ）。`H.264` / `H.265` は同梱の ffmpeg に含まれない（EXP-016）。」ffmpeg が無いときの項は変えない。
- **EXP-012（達成基準: 11 形式の有効性）**: 後半を次に変える。「同梱の ffmpeg へのパイプで `MP4`（AV1）・`WebM`（VP9）・`MKV`（AV1）が書き出され、別の ffprobe でコーデックとフレーム数が合う。`H.264 / H.265 / VP9 / AV1` と CRF・preset のコマンドの組み立てと、ffmpeg の探し方（EXP-014）と、無いときの切り替えが 100% 検証を通る。」
- **EXP-AC02**: 「`ffmpeg` があれば `.mp4`」を「同梱の ffmpeg（または EXP-014 で見つかった ffmpeg）で `.mp4`（既定 AV1）」に変える。
- **EXP-AC06**: コーデックの説明に「既定は MP4・MKV が AV1、WebM が VP9。H.264・H.265 は同梱の ffmpeg に含まれず、選ぶと注意書きが出る（EXP-016）」を足す。
- **CLI の書式（`p3 view`・`p3 export`・`p3 mcp`・GUI 起動）**: `--ffmpeg <path>` を足す。`--codec <h264|h265|vp9|av1>` はそのまま。
- **`ExportConfig`**: `video_codec` の既定を「`av1`（`.webm` のときは `vp9`）」に変える。`ffmpeg_path` を、EXP-014 で決めた ffmpeg の候補の並び `ffmpeg_candidates`（パスと出どころの組）に置き換える。書き出しの結果 `ExportResult` に、使った ffmpeg（パスと出どころ）の `ffmpeg` を足す。
- **MCP `p3_export_media`**: 入力の `codec` の enum は `h264` / `h265` / `vp9` / `av1` のまま。応答に `ffmpeg_source`・`ffmpeg_path`（動画のとき）と `warnings`（文字列の配列）を足す。
- **憲章の原則 I の読み方**: 同梱の ffmpeg は別のプロセスとして起動し、p3 にはリンクしない。FFI 境界ゼロは保たれる（憲章は変えない）。

### 削除する要件（REMOVED）

- なし。

## Success Criteria *(mandatory)*

- **SC-007-1**: PATH に ffmpeg の無い Linux x86_64 の環境で、配布物だけを使って MP4（AV1）・WebM（VP9）・MKV（AV1）を書き出し、試験の環境の ffprobe で、コーデック・フレーム数・解像度がすべて合う。
- **SC-007-2**: 同梱の ffmpeg の `-encoders` の出力に `libx264`・`libx265` が無く、`-decoders` に `h264`・`hevc` が無く、`-buildconf` に `--enable-gpl`・`--enable-nonfree` が無い。
- **SC-007-3**: ffmpeg の探し方の試験（指定・環境変数・同梱・PATH の組み合わせ、エンコーダの有無、起動の失敗）が 100% 期待どおりの ffmpeg と出どころを返す。
- **SC-007-4**: H.264・H.265 を選んだとき、GUI・CLI・MCP のすべてで EXP-016 の注意書きが出る。
- **SC-007-5**: 同梱の ffmpeg が 5 つのターゲットすべてでビルドできる。できないターゲットがあれば、その理由とともに相談した結果が tasks.md に残っている。

## Assumptions

- p3 は、個人として業務と関係なく開発している（職務著作に当たらない。利用者の前提）。
- Sisvel が AV1・VP9 の特許プールを持っていること、ソフトウェアのエンコーダを請求の対象外と明言していないことは、利用者の注意点として認識している。この feature では扱わない。
- 範囲外: Vulkan Video・Media Foundation・VideoToolbox によるエンコード、特許の心配の無い動画形式を内蔵すること、インストーラー。
- 自動試験は llvmpipe（GPU なし）で動く。同梱の ffmpeg を使う試験は、ビルド済みの ffmpeg があるときだけ動く別の試験にする（`zig build test` の既定には入れない）。
