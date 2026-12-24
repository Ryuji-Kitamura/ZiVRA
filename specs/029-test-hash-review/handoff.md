# 引き継ぎ: 027・028・029（2026-12-24 時点）

この文書は、作業を引き継ぐ人が、これまでの会話を読まなくても続けられるように書いた。「利用者」は、これまで範囲と方針を決めてきた人（リポジトリの持ち主）を指す。

## 1. 今の状態

issue #16・#18・#21・#32・#33・#36 を 3 つに分け、027 → 028 → 029 の順に積んで進めている。3 つとも push 済みで、PR はまだ作っていない。

- **027**（ブランチ `027-playback-worker-fixes`、先頭 `2ce1c92`、分岐元は master の `8d96b59`）: 再生と読み込みのワーカーの不具合。実装・査読・記録まで完了。試験は 974 件すべて通過（`8d96b59` は 933 件）。
- **028**（ブランチ `028-cli-mcp-time-fixes`、先頭 `c758b8e`、027 を取り込み済み）: CLI と MCP の時刻の不具合。実装・査読・記録まで完了。試験は 1,018 件すべて通過。
- **029**（ブランチ `029-test-hash-review`、分岐元は 028 の `c758b8e`）: 試験の見直しと、調べて見つけた不具合の直し。**spec と査読まで完了。コードは 1 行も変えていない。** plan はまだ無い。

027 と 028 の経緯と、わざと壊して確かめた結果は、それぞれの `specs/02*/tasks.md` の末尾の記録にある。029 で何を直すかは、同じフォルダの [spec.md](spec.md) にある。

## 2. 次にやること

1. 3 の答え待ち 2 つを利用者に決めてもらい、`spec.md` に入れる。
2. 029 の plan → tasks → implement を進める（`.claude/skills/` の speckit の手順）。
3. 027 → 028 → 029 の順に PR を作ってマージする（9）。027 と 028 は、029 を待たずに PR にできる。

speckit の台本は `.specify/feature.json` で対象のフォルダを知る。このファイルは git の追跡外なので、clone したら作る。

```
echo '{"feature_directory":"specs/029-test-hash-review"}' > .specify/feature.json
```

## 3. 答え待ち

どちらも、これまでの担当は案 A で進めたいと利用者に伝えてあり、返事はまだ無い。くわしい調べは `spec.md` の「調べたこと」の 8 にある。

### 3-1. レガシー VTK（`.vtk`）の時刻が、ほかの形式とそろわない

`.vtk` にバイナリの `float` で書いた 0.1 と、`.vtu` に Float64 で書いた 0.1 が、別の時刻になる。2 ステップのはずが 4 ステップになり、時刻も「t = 0.10000000149011612」と出る。`src/parse/vtk_legacy.zig` の読み込みが、時刻が Float32 だったことを伝えないため。

- 案 A: 029 で直す。
- 案 B: 029 では直さず、issue にする。

案 A なら、FR-023・US8・SC-013・Edge Cases（1.0000000409184788e35 の項目）・FR-011・FR-025・Clarified を直す。今ある試験のレガシー VTK の時刻はどれも `double` なので、`float` の試験を足す（`handoff/data/legacy-f32` が使える）。

### 3-2. 断面の色が、カラーバーの色と違う

原因は 2 つある。

- 描くときに、平面から 0.03 以内の所を淡い黄色に寄せる（`shaders/mesh.frag` 120 行目）。切り終えた面は全体が平面の上にあるので、面全体が淡い黄色になる。画面と書き出しの両方で起きる。
- データが 1 つの `zvr export` は、切り口だけの値の範囲で色を付ける。値が 0〜7 の立方体で切り口が 2〜5 のとき、PNG のカラーバーは 0〜7 なのに、断面は 2〜5 を端から端までとして塗る。画面と、画面からの書き出しでは起きない。

案は 2 つ。

- 案 A: 029 で両方直す。淡い黄色をやめ、`zvr export` の範囲を画面と同じ 0〜7 にする。`vector` の SVG は今、色もカラーバーの数字も 2〜5 でそろっているが、これも 0〜7 にする。
- 案 B: 色は今のままにし、断面が消える不具合（US9）だけを直す。

`spec.md` は今、案 B の内容で書いてある。案 A なら、次を直す。

- Clarified、調べたことの 8 の 5 つ目、US9 の 5、FR-007・FR-011・FR-024・FR-025、SC-005・SC-006・SC-014、Assumptions
- 固定値 `sc009_13_slice_sweep_gif` は取り直しになる。淡い黄色も含めて断面の設定を外した写しで全試験を流すと、落ちたのはこの 1 個だけだった。色の範囲をそろえたときにほかの固定値が変わるかは、流していない。

## 4. 利用者が決めたこと（変えるときは利用者に聞く）

- 029 に #18 も入れる。先読みが上限を超えたときの無駄だけは #17 に残す。
- 文字の出力の固定値 10 個は全部、期待する文との比較に替える。画像に重ねる HUD の 3 項目の試験も足す。残りの固定値 85 個は値を変えない。
- 直す試験の名前とコメントは、事実と違うものだけ。「green in T049」のような作業の印は残す。
- 029 で直す製品の不具合は、並べて比較の空の枠（US7）、極端な Float32 の時刻（US8）、断面が位置によって消えること（US9）の 3 つ。ほかに見つけたら、直す前に聞く。
- 028 の次の 3 つは今のままにする: 隠して選んでいるレイヤーが読めないと MCP はエラーになる、`--layer` なしの `--time-sync` は警告を出さない、`timeline_time` を渡す 2 か所を守る試験は足さない。
- Quint は CI に入れず、手元で `tools/quint-check.sh` を流す。ファジングも CI に入れない。
- 新しい候補や不具合は GitHub Issues で管理する。`specs/backlog.md` は過去の記録。
- リリースは保留。`CHANGELOG.md` には 026〜028 の分をまだ書いていない。また、014 の名前の変更は v0.1.0 に入っているのに `[Unreleased]` に載っているので、リリースのときに直す。

## 5. 環境と試験の流し方

開発用の Docker イメージは `tools/devenv/Dockerfile` で作る。これまで使っていたのは Zig 0.17.1・Quint 0.35.0 のイメージ。

```
docker build -t zvr-dev --build-arg UID="$(id -u)" --build-arg GID="$(id -g)" tools/devenv
docker run --rm --memory=4608m -v "$PWD":/work zvr-dev zig build test --summary all
```

- 箱 1 つのメモリは 4.5GiB 要る。3.5GiB では試験のコンパイルが強制終了された。メモリの少ない PC で、箱を同時にいくつも立てない（約 10GB の PC で止まったことがある）。
- `-Dtest-filter="..."` で試験を絞れる。指定できるのは 1 つだけで、`src/main.zig` の試験の束には効かない（FR-020 で直す）。
- 前に通った束は `cached` と出て、流れない。全部を流した件数を示すときは、合計（1,018 件）と実際に流れた数を分けて書く。
- ファジングは `zig build test -Dtest-filter=fuzz --fuzz=5K`（22 秒）。落ちても終了コードは 0 なので、出力を読む（FR-019 で直す）。
- 完了の条件は、全試験・`zig fmt --check`（自分が触った行）・5 ターゲットのクロスビルド（`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`）。

## 6. `handoff/` の中身

029 の plan と実装で使う材料。差分はどれも `c758b8e` に `git apply` で当たる。製品にも試験にも含めないもので、029 の PR を出す前に、`handoff/` とこの文書を消すかを決める。

### 試験の下書き

- `draft-tests-issue18.patch`: #18 の試験の下書き 11 本（名前は `s18-` で始まる）。`c758b8e` で流すと 8 本が通り、次の 3 本は落ちる。落ちるのは下書きの誤りではない。
  - `s18-1 ... a cache of 2.0 steps`: 先読みの無駄（#17）。読み込みが 12 回から 16 回に増える。029 では試験を足さない（FR-013）。
  - `s18-4c` と `s18-4d`: HUD にファイルの名前とステップの数が出て、比べる相手と違うため。HUD を消した `s18-4a`・`s18-4b` は通る（FR-016）。

### わざと壊す差分

どれも、いくつかの壊し方をまとめて入れてある。SC-001・SC-002・SC-004 を確かめるときは、1 つずつに分けて当てる。

- `break-help-and-tools-list.patch`: US1 の 1〜4（`--help` の `--time-sync`、`zvr_configure_comparison` の `time_sync` と説明文）。`time_sync` の選べる値から `time` だけを消す壊し方は入っていない。
- `break-values-and-guides.patch`: US1 の 5（空の `device:`、負の `elapsed_ms:`）と、US1 の 6 のうち `--grid-floor`・`--bounding-box`・`grid_floor`・`bounding_box`。
- `break-guarded-items.patch`: US1 の 6 の残り（`--ffmpeg-fallback`・`--preset` の `fit`・`ffmpeg_fallback`）。
- `break-hud.patch`: US3 の 3 つ（カラーバーの数字の上下、軸の色、ステップの番号）。
- `break-stale-seek-all.patch`・`break-stale-seek-late.patch`: 古い要求かどうかを確かめる 4 か所を全部外すものと、解析のあとの 2 か所だけを外すもの（SC-008）。

### 断面を測る試験とデータ

- `measure-cut-gui.patch`: 画面の描画の処理で断面を測る試験 2 本。`-Dtest-filter="029-measure"` で流す。落ちる試験ではなく、測った値を出力に書く。値を標準エラーに出すので、通っても末尾に `failed command:` の行が出る。終了コードが 0 なら通っている。
- `data/early`・`data/late`: 時刻 0・1・2 と、時刻 1・2 の四面体。
- `data/a`・`data/far`: x が 0〜1 と 3〜4 の四面体（時刻 0・1・2）。
- `data/points-random.csv`・`data/points-grid.csv`: ばらばらに置いた 3,002 個の点と、41 列に並べた点。
- `data/legacy-f32`・`data/vtu-f64`: 時刻 0.1・0.2 の、バイナリの `float` のレガシー VTK と、Float64 の VTU。

## 7. 不具合の再現のしかた

箱の中で `zig build --prefix /tmp/o` のあと、`handoff/data` で流す。`Z=/tmp/o/bin/zvr` とする。下の値は、2026-12-24 に `c758b8e` で流したもの。

**並べて比較の空の枠（US7）**

```
T="--time-var TimeValue --time-sync time --width 480 --height 200 --software --no-hud --no-compare-hud --step 0"
$Z export early --layer late --layout side-by-side $T -o /tmp/pane.png
$Z export far --layer a --layout side-by-side $T --slice-axis x --slice-pos 0.15 -o /tmp/pane-cut.png
```

- 1 つ目: `early` が 2 枠ぶんに広がる。正しくは、左の枠の中だけに描かれ、右の枠は空。
- 2 つ目: `a` の切り口が、`far` の札がある左の枠に出る。正しくは、右の枠に出る。`a`・`far` の順で並べると、今も偶然に自分の枠の中に描かれるので、この順で確かめる。

**断面が消える（US9）**

```
$Z export a --mode slice-sweep --frames 40 --slice-axis x --format png-seq --width 160 --height 120 --software --no-hud -o /tmp/cut.png
$Z export points-random.csv --slice-axis x --slice-pos 0.3 --point-size 3 --width 640 --height 480 --software --no-hud -o /tmp/points.png
$Z export points-random.csv --slice-axis x --slice-pos 0.3 --point-size 3 --width 640 --height 480 --software --no-hud --svg-mode vector -o /tmp/points.svg
```

- 1 つ目: 40 枚のうち 16 枚が背景だけになる。うち 2 枚は面が無いか 1 画素より小さい位置なので、不具合として数えるのは 14 枚（SC-014）。
- 2 つ目と 3 つ目: SVG の点 61 個のうち、PNG に描かれるのは 32 個。
- 画面の描画の処理（`measure-cut-gui.patch`）: 立方体の 40 か所のうち、x 軸と y 軸で 4 か所ずつ消える。z 軸は 0。

**断面の色（3-2）**: `measure-cut-gui.patch` の 2 本目。画面からの書き出しは画面と 0 画素の差、`zvr export` は 2,362 画素の差（最大 25／255）。

**レガシー VTK の時刻（3-1）**

```
$Z export legacy-f32 --layer vtu-f64 --time-var TimeValue --time-sync time --width 320 --height 240 --software --step 0 --svg-mode vector -o /tmp/t.svg
```

SVG の見出しが「step 1/4」になる。`vtu-f64` どうしでは「step 1/2」。

## 8. 029 の実装で気をつけること

- ステップの番号は、CLI の `--step` と MCP では 0 から、画面と書き出した画像の文字では 1 から数える。
- 断面が消えるのは、CPU で切り終えた面を `shaders/mesh.frag` 48 行目がもう一度切るため。断面の設定ごと外すと消えなくなるが、120 行目の淡い黄色も一緒に消えて色が変わる。3-2 が案 B なら、切るのだけをやめる区別がシェーダーか描画の設定に要る。
- 切り終えた形を描く道は 2 つ: 画面（`src/studio/studio_host.zig` 11388 行目の前後）と、`src/media/frame_render.zig`（429・575 行目の前後）。後者は `zvr export`・画面からの書き出し・MCP の `zvr_export_media` が通る。
- MCP の `zvr_render_snapshot` と `zvr view --headless` は、切っていない形を渡して描くときに切る。この 2 つの画像は変えない（FR-024）。
- 枠を分けているのは `src/render/vk_context.zig` 2041〜2052 行目。開始前の層と隠した層が、同じ形で渡ってくる。
- `src/ui/toolbar_model.zig` 37 行目のコメントが指す「番号で押す試験」が今どこにあるかは、まだ見つけていない。plan で調べる。

## 9. PR とマージ

- 027 → 028 → 029 の順にマージする。028 は 027 のコミットを、029 は 028 のコミットを含む。前の PR が残っている間は、base を前のブランチにすると差分がその feature の分だけになる（026 の PR #38 と同じ形）。
- 027 の PR: #32・#33・#36 を閉じる。#16 は 2 つ目と 3 つ目だけなので、参照にする。
- 028 の PR: #16 の残り（1・4・5 つ目と「細かい食い違い」3 つ）。027 とあわせて #16 を閉じられる。
- 029 の PR: #21 と #18 を閉じる。#18 のうち先読みの無駄は #17 に残ることを書く。
- CI は PR と master への push で流れる。027〜029 のブランチは、GitHub の CI をまだ通っていない。
- PR の作成・マージ・issue への書き込みは、これまで、そのつど利用者に聞いてから行ってきた。

## 10. 確かめていないこと

- 窓を開いた実際の画面での、断面が消える位置と空の枠（描画の処理を試験から呼んで確かめた）。
- GPU のある PC・Windows・macOS での見え方。手元はソフトウェア描画（llvmpipe）だけ。実機の確かめ待ちは #27 にまとめてある。
- 並べて比較で枠の幅を変えたときの崩れ（US7 の 7）と、MCP の応答の極端な時刻（US8 の 3）。どちらもコードを読んで確かめた。
- 点が 0 個のデータの断面。
- `tools/devenv/Dockerfile` からのイメージの作り直し。これまでのイメージは 2026-12-12 に作ったもので、Quint と spec-kit は、作った時点の最新版が入る。
