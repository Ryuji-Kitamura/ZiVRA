# Contract: 注意書きの文面とビルドの道具の確認（`008-export-progress-ui-scale`）

**Spec**: `specs/008-export-progress-ui-scale/spec.md`（FR-005・FR-006・FR-012、EXP-016、PLAT-008）

---

## 1. H.264・H.265 の注意書き（EXP-016）

文面（1 文）。

```text
H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。
```

出す場所（今と同じ）。

- GUI: 書き出しモーダルの、コーデックの選択肢の下の欄。欄の高さ（2 行分）は変えない。
- CLI: 標準エラーに `warning: <文面>` の 1 行。
- MCP: `p3_export_media` の応答の `warnings`（文字列の配列）の要素。

変えないこと。

- 出す条件（H.264 か H.265 を選んだとき）。
- CLI の標準出力、終了コード、MCP の応答のほかの項目（FR-005）。

---

## 2. `tools/ffmpeg/build.sh` の道具の確認（PLAT-008）

### 2.1 いつ確かめるか

- ターゲットの名前を確かめた後、作業フォルダを作る前。ソースのダウンロードより前。

### 2.2 確かめる道具と、Ubuntu のパッケージ名

パッケージ名は、`tools/ffmpeg/Dockerfile` が `apt-get install` で入れている名前にそろえる。個々の道具は、その依存として入る（`p3-ffmpeg-build` のイメージで `dpkg -S` で確かめた。例: `x86_64-w64-mingw32-ar` は `mingw-w64` の依存の `binutils-mingw-w64-x86-64` に入っている）。

すべてのターゲット。

- `make` → `build-essential`
- `cmake` → `cmake`
- `ninja` → `ninja-build`
- `nasm` → `nasm`
- `pkg-config` → `pkg-config`
- `curl` → `curl`
- `sha256sum` → `coreutils`（Ubuntu には初めから入っている）
- `tar` → `tar`
- `perl` → `perl`（Dockerfile が入れている名前。`p3-ffmpeg-build` の `dpkg -S` では `perl-base` に入っている）
- `xz` → `xz-utils`（Dockerfile が入れている名前）
- `gzip` → `gzip`（Ubuntu には初めから入っている）
- `nproc` → `coreutils`（Ubuntu には初めから入っている。Ubuntu 26.04 では実体が `rust-coreutils` に入っていて、`coreutils` はそれを入れるメタパッケージ。`p3-ffmpeg-build` の `dpkg -l` で両方が入っていることを確かめた）

`x86_64-linux`。

- `gcc`・`g++`・`ar`・`ranlib`・`strip`・`nm` → `build-essential`（`nm` は依存の `binutils-x86-64-linux-gnu` に入っている）

`aarch64-linux`。

- `aarch64-linux-gnu-gcc` → `gcc-aarch64-linux-gnu`
- `aarch64-linux-gnu-g++` → `g++-aarch64-linux-gnu`
- `aarch64-linux-gnu-ar`・`aarch64-linux-gnu-ranlib`・`aarch64-linux-gnu-strip`・`aarch64-linux-gnu-nm` → `gcc-aarch64-linux-gnu`（`aarch64-linux-gnu-nm` は依存の `binutils-aarch64-linux-gnu` に入っている）

`x86_64-windows`。

- `x86_64-w64-mingw32-gcc-posix`・`x86_64-w64-mingw32-g++-posix`・`x86_64-w64-mingw32-ar`・`x86_64-w64-mingw32-ranlib`・`x86_64-w64-mingw32-strip`・`x86_64-w64-mingw32-nm`・`x86_64-w64-mingw32-windres` → `mingw-w64`（`x86_64-w64-mingw32-nm` は依存の `binutils-mingw-w64-x86-64` に入っている）

`aarch64-macos`・`x86_64-macos`。

- `zig` → apt には無い。ziglang.org の 0.17.1 を入れる（`tools/ffmpeg/Dockerfile` と同じ）
- `llvm-nm`・`llvm-strip` → `llvm`（macOS 向けの `nm` は `llvm-nm`）
- スクリプトが自分で作るラッパー（`zigtools/cc` など）は確かめない。

`python3` だけは確かめない（利用者の判断 2026-12-12、案 B）。`python3` が無いときの表示は未確認（各ライブラリの configure・cmake まで進める必要があるため。`research.md` の 10 節）。

### 2.3 足りないときの出力（標準エラー）

足りない道具をすべて並べる。1 つ目で止めない。

```text
error: 足りない道具があります（ターゲット: x86_64-windows）
  足りない道具: x86_64-w64-mingw32-ar（パッケージ: mingw-w64）
  足りない道具: nasm（パッケージ: nasm）
入れ方の例: sudo apt-get install -y mingw-w64 nasm
または、tools/ffmpeg/Dockerfile のイメージ（p3-ffmpeg-build）の中で実行してください。
```

- 終了コード: 3（使い方の誤りの 2 と分ける）。
- このとき、`dist/` にも作業フォルダにも何も作らない。

### 2.4 そろっているとき

- 何も表示せず、今と同じようにビルドが進む。
