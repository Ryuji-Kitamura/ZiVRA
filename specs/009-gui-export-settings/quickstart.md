# Quickstart: GUI の書き出しの設定と書き出しの扱いのそろえ（`009-gui-export-settings`）

**Spec**: `specs/009-gui-export-settings/spec.md`

実装の後に、009 が動いていることを確かめる手順。型と決まりは `data-model.md` と `contracts/` を見る。

---

## 0. 準備

- Docker イメージ `p3-dev:latest`（Zig 0.17.1、quint、ffmpeg、llvmpipe）。
- コマンドは、リポジトリの直下で実行する。
- データ: 時系列（2 ステップ以上）の `.pvd` と、1 ステップの `.vtk`。三角形が 25,000 を超えるサーフェスのメッシュ（SVG の上限の確認用）。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm -v "$PWD":/work -w /work p3-dev:latest "$@"; }
```

---

## 1. 形式検証（憲章 III）

009 は新しい Quint のモデルを足さない（plan の「Quint のモデルの要否」）。008 のモデルが今のまま通ることだけを確かめる。

```bash
run quint typecheck specs/008-export-progress-ui-scale/export_progress.qnt
run quint run --invariant=allInvariants --max-samples=100000 --max-steps=40 specs/008-export-progress-ui-scale/export_progress.qnt
```

- 期待: `typecheck` はエラーなし。`run` は `[ok] No violation found`。
- これは手元の早い確認。完了のゲートは tasks の T057（5 つのモデルすべての `typecheck`・`run`・`verify`）。

---

## 2. 自動試験（SC-009-1〜SC-009-13）

```bash
run zig build test --summary all
```

- 期待: すべて通る。Vulkan の `validation_errors: 0`。
- 009 で足す試験が確かめること。
  - SC-009-1: GUI の経路（`resolveGuiExport` → `exportMedia`）で、窓 1280x720 のまま、よく使う 4 つと「その他」の 64x64・7680x4320 の PNG・SVG の大きさが選んだ大きさになり、偽の ffmpeg に渡る大きさの引数が選んだ大きさになる。MP4 の実際の大きさは、本物の ffmpeg・ffprobe を使う `tools/ffmpeg/e2e.sh` で確かめる（analyze の段階の利用者の判断）。
  - SC-009-2: 「その他」に `10`・`9999` を入れて確定すると `64`・`7680`（幅）、`64`・`4320`（高さ）になる。
  - SC-009-3: `contracts/export-modal.md` 5 節の組み合わせで、部品が収まり重ならず、ラベルが省略されず、選択状態が 1 つ。
  - SC-009-4: クリック 2 回で 1920x1080 の書き出しの要求が返る。
  - SC-009-5: 3 つの種類のフレーム数と、各フレームのステップ・向き・断面の位置が、CLI の同じ指定と一致する。`effectiveAnimMode` の全組み合わせ（`data-model.md` 1.4）。
  - SC-009-6・SC-009-7: 権限の無いフォルダ・空きの無いファイルシステム（小さな tmpfs）・作れない親フォルダ（途中がファイル）で、4 つの入口の文が `contracts/cli-and-mcp.md` 3 節と一致する。作れる親フォルダは作られる。
  - SC-009-8: 上限を超えるメッシュの `vector` でベクターの SVG と警告。上限以内の `vector` と、上限を超える `auto` は、今と同じバイト列で警告なし。
  - SC-009-9〜SC-009-11: `resolveOutputPlan` の全組み合わせ（`contracts/cli-and-mcp.md` 1 節）。
  - SC-009-12: MCP の応答の 3 項目が入る条件。
  - SC-009-13: `mode` を指定した CLI・MCP の書き出しの画素が、009 の前と同じ。

---

## 3. クロスビルド（憲章 VI）

```bash
for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do
  run zig build -Dtarget="$t" || echo "FAILED: $t"
done
```

- 期待: 5 つとも終了コード 0。

---

## 4. CLI（US3〜US5）

`p3-dev` の中で、ビルドしてから実行する。`<pvd>` は 10 ステップの時系列、`<vtk>` は 1 ステップのデータ、`<big>` は三角形が 25,000 を超えるメッシュ。

```bash
run sh -c 'zig build && P=./zig-out/bin/p3; mkdir -p /tmp/o/dir \
  && $P export <pvd> -o /tmp/o/a.mp4 && ffprobe -v error -count_frames -show_entries stream=nb_read_frames -of csv=p=0 /tmp/o/a.mp4 \
  && $P export <vtk> -o /tmp/o/b.gif \
  && $P export <pvd> -o /tmp/o/dir/ && ls /tmp/o/dir | head -3 && ls -d /tmp/o/dir_frames 2>&1 \
  ; $P export <pvd> -o /tmp/o/c.xyz; echo "exit=$?" \
  ; $P export <big> -o /tmp/o/v.svg --svg-mode vector; echo "exit=$?"'
```

- 期待:
  - `a.mp4`: 成功し、フレーム数が 10（`timeseries`、フレーム数はステップ数）。
  - `b.gif`: 成功（`turntable`、60 フレーム）。
  - `dir/`: `dir` の中に連番PNG ができ、`dir_frames` は無い（`ls` がエラー）。
  - `c.xyz`: `error: export failed: 出力の拡張子から形式を決められません: /tmp/o/c.xyz（UnknownOutputExtension）。--format で形式を指定してください。` と出て `exit=1`。
  - `v.svg`: `warning: ベクターの要素数（…）が上限（25,000）を超えています。…` と出て `exit=0`。SVG に `<image` が無い。

権限の無い保存先（コンテナの中で一般の利用者として実行する）。

```bash
docker run --rm -u 1000:1000 -v "$PWD":/work -w /work p3-dev:latest sh -c './zig-out/bin/p3 export <pvd> -o /root/x.png; echo "exit=$?"'
```

- 期待: `error: export failed: 保存先に書き込む権限がありません: /root/x.png（AccessDenied）` と `exit=1`（エラー名は環境により `PermissionDenied` のこともある）。

---

## 5. MCP（US3〜US5）

`p3 mcp --software` に 1 行ずつ JSON-RPC を送る（`initialize` → `p3_load_dataset` → 下の呼び出し）。

- `p3_export_media` `{"output_path": "/tmp/o/m.mp4"}`（`mode` なし）: 成功。応答に `fallback_reason`（`none`）・`encoder`・`codec` が入り、`svg_used_mode` は無い。
- `p3_export_media` `{"output_path": "/tmp/o/m.xyz"}`: `isError: true`、`p3_export_media failed: 出力の拡張子から形式を決められません: /tmp/o/m.xyz（UnknownOutputExtension）。format で形式を指定してください。`
- `p3_render_snapshot` `{"save_path": "/tmp/o/new/dir/s.png"}`: 成功し、`/tmp/o/new/dir` が作られる。
- `p3_export_media` `{"output_path": "/tmp/o/v.svg", "svg_mode": "vector"}`（`<big>` を読み込んで）: `svg_used_mode` が `vector`、`warnings` に上限の警告。
- `p3_export_media` `{"output_path": "/tmp/o/s", "mode": "slice_sweep", "format": "png-seq"}`: 成功（綴りの受け付け）。

---

## 6. 手で確かめること（GUI、WSLg の窓）

008 の確認と同じ方法で、WSLg（`DISPLAY=:0`）に p3 を出し、合成のクリックと窓の撮影で確かめる。道具は `tools/wslg/x11.py`（2026-12-13 の 008 の確認で使ったものを、009 の tasks でリポジトリに入れる）。命令は `info`・`shot <png>`・`sclick <x> <y>`・`resize <w> <h>`。キーを送る命令は無いので、「その他」の打ち込みは 2 節の自動試験で確かめる。

```bash
X=tools/wslg/x11.py
DISPLAY=:0 ./zig-out/bin/p3 view <pvd> --software --width 1280 --height 800 --ffmpeg dist/ffmpeg/x86_64-linux/ffmpeg &
python3 "$X" info
```

座標は窓の中の位置（1280x800、拡大率 1.0）。`contracts/export-modal.md` から計算したもの。まず ［書き出し］ を押してモーダルを開き、`shot` で写して位置が合っているかを見てから使う。

- カード: 左上 (300, 107)、幅 680、高さ 586。
- 形式: PNG (468, 178)、GIF (611, 212)、MP4 (468, 246)、SVG (896, 178)。
- 動き: 時系列 (460, 288)、ターンテーブル (586, 288)、断面スイープ (712, 288)。
- 大きさ: 窓の大きさ (484, 324)、1280 × 720 (620, 324)、1920 × 1080 (719, 324)、2560 × 1440 (818, 324)、3840 × 2160 (917, 324)、その他 (436, 360)。
- ［書き出し］: フッターの右から 2 つ目（写した画面で位置を確かめる）。

### 6.1 大きさ（US1）

1. モーダルを開いて写す。大きさの行に「窓の大きさ（1280 × 800）」と 4 つの大きさが 1 段に、「その他」が 2 段目に並び、「窓の大きさ」だけが選択状態であることを見る。ラベルが切れていないこと、ほかの行と重なっていないことを見る。
2. PNG を選び、「1920 × 1080」を押して写す。選択状態が「1920 × 1080」だけに移ることを見る。［書き出し］を押す。できた PNG の大きさが 1920x1080 であることを `file` か `ffprobe` で見る。窓の大きさは 1280x800 のまま。
3. もう一度モーダルを開き、「1920 × 1080」が選ばれたままであることを見る。
4. 「その他」を押して写す。「幅」「高さ」の欄に 1920・1080 が入り、範囲「幅 64〜7680・高さ 64〜4320」が出ることを見る。
5. 「窓の大きさ」を選んだまま `python3 "$X" resize 1000 640` で窓を縮め、モーダルを写す。ラベルが「窓の大きさ（1000 × 640）」に変わることを見る。
6. `resize 800 600` にして写す。モーダルのすべての部品が窓に収まり、重ならないことを見る。
7. `resize 960 540` にして写す（拡大率 1.0 なので論理も 960x540。1920x1080 を 200% にしたときと同じ論理の大きさ）。部品が重ならず、切れず、フッターの［書き出し］が窓の中にあることを見る。

### 6.2 動き（US2）

1. MP4 を選んで写す。「時系列」「ターンテーブル」「断面スイープ」が並び、「時系列」が選択状態であることを見る。PNG を選ぶと、選択肢の代わりに「静止画は、今のステップを 1 枚書き出します」が出ることを見る。
2. GIF を選び、「ターンテーブル」を押して書き出す。できた GIF が 60 フレームで、カメラが 1 周することを、`ffprobe` のフレーム数と、最初・真ん中のフレームを PNG に取り出して見る。
3. 断面パネルで軸を `y` にし、断面を OFF にする。「断面スイープ」で GIF を書き出す。断面が端から端へ動く 60 フレームであることを見る。書き出しの後、画面の断面が OFF のままであることを見る。
4. 1 ステップの `<vtk>` で p3 を開き直し、MP4 のモーダルを写す。「時系列」が Disabled で、「ターンテーブル」が選択状態であることを見る。

### 6.3 失敗と警告（US3・US4）

1. 保存先を書き込みの権限の無いフォルダ（例: `chmod 555` にしたフォルダ）にして書き出す。「書き出し失敗」のモーダルに「保存先に書き込む権限がありません: <パス>（AccessDenied）」が出ることを写して見る。［閉じる］で設定に戻れることを見る。
2. `<big>` を開き、SVG・「ベクター」で書き出す。完了のモーダルに、パスの下に 3 行の警告が出ることを写して見る。

- p3 の終わりの出力が `validation_errors: 0` であることを見る。
- WSLg（X11）は拡大率 1.0 なので、拡大率 1.25・1.5・2.0 の配置は 2 節の自動試験で確かめる。Windows の実機で動かせないとき（スマートアプリコントロール）は、拡大率 125% の見た目を「未確認（理由）」として tasks.md に書く。
