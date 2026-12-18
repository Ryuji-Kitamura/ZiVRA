# Research: 名前を ZiVRA に変える（`014-rename-zivra`）

調べた日: 2026-12-18。行番号は `014-rename-zivra` の分岐元 `c9d6f4e`。

## 1. 名前の置き換えの範囲と、置き換えないもの

- Decision: プログラム自身の名前としての `p3`・`P3` だけを置き換える。過去の spec（`specs/001`〜`013`）と、その中の Quint のモデルは書き換えない。試験の中の、データとしての文字（`does_not_exist_p3_999.vtk`・`missing_p3.vtk`・`inspct_p3_no_such_word` など）も、名前の変更に合わせて `zvr` にそろえる。ただし、試験の意味（存在しないファイル・知らないサブコマンド）は変えない。
- Rationale: SC-001 は「名前としての p3 が 0 件」。データの例に p3 が残ると、検索で残りを数えるときに見分けが要り、取りこぼしの元になる。
- Alternatives considered: 試験のデータの文字は残す → 検索で毎回見分ける手間が残るので採らない。

## 2. Zig のパッケージ名と fingerprint

- Decision: `build.zig.zon` の `.name = .p3` を `.zvr` に変え、`.fingerprint` は Zig が出す新しい値に直す。
- Rationale: Zig のパッケージの fingerprint は名前と組で決まる。名前だけを変えると、ビルドが fingerprint の不一致で止まり、新しい値を示すはず（未確認。実装の最初に確かめ、示された値を使う）。
- Alternatives considered: 名前を `.p3` のまま残す → FR-008 に反するので採らない。

## 3. Windows の exe へのアイコン

- Decision: `assets/icon/zvr.rc`（`1 ICON "zvr.ico"`）を作り、`build.zig` で実行ファイルのモジュールに `addWin32ResourceFile` で渡す。窓のクラス（`WNDCLASSEXW`）の `hIcon`・`hIconSm` に `LoadIconW(hinst, 1)` を入れる（`src/platform/window.zig:1537-1550`）。
- Rationale: Zig 0.17.1 の `std.Build.Module.addWin32ResourceFile` は、PE/COFF の対象のときだけ `.rc` を入れ、ほかの対象では何もしない（`/opt/zig/lib/std/Build/Module.zig:429`）。Linux からのクロスビルドでも、Zig の中の resinator で `.rc` を扱える。インストーラーのショートカットと関連付け（`zivra.iss:56`・`:68` の `{app}\{#AppExeName},0`）は、exe の 1 つ目のアイコンを使うので、追加の変更は要らない。
- Alternatives considered: インストーラーだけに `SetupIconFile` を書く → exe・タスクバー・窓には出ないので採らない（`SetupIconFile` は足してもよいが、014 では exe のアイコンで足りる）。

## 4. Linux（X11）と macOS の窓へのアイコン

- Decision: `.ico` を実行ファイルに埋め込み（`build.zig` の `addAnonymousImport`。フォントと同じやり方。`build.zig:43-45`）、OS に依存しない小さな読み取り（ICO の目録から、圧縮しない 32bpp の画像を取り出す）を `src/platform/` に置く。
  - X11: `_NET_WM_ICON` を intern し（`src/platform/window.zig:1069` の `_NET_WM_NAME` と同じやり方）、`CARDINAL` の 32 ビットで `[幅, 高さ, ARGB…]` を 32px と 48px の 2 つ分渡す。
  - macOS: `[NSApp setApplicationIconImage:]` に、`.ico` のバイト列から作った `NSImage`（`initWithData:`）を渡す（`src/platform/window.zig:2064` の `sharedApplication` の後）。`initWithData:` が nil を返したら何もしない。
- Rationale: p3 には PNG を読む処理が無い（書く処理だけ）。ICO の 32bpp の画像は、ヘッダの後に BGRA の画素が下の行から並ぶだけなので、読み取りは小さい。macOS の ImageIO は ICO を読めるとされるが、未確認（手元に macOS が無い）。読めないときはアイコンが出ないだけ（FR-015）。
- Alternatives considered: ARGB の生のデータを別のファイルで置く → 元のファイルが増えるので採らない。PNG を読む処理を書く → `.ico` の BMP で足りるので採らない。

## 5. `.ico` の作り方

- Decision: `tools/icon/build.sh` が、docker のイメージ（`zvr-dev`。014 の間は `p3-dev` に付けたタグ）の ffmpeg（`--enable-librsvg`）で SVG を描き、16・32・48px は `bgra` の生の画素、256px は PNG で取り出し、Python（標準ライブラリだけ）で `.ico` にまとめる。docker はネットにつながない（`--network none`）。
- Rationale: `p3-dev` の ffmpeg に librsvg の復号器があることを確かめた（`ffmpeg -decoders` に `librsvg`）。256px を PNG にするのは Windows の `.ico` の慣例で、大きさを抑えるため（BMP だと 256KB）。実行中に読むのは 32px と 48px の BMP だけなので、PNG を読む処理は要らない。
- Alternatives considered: ビルドのときに Zig で SVG を描く → spec の Clarifications のとおり採らない。

## 6. 試験と確かめ

- Decision: `zig build test` が 分岐元と同じ件数（空のボリュームで 855。013 の記録の 775 は cached の試験の実行ファイルを数えていない）で通ること、5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）、`git grep` で名前としての `p3` が残っていないこと、WSLg の GUI で名前とアイコンを見ること。ICO の読み取りには試験を足す（件数は増える）。
- Rationale: 名前の変更は振る舞いを変えないので、今の試験がそのまま確かめになる。
- Alternatives considered: Quint のモデルを作る → 状態の移り変わりは変わらないので作らない（憲章 III の対象外）。今の 8 つのモデルは書き換えず、今のまま通ることだけ確かめる。

## 7. docker のイメージの名前

- Decision: 014 の間は、`docker tag p3-dev:latest zvr-dev:latest`・`docker tag p3-ffmpeg-build:latest zvr-ffmpeg-build:latest` でタグを足し、リポジトリの道具は新しい名前を使う。古いタグ（`p3-dev` など）と `.refactor/scripts`・ボリュームは、マージの後に変える（FR-013）。
- Rationale: タグを足すだけなら、古い名前の道具（`.refactor/scripts/zrun.sh`）も 014 の間はそのまま動く。
