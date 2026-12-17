# Quickstart: 書き出しのフレーム数の上限を無くす（`010-no-frame-limit`）

**Spec**: `specs/010-no-frame-limit/spec.md`

実装の後に、010 が動いていることを確かめる手順。型と決まりは `data-model.md` と `contracts/` を見る。

---

## 0. 準備

- Docker イメージ `p3-dev:latest`（Zig 0.17.1、quint、ffmpeg、llvmpipe）。
- コマンドは、リポジトリの直下で実行する。
- データ: 1 ステップの小さな `.vtk`（`tools/ffmpeg/e2e.sh` が作る `model.vtk` と同じ形でよい）。時系列は、同じ `.vtk` を何度も指す `.pvd` で作る（ステップ 20,000 の `.pvd` は、`<DataSet timestep="i" file="model.vtk"/>` を 20,000 行並べる）。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm --user 1000:1000 -v "$PWD":/work -w /work -v p3-010-cache:/work/.zig-cache -v p3-010-gcache:/gcache -e ZIG_GLOBAL_CACHE_DIR=/gcache p3-dev:latest "$@"; }
# 試験は uid 1000 で流す（root では権限の試験が飛ばされる）。ボリュームが root 所有なら先に chown 1000:1000 する。
```

---

## 1. 形式検証（憲章 III）

010 は Quint のモデルを足さず、直さない（plan の「Quint のモデルの要否」）。今の 5 つのモデルが今のまま通ることを確かめる。引数は 009 の tasks.md の T057 と同じ。

```bash
run quint typecheck specs/008-export-progress-ui-scale/export_progress.qnt
run quint run --invariant=allInvariants --max-samples=100000 --max-steps=40 specs/008-export-progress-ui-scale/export_progress.qnt
```

- 期待: `typecheck` はエラーなし。`run` は `[ok] No violation found`。
- これは手元の早い確認。完了のゲートは tasks の W5（5 つのモデルすべての `typecheck`・`run`・`verify`）。

---

## 2. 自動試験（SC-010-1・SC-010-2・SC-010-5〜SC-010-9）

```bash
run zig build test --summary all
```

- 期待: すべて通る。Vulkan の `validation_errors: 0`。権限の試験を飛ばさないよう、009 と同じく一般の利用者（`-u 1000:1000`）でも流す。
- 010 で足す・直す試験が確かめること。
  - SC-010-1:
    - `validateConfig` が `frame_count` の `10,001`・`20,000`・`4,294,967,295` を受け付け、`0` を断る。
    - `resolveFrameCount` の表（`contracts/cli-and-mcp.md` 2 節）。`timeseries` で省くとステップ 20,000 で `20,000`・ステップ 30 で `30`、`--frames 5000` で `5,000`、`turntable` で省くと `60`。
    - CLI の `--frames 20000` が `validateConfig` を通る。描かずに止めるため、`--codec h264` と `-o x.gif` を組にする: `validateConfig` の後・Vulkan の前の検査で `error: --codec requires mp4|webm|mkv output (resolved format: gif)`（終了コード `2`）になれば、フレーム数は受け付けられている（上限に当たれば `error: export failed: InvalidExportConfig`、終了コード `1`）。`--frames 0` は終了コード `1`、`--frames 4294967296` は終了コード `2` と `invalid --frames`。
    - MCP の `frames: 20000` も同じ組（`"codec":"h264"` と `.gif`）で、ツールのエラーが `'codec' requires mp4|webm|mkv output (resolved format: gif)` になる（上限に当たれば `Invalid export settings: InvalidExportConfig`）。`frames: 0` の文が `Export frames 0 out of range (must be >= 1)`。`tools/list` の `frames` に `maximum` が無い。
    - ステップ 20,000 の時系列の数は `resolveFrameCount` の試験で確かめ、CLI・MCP がこの関数を呼んでいることは、小さな時系列（10 ステップ）を実際に書き出して `frames_written` を見る試験で確かめる。毎回の `zig build test` で 10,000 を超えるフレームを描くことはしない。
    - MCP の時系列で `frames` を省くと、`frames_written` がステップ数（今の試験 `server.zig:5139-5146` を直したもの）。
    - GUI の `resolveGuiExport` がステップ 20,000 で `frame_count = 20,000` を返し、`validateConfig` を通る。
  - SC-010-2: 下の `grep` が何も出さない。
  - SC-010-5: 変える前に固定した APNG・Animated SVG のバイト列の定数（`research.md` 6 節）と一致する。書き先つき（ファイル）と書き先なし（`encodeApngAlloc`・`encodeAnimatedSvgAlloc`）の両方で同じ値。
  - SC-010-6: 権限の無いフォルダ（`chmod 555`）と `/dev/full` で、APNG・Animated SVG の CLI・MCP・GUI の文が EXP-020 の文と一致する（009 の SC-009-6 の試験と同じ作り）。
  - SC-010-7: `sequenceFramePath` の表（`data-model.md` 1.1）。本番の経路の確かめは下の `grep`。
  - SC-010-8: `checkFrameCount` の境目、途中の `SequenceNumberOverflow`、`sequenceNumbersFor` の境目、`keyframePositionDecimals` の表と、隣り合う位置が重ならないこと（`research.md` 4・5 節の値）。
  - SC-010-9: `sc009_13_*` の 8 件が今の値のまま。
  - SC-010-10: `frameState` を描かずに呼び、`research.md` 13 節の `N` で、`f64` の値が正しい値と一致し、`f32` の値（ターンテーブルは `clampState` の後）が正しい値から丸めの分しかずれず、単調（ターンテーブルは 1 周の折り返しを除く）であること。
  - SC-010-11: 断面スイープの `f32` の値が、`N = 2..10,000` のすべての `i` で main の式（試験の中に写したもの）と同じ（描かない）。
  - SC-010-9 のうちターンテーブル: 中身が変わることは受け入れた（spec の Clarifications）。`sc009_13_*` の 8 件（ターンテーブルは 3 フレーム）は変わらないことを確かめる。

```bash
# SC-010-2: 上限としての 10000 が残っていないか
grep -nE '\b10_?000\b' src/mcp/server.zig src/cli/commands.zig
grep -nE 'frame_count.*\b10_?000\b' src/export/video_exporter.zig

# SC-010-7: 連番の名前を作る書式が、ほかに残っていないか
grep -rnE 'frame_\{' src/
```

- 期待:
  - SC-010-2: 出た行に、`validateConfig`・CLI のフレーム数の決め方・MCP の範囲の検査・エラーの文・スキーマの行が無い（試験の中の値など、上限でない行は数えない。`contracts/cli-and-mcp.md` 4 節）。
  - SC-010-7: 出る行が `sequenceFramePath` の中だけ（試験の補助も、この関数を呼ぶ）。

---

## 3. 全体の確認（憲章 III・VI）

```bash
for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do
  run zig build -Dtarget="$t" || echo "FAILED: $t"
done
run sh -c 'for f in shaders/spv/*.spv; do spirv-val "$f" || echo "FAILED: $f"; done'
git status --short shaders/
docker run --rm --network none -v "$PWD":/work p3-dev bash -c 'cd /work && tools/ffmpeg/e2e.sh'
```

- 期待: 5 つのクロスビルドが終了コード 0。`spirv-val` がすべて通り、`git status --short shaders/` が空。`e2e.sh` は 009 の W5 と同じ件数（ok 47・FAIL 0）で通る。

---

## 4. CLI と MCP（US1・US3）

`p3-dev` の中で、ビルドしてから実行する。`<vtk>` は 1 ステップのデータ、`<pvd30>` は 30 ステップの時系列。

```bash
run sh -c 'zig build && P=./zig-out/bin/p3 \
  && $P export <vtk> -o /tmp/o/a.gif --software --mode turntable --frames 10001 --width 64 --height 64; echo "exit=$?" \
  ; $P export <vtk> -o /tmp/o/b.gif --software --mode turntable --frames 0; echo "exit=$?" \
  ; $P export <vtk> -o /tmp/o/c.gif --software --mode turntable --frames 4294967296; echo "exit=$?" \
  ; $P export <vtk> -o /tmp/o/s/ --software --mode turntable --frames 10000 --width 64 --height 64 \
  && ls /tmp/o/s | head -2 && ls /tmp/o/s | tail -1'
```

- かかる時間の見込み: `a.gif` と `s/` は、64x64 で 1 フレーム約 42ms（spec の Edge Cases）から、それぞれ約 7 分。
- 期待:
  - `a.gif`: `exit=0`、`frames_written` が `10001`。
  - `b.gif`: `error: export failed: InvalidExportConfig`、`exit=1`。
  - `c.gif`: `error: invalid --frames '4294967296'`、`exit=2`。
  - `s/`: `frame_00000.png`・`frame_00001.png`・…・`frame_09999.png`（5 桁）。

MCP は `p3 mcp --software` に 1 行ずつ JSON-RPC を送る（`initialize` → `p3_load_dataset` → 下の呼び出し）。

- `tools/list`: `p3_export_media` の `frames` が `{"type":"integer","minimum":1}`。
- `<pvd30>` を読み込み、`p3_export_media` `{"output_path": "/tmp/o/m.gif", "mode": "timeseries"}`: `frames_written` が `30`（main は `60`）。
- 同じく `{"output_path": "/tmp/o/n.gif"}`（`mode` なし。EXP-021 で `timeseries`）: `frames_written` が `30`。
- 同じく `{"output_path": "/tmp/o/t.gif", "mode": "turntable"}`: `frames_written` が `60`。
- `{"output_path": "/tmp/o/z.gif", "frames": 0}`: `isError: true`、`Export frames 0 out of range (must be >= 1)`。

---

## 5. 長い一度きりの試験（SC-010-3・SC-010-4）

`tools/export/long_frames.sh` を手で流す。毎回の `zig build test` には入れない。

- 流す場所: ホスト（`/usr/bin/time` で最大メモリを測るため。`p3-dev` には `time` が無い）。実行ファイルは、`p3-dev` で作った `zig-out/bin/p3` を `--software` で使う。2026-12-13 の測り方（spec の「調べたこと」）と同じ。
- 使う道具: `bash`・`/usr/bin/time`・`python3 -I`（ファイルの中のフレーム数を数える）。`ffmpeg`・`ffprobe` は使わない。
- 一時のフォルダは `mktemp -d` で作り、終わりに `rm -rf -- "${tmp:?}"` で消す。

```bash
tools/export/long_frames.sh memory   # SC-010-3。256x144 で 200・1,600 フレーム。数分
tools/export/long_frames.sh long     # SC-010-4。64x64 で 1,000・20,000 フレーム。約 1 時間
```

- `memory`（SC-010-3）: APNG・Animated SVG・GIF・連番PNG を、30x30x30 の格子の `--mode turntable` で 200 と 1,600 フレーム書き、それぞれの最大メモリ（`/usr/bin/time -f %M`）を出す。
  - 期待: APNG と Animated SVG の 2 つの差が、GIF・連番PNG の差と同じ程度（例: 10MB 以内）。main の APNG は約 29MB の差。
  - 判定が FAIL になった組だけ、その組（小さい数と大きい数）をもう一度測り、2 回目で判定する。出力には 1 回目と 2 回目の両方を書く（2026-12-14 に足した。同じ条件の 6 回で 1 回だけ約 37MB 多く出たことがあり、判定の幅 10MB を超えるため）。
- `long`（SC-010-4）: 同じ 4 形式を、64x64 で 1,000 と 20,000 フレーム書く。
  - 期待: どれも終了コード `0` で、`frames_written` が `20000`。
  - ファイルの中のフレーム数が 20,000: APNG は `acTL` のフレーム数と `fcTL` の数、GIF は画像の区切り（`0x2C`）の数（ブロックを順に読んで数える）、Animated SVG は `class="p3f"` の数、連番PNG はファイルの数。
  - 連番PNG の名前が `frame_00000.png`〜`frame_19999.png`。
  - ファイルが最後まで書けている（2026-12-14 に足した）: APNG は最後のチャンクが `IEND`、GIF は最後の 1 バイトが `0x3B`、Animated SVG は末尾が `</svg>`、連番PNG は各ファイルの最後のチャンクが `IEND`（全部を読まないときは、確かめた範囲を出力に書く）。フレームの数だけでは、途中で切れたファイルを見逃すため。
  - APNG・Animated SVG の 20,000 フレームの最大メモリが、1,000 フレームのときと同じ程度（例: 差が 10MB 以内）。
- 結果（各形式の最大メモリ・かかった時間・フレーム数）は、tasks.md の該当のタスクの行の末尾に書く。

---

## 6. 手で確かめること（GUI、WSLg の窓）

009 の確認と同じ方法で、WSLg（`DISPLAY=:0`）に p3 を出し、`tools/wslg/x11.py` の合成のクリックと窓の撮影で確かめる。座標は 009 の `quickstart.md` 6 節と同じ（モーダルの配置は変えない）。

```bash
X=tools/wslg/x11.py
DISPLAY=:0 ./zig-out/bin/p3 view <pvd10001> --software --width 1280 --height 800 &
python3 "$X" info
```

- `<pvd10001>` は、同じ `.vtk` を指すステップ 10,001 の `.pvd`。

1. `python3 "$X" resize 800 600` で窓を縮め、［書き出し］でモーダルを開き、GIF・「時系列」・大きさ「窓の大きさ」を選んで書き出す（「その他」の値は、キーを送る命令が無いので窓では打ち込めない。009 と同じ）。800x600 の 1 フレームの時間は 64x64 の実測から見積もれないので、10,001 フレームの書き出しにかかった時間を測って tasks.md に書く。
2. 書き出し中のカードを写し、「`<数> / 10001 フレーム`」が出ていることを見る。
3. 完了のモーダルが出ること（main の「書き出しに失敗しました: InvalidExportConfig」が出ないこと）を写して見る。
4. できた GIF のフレーム数が 10,001 であることを、5 節と同じ `python3 -I` の数え方で見る。

- p3 の終わりの出力が `validation_errors: 0` であることを見る（009 の W6 と同じく、`p3-dev` の中から WSLg に出す）。
- 確かめられなかったものは「未確認（理由）」として tasks.md に書く。
