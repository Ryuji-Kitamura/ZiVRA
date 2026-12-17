# Quickstart: 画面の配置の作り替えと「?」の説明（`011-ui-redesign`）

**Spec**: `specs/011-ui-redesign/spec.md`

実装の前に基準を採り、実装の後に 011 が動いていることを確かめる手順。型と決まりは `data-model.md` と `contracts/` を見る。

---

## 0. 準備

- Docker イメージ `p3-dev:latest`（Zig 0.17.1、quint、ffmpeg、llvmpipe）。
- コマンドは、リポジトリの直下で実行する。ソースは読み取りだけでマウントし、キャッシュと出力はボリューム `p3-011-cache` に置く（2026-12-14 に、この形で `DatasetSequence opens` の 8 件が通ることを確かめた）。
- データ: 010 の quickstart と同じ 1 ステップの `.vtk`、それを 10 回指す `.pvd`（`<pvd10>`）、3 つの `.vtk` を重ねる組（`<vtk1> <vtk2> <vtk3>`）。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm --user 1000:1000 -v "$PWD":/work:ro -w /work -v p3-011-cache:/work/.zig-cache -e ZIG_GLOBAL_CACHE_DIR=/work/.zig-cache/global p3-dev:latest "$@"; }
# 試験は uid 1000 で流す（root では権限の試験が飛ばされる）。ボリュームが root 所有なら先に --user 0:0 で chown 1000:1000 する。
# zig build には --prefix /work/.zig-cache/out を付ける（ソースが読み取りだけのため）。
```

---

## 1. 作り替えの前に採る基準（SC-011-3・SC-011-10）

今の作業ツリー（010 まで）で、次を採り、`.zig-cache/out/baseline-011/` に置く。tasks の最初の段で行う。

- 書き出しの画素（3 レイヤーの並べて比較は 2×2 のペイン 320x180 で FR-032 でも変わらない。2 レイヤーの並べて比較はペイン 320x360 で FR-032 により変わるので、作り直す側の基準として分けて採る）: 1 レイヤー・3 レイヤー（重ね合わせ・並べて比較）・2 レイヤー（並べて比較）で、PNG・SVG・GIF（3 フレーム）を、CLI の `p3 export`、MCP の `p3_export_media`・`p3_render_snapshot` で書く（大きさ 640x360、`--software`）。
- GUI の書き出し: `resolveGuiExport` の結果（「窓の大きさ」以外の 4 つの大きさと「その他」）と、オフスクリーンで描いた PNG のハッシュ。
- MCP の応答: `tools/list`、`p3_set_display`（何も変えない呼び出しと、`point_size` だけ変える呼び出し）、`p3_render_snapshot` の JSON。作り替えの後は、`display` の末尾に `"grid_floor":false,"bounding_box":false` が増え、`tools/list` の `p3_set_display` のスキーマに 2 項目が増えることだけが違う（`contracts/cli-and-mcp.md` 2 節）。
- CLI の出力: `p3 --help` の標準出力、`p3 view --headless` と `p3 export` の標準出力・標準エラー・終了コード。
- 書き出しの HUD の頂点のハッシュ: `buildExportHudVertices` を、HUD の 3 つのトグルの 8 通り × 1 レイヤー・3 レイヤー・並べて比較 で（`research.md` 1 節）。
- 書き出しのモーダルの中身: 形式ごとの選択肢の並びと文字、既定値、選んだときの `ExportSettings`、記憶（閉じて開き直したときの値）。配置は変わるので、矩形は採らない（`research.md` 13 節）。

基準は試験の中に定数として写す（009 の `sc009_13_*` と同じ扱い）。

---

## 2. 自動試験

```bash
run zig build test --prefix /work/.zig-cache/out --summary all
```

- 期待: すべて通る。Vulkan の `validation_errors: 0`。
- 011 で足す・直す試験が確かめること。
  - SC-011-1: 表 1 の操作を、新しい画面の部品を押して行い、`UiAction` が今と同じになる。今のツールバーの 14 個の操作は、何も開いていない状態からのクリックの数が 2 以下。
  - SC-011-2: `contracts/screen-layout.md` 8 節の場面 × 12 通りで、部品が窓の外に出ない、互いに重ならない（右のパネルと 3D 表示の領域の重なりは除く）、3D 表示の見えている部分が 320 × 240 以上、各部品の中心を押すとその部品が返る。書き出しのモーダルは 3 つのタブと 2 つの形で、`contracts/screen-layout.md` 7 節の寸法どおりで、選択肢の文字（「3D 表示の大きさ（7680 × 4320）」を含む）が部品の幅 − 16 以下。
  - SC-011-3: 1 節の基準と、作り替えの後の値が一致する（MCP の応答は 2 項目の追加を除く）。書き出しのモーダルの中身（選択肢・既定値・記憶）が一致する。
  - SC-011-4: `help_texts` の 28 件のすべてが 120 文字以内で、許す語の表の外の英字が無く、略語が日本語と併記されている（`contracts/help-texts.md` 1 節）。設定カード・書き出しのモーダルの中の「?」を押すと、カード・モーダルが開いたまま説明書きが出る（FR-028）。各「?」にホバーすると次のフレームの頂点に説明書きがあり、外すと無い。12 通りのすべてで、説明書きが窓の中。
  - SC-011-5: `commandForKey` の表（`data-model.md` 2.2）を、Linux・Windows・macOS の 3 つで。文字の入力中とモーダルの間は新しい命令（Ctrl+Q を含む）を返さない。今あるキー（macOS の Command+Z を含む）はモーダルの間も今と同じ。Ctrl なしの `q` では終わらない。
  - SC-011-6: 表示メニューの各項目を押した次のフレームで、画面とメニューの印が変わる（全画面は除く。全画面は 6 節）。
  - SC-011-8: 新しい部品を含む頂点の座標の小数誤差が 0.0px（UI-021 の試験を新しい場面に広げる）。
  - SC-011-10: グリッド床・境界ボックスをオンにした PNG が、GUI の書き出しの経路・CLI・MCP で一致する。オフの PNG が 1 節の基準と一致する。SVG に線の要素が 94 以下で入る。
  - SC-011-11: パネルの開閉の 4 通りで、`sceneRectPx` の大きさと、「3D 表示の大きさ」の `resolveGuiExport` の幅・高さが一致する。右のパネルの開閉で `sceneRectPx` と書き出しの大きさが変わらない。
  - 書き出しのモーダルのタブ: 別のタブを押すと、形式がそのタブの最初の形式（PNG・APNG・MP4）になる。今のタブを押し直しても形式は変わらない（GIF を選んで「アニメーション」を押しても GIF のまま）。選んでいるタブの形式がすべて並ぶ。
  - 書き出し中の画面: スクリムの下にメニューの帯・ツールバー・パネル・状態の帯（「書き出し中」）があり、3D は描かれない（`vk_context.zig:7921` の試験を直したもの）。
  - 画面の頂点のハッシュ `sc0085_hash_*` の 10 個は、作り替えの後の値に直す（6 節で窓の画面を見てから決める）。

---

## 3. 形式検証（憲章 III）

```bash
run quint typecheck specs/011-ui-redesign/ui_shell.qnt
run quint run --invariant=allInvariants --max-samples=100000 --max-steps=40 specs/011-ui-redesign/ui_shell.qnt
run quint verify --invariant=allInvariants --max-steps=6 specs/011-ui-redesign/ui_shell.qnt   # くり返し流すゲート（W5）。約 3 分
# モデルを変えたときは --max-steps=10（約 29 分）
for w in witnessNoMenuToFps witnessNoPinnedToExport witnessNoEscTwice witnessNoCardHelp witnessNoQuit \
         witnessNoBlockedShortcutText witnessNoBlockedShortcutModal witnessNoShortcutOverMenu witnessNoEscOnEmpty \
         witnessNoEscWhileExporting witnessNoEscInText witnessNoExportDone witnessNoExportFailed \
         witnessNoFolderPickerTip witnessNoHoverWithPinned; do
  run quint run --invariant="$w" --max-samples=20000 --max-steps=30 specs/011-ui-redesign/ui_shell.qnt
done
```

- 期待: `typecheck` はエラーなし。`run --invariant=allInvariants` は `[ok] No violation found`。`verify` は `[ok]`。witness の 15 本は、どれも `[violation]`（その状態に届くことの確かめ。`[ok]` なら届いていないので失敗）。
- 今の 5 つのモデル（001・002・003・005・008）も、009 の tasks.md の T057 と同じ引数で今のまま通ることを、完了のゲートで確かめる。

---

## 4. 全体の確認（憲章 III・VI）

```bash
for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do
  run zig build -Dtarget="$t" --prefix /work/.zig-cache/out || echo "FAILED: $t"
done
run sh -c 'for f in shaders/spv/*.spv; do spirv-val "$f" || echo "FAILED: $f"; done'
```

- 期待: 5 つのクロスビルドが終了コード 0。`spirv-val` がすべて通る。shader は変えないので、`shaders/` の中身は 010 の終わりと同じ。
- `tools/ffmpeg/e2e.sh` は、010 の終わりと同じ件数で通る（書き出しの経路は既定のオフで変わらないため）。

---

## 5. CLI と MCP（US4）

```bash
run sh -c 'zig build --prefix /work/.zig-cache/out && P=/work/.zig-cache/out/bin/p3 \
  && $P export <vtk1> -o /work/.zig-cache/o/g.png --software --width 640 --height 360 --grid-floor --bounding-box; echo "exit=$?" \
  ; $P export <vtk1> -o /work/.zig-cache/o/n.png --software --width 640 --height 360; echo "exit=$?" \
  ; $P export <vtk1> -o /work/.zig-cache/o/g.svg --software --grid-floor --bounding-box; echo "exit=$?"'
```

- 期待: 3 つとも終了コード 0。`n.png` は 1 節の基準と同じバイト列。`g.png` には床と箱が描かれている（画像を開いて見る）。`g.svg` に線の要素が増えている。
- MCP: `p3_set_display` に `{"grid_floor":true,"bounding_box":true}` を送ってから `p3_export_media` で同じ PNG を書き、`g.png` と画素が一致する。

縦長でも［全体表示］で切れないこと（SC-011-12、FR-032）。利用者に見せた再現の板 `tmp/q8/wide.vtk`（x 0〜4・y 0〜1）を使う。作り替えの前の様子は `tmp/q8/1-single.png`（1280x800 の 1 ペイン、全体が入る）と `tmp/q8/2-side-by-side.png`（2 ペイン 640x800、両端が切れる）。

```bash
run sh -c 'P=/work/.zig-cache/out/bin/p3; W=tmp/q8/wide.vtk \
  && $P export "$W" -o /work/.zig-cache/o/tall.png --software --preset front --width 720 --height 1280; echo "exit=$?" \
  ; $P export "$W" --layer "$W" --layout side-by-side -o /work/.zig-cache/o/sbs.png --software --preset front --width 1280 --height 800; echo "exit=$?" \
  ; $P export "$W" -o /work/.zig-cache/o/wide.png --software --preset front --width 1280 --height 720; echo "exit=$?"'
```

- 期待: `tall.png` と `sbs.png` で、板の左右の両端が画像（ペイン）の中にあり、画像の左右の端の列・ペインの境の列の両側に板の色が出ない（画像を開いて見るのと、端の列の画素を数える）。`wide.png` は作り替えの前のビルドで書いたものと同じバイト列（縦横比 1.78 で変わらない）。
- CLI の引数（`--layer`・`--layout <overlay|side-by-side>`・`--preset <isometric|front|top|side>`）は、`src/cli/commands.zig:377-385` の使い方の文と照らした（2026-12-14）。
- MCP: 同じ板を開き、`p3_set_camera` に `{"preset":"front"}` を送ってから `p3_render_snapshot` を 720x1280 で呼び、同じく左右の端に板の色が出ないことを見る。
- MCP の zoom（SC-011-13、FR-033）: team-lead の再現 `tmp/q8/zoom.sh` を、作り替えた後のビルドで動かす（スクリプトの中の `/d` は `tmp/q8/`、`/p3/p3` はビルドした p3 を指すように、`docker run` の `-v` でつなぐ）。作り替えの前（010 の入ったビルド）の結果は、`z-snapshot.png` の板の高さ 346 px、`z-export.png` 694 px、zoom なし 174 px。期待: 2 枚の画素が一致し、板の高さはどちらも約 346 px。zoom を送らない呼び出しでは、`p3_export_media` の画素が 1 節の基準と同じ。
- GUI: 1280x800 の窓で板を 2 枚開き、並べて比較・［正面］にして、両方のペインで板の両端が見えることを写して見る（6 節の窓で）。右のペインの半分ほどは右のパネルの下に入るので、「表示」>「右のパネル」で右のパネルを閉じてから写す。

---

## 6. 手で確かめること（GUI、WSLg の窓）

010 と同じく、`p3-dev` の中から WSLg（`DISPLAY=:0`）に p3 を出し、`tools/wslg/x11.py` の合成のクリックと窓の撮影で確かめる。今の `x11.py` の命令は `info`・`shot`・`click`・`sclick`・`resize`・`raise`・`lower`・`close` で、カーソルを動かすだけの命令とキーを送る命令が無い。011 で `move <x> <y>`（`XTestFakeMotionEvent` だけ）と `key <keysym> [ctrl|shift ...]`（`XTestFakeKeyEvent`）を足す（plan の Project Structure）。

```bash
X=tools/wslg/x11.py
DISPLAY=:0 /work/.zig-cache/out/bin/p3 view <pvd10> --software --width 800 --height 600 &   # p3-dev の中で、5 節のビルドの後
python3 "$X" info
```

1. 800x600 で、メニューの帯・ツールバー・左のパネル・3D 表示の上に重なる右のパネル・状態の帯がすべて窓の中にあり、ギズモ・凡例・再生の帯が右のパネルに隠れていないことを写して見る（SC-011-2 の目視）。
2. 「ファイル」>「書き出し…」でモーダルを開き、「アニメーション」のタブで GIF を選んで書き出し、書き出し中の画面でスクリムの下に状態の帯の「書き出し中」が見えることと、完了まで進むことを写して見る（SC-011-9、US4 の受け入れシナリオ 3）。
3. 書き出しのモーダルの「動き」の「?」に `x11.py move` でカーソルを合わせて説明書きが出ること、外すと消えることを写して見る（SC-011-9）。
4. 「表示」>「左のパネル」で左を閉じ、3D 表示が広がることを写して見る。「表示」>「右のパネル」で右を閉じ、隠れていた 3D が見えることを写して見る。Ctrl+B で両方を閉じ・開く（`x11.py key`）。
5. 「表示」>「全画面」を 2 回選び、前と同じ大きさ・位置に戻ることを `info` で見る（SC-011-6、Linux の X11）。
6. 「表示」>「グリッド床」「境界ボックス」をオンにして、画面と、「3D 表示の大きさ」で書き出した PNG の両方に描かれていることを見る。

- p3 の終わりの出力が `validation_errors: 0` であることを見る。
- Windows・macOS の全画面・メモリの値・Command のキーは、5 つのクロスビルドと、OS に依存しない部分の自動試験までで完了とし、実機での確認は「未確認（理由）」として tasks.md に書く（利用者の答え、2026-12-14）。
