# Quickstart: 書き出しの進み具合と表示の拡大率（`008-export-progress-ui-scale`）

**Spec**: `specs/008-export-progress-ui-scale/spec.md`

実装の後に、008 が動いていることを確かめる手順。型と決まりは `data-model.md` と `contracts/` を見る。

---

## 0. 準備

- Docker イメージ `p3-dev:latest`（Zig 0.17.1、quint、ffmpeg、llvmpipe）と `p3-ffmpeg-build:latest`（`tools/ffmpeg/Dockerfile`）。
- コマンドは、リポジトリの直下で実行する。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm -v "$PWD":/work -w /work p3-dev:latest "$@"; }
```

---

## 1. 形式検証（憲章 III）

`quint verify` は `_apalache-out/` を作る（`.gitignore` 済み）。

```bash
run quint typecheck specs/008-export-progress-ui-scale/export_progress.qnt
run quint run --invariant=allInvariants --max-samples=100000 --max-steps=40 specs/008-export-progress-ui-scale/export_progress.qnt
run quint verify --invariant=allInvariants --max-steps=20 specs/008-export-progress-ui-scale/export_progress.qnt
```

- 期待: `typecheck` はエラーなし。`run` と `verify` は `[ok] No violation found`。`verify` は 5 分ほどかかる。
- モデルが目的の状態に届くことの確認（どれも `[violation]` になれば正しい）。

```bash
for w in witnessNoSuccess witnessNoFallbackSuccess witnessNoFailure witnessNoDeferredClose witnessNoFullQueue witnessNoLateInput; do
  run quint run --invariant="$w" --max-samples=200000 --max-steps=40 specs/008-export-progress-ui-scale/export_progress.qnt | grep -E '^\[(ok|violation)'
done
```

---

## 2. 自動試験（SC-008-1〜SC-008-6）

```bash
run zig build test --summary all
```

- 期待: すべて通る。Vulkan の `validation_errors: 0`。
- 008 で足す試験が確かめること（一覧は `research.md` の 7 節）。
  - SC-008-1: 60 フレームの書き出しで、カードの数が 1 ずつ増えて「60 / 60」で終わる（試験用の時計）。
  - SC-008-2: 書き込みの側をわざと待たせても、フックの呼ばれる間隔が 0.5 秒を超えない。
  - SC-008-3: 注意書きが、文面そのものと一致する。
  - SC-008-4: 拡大率 1.25・1.5・2.0 で、部品の矩形が 1.0 の拡大率倍（誤差 1 物理ピクセル以内）、グリフが整数の物理ピクセル、部品の中心のクリックが当たる。
  - SC-008-5: 拡大率 1.0 の頂点が、008 の前と同じ。
  - SC-008-6: GUI の拡大率が 1.0 でも 1.25 でも、書き出した PNG の画素が一致する。
  - 進み具合のフックの有無で、書き出したファイルのバイトが一致する。

---

## 3. クロスビルド（憲章 VI）

```bash
for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do
  run zig build -Dtarget="$t" || echo "FAILED: $t"
done
```

- 期待: 5 つとも終了コード 0。

---

## 4. 注意書きの文面（US2）

```bash
run sh -c 'zig build && ./zig-out/bin/p3 export <時系列のデータ> -o /tmp/h264.mp4 --codec h264 2>/tmp/h264.err; cat /tmp/h264.err'
```

- 期待: 標準エラーに次の 1 行が出て、後ろに特許の文が続かない。

```text
warning: H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。
```

- 同梱の ffmpeg を使う通しの試験: `tools/ffmpeg/e2e.sh`（`dist/ffmpeg/x86_64-linux/ffmpeg` が要る）。

---

## 5. ビルドの道具の確認（US4・SC-008-7）

道具が無い環境（`p3-dev` には mingw・`nasm`・`cmake` などが無い）。リポジトリを読み取り専用で渡し、何も作られないことも見る。

```bash
docker run --rm -v "$PWD":/work:ro -w /work p3-dev:latest tools/ffmpeg/build.sh x86_64-windows; echo "exit=$?"
```

- 期待: 「足りない道具: x86_64-w64-mingw32-ar（パッケージ: mingw-w64）」のような行が、足りない道具の数だけ出て、`exit=3`。ダウンロードは始まらない。

道具がそろっている環境（`p3-ffmpeg-build`）。

```bash
docker run --rm -v "$PWD":/work -w /work p3-ffmpeg-build:latest tools/ffmpeg/build.sh x86_64-windows
```

- 期待: 今と同じようにビルドが進み、`dist/ffmpeg/x86_64-windows/ffmpeg.exe` ができる。

---

## 6. 手で確かめること（GUI）

### 6.1 書き出しの進み具合（US1）

1. 60 フレームの時系列のデータを開き、［書き出し］で MP4 を選んで実行する。
2. カードに、進捗バー、「12 / 60 フレーム」のような数、動き続ける印が出て、進むことを見る。
3. 書き出しの途中で、窓をほかの窓の後ろから前へ出す。すぐに描き直されることを見る。
4. 最後に「仕上げ中...」が出て、印が回り続け、「書き出し完了」に移ることを見る。
5. 書き出しの途中で窓の × を押す。書き出しが終わってから窓が閉じ、ファイルができていることを見る。
6. PNG（静止画）でも同じカードが出て、「書き出し完了」に移ることを見る。

### 6.2 表示の拡大率（US3）

1. Windows の表示の拡大率を 125% にして p3 を開く。ツールバー・カード・文字が、100% のときの 1.25 倍の大きさで、にじまずに出ることを見る。
2. ボタン・スライダー・ファイルの行をクリックし、カーソルの下の部品が反応することを見る。
3. 拡大率の違う画面へ窓を移し、移った先の拡大率で描き直されることを見る。
4. 125% のまま PNG を書き出し、HUD の大きさが 100% のときの書き出しと同じことを見る。

- Windows の実機で動かせないとき（スマートアプリコントロールが署名の無い exe を止める）は、6.1 の 3 と 6.2 を「未確認（理由）」として tasks.md に書く（spec の Assumptions）。Linux（X11）は拡大率 1.0 なので、6.2 は確かめられない。
