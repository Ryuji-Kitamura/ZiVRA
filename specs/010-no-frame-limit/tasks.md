# Tasks: 書き出しのフレーム数の上限を無くす（`010-no-frame-limit`）

**Input**: `specs/010-no-frame-limit/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/`（`cli-and-mcp.md`・`output-files.md`）・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。Quint のモデルは足さず、今の 5 つのモデルも直さない（plan の「Quint のモデルの要否」）。

**Tests**: 要る。SC-010-1〜SC-010-9 と FR-001〜FR-012 の確かめ方を、実装より先に置く（末尾の対応表）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] [担当] 説明（ファイルのパス）。根拠: FR・SC・契約の節`。`[P]` は並べて進めてよいもの。`[US1]` は spec のユーザーストーリー（US1 10,000 を超えるフレームを丸めずに書き出す、US2 長い APNG・Animated SVG をメモリを使い切らずに書き出す、US3 10,000 枚以上の連番PNG を名前の順に並べられる）。準備・基礎・最後の段には付けない。
- 担当（同じファイルを 2 つの担当が直さない）。
  - [書き出し]（Opus）: `src/export/video_exporter.zig` だけ。
  - [APNG]（Opus）: `src/export/apng_writer.zig` だけ。
  - [SVG]（Opus）: `src/export/svg_writer.zig` だけ。
  - [CLI・MCP]（Opus）: `src/cli/commands.zig` と `src/mcp/server.zig`。
  - [GUI接続]（Opus）: `src/render/vk_context.zig` だけ。この feature では試験の補助と試験だけ（本番のコードは変えない）。
  - [画面]（Opus）: `src/ui/studio_overlay.zig` だけ。この feature では試験だけ（本番のコードは変えない）。
  - [小変更]（Sonnet）: `tools/export/long_frames.sh`（新規）と、`specs/current/spec.md` への書き写し。
  - [指揮者]（メインのセッション）: 変える前の件数の控え（T004）、検証の段 W2〜W5 の実行と結果の記録、長い試験（T046）、WSLg の窓の確認（W6）、未確認の欄、現行仕様への書き写しの確かめ。仕様・plan の食い違いの判断。W2〜W5 は subagent に任せず、背景のコマンドで 2〜3 本ずつ同時に流す。コードは直さない。
  - [simplify]（Opus。実装の担当とは別）: Phase 8 だけ。実装がすべて終わってから、変更全体に 1 回かける。その間、ほかの担当は手を止める。
  - [improve]（Opus。実装の担当とは別）: Phase 9 の案出しだけ。コードは書き換えない。
  - [査読]（Fable。作り手とは別の新しい Fable）: Phase 9 の improve-code の案の査読だけ。渡すのは、範囲（010 で足した・変えた行）・コード・仕様（`spec.md`・`plan.md`・`contracts/`）だけで、指揮者や作り手の判断は渡さない。
  - [converge]（Opus。実装に関わっていない新しい Opus）: Phase 12 の converge だけ。
- 試験を書くタスクは、実装のタスクより前に置く。型・関数の宣言と仮の実装を先に置いて試験を赤（失敗）にし、実装で緑にする。ただし「今のコードで緑のはず」と書いたもの（変わらないことの固定）は、赤にならなくてよい。
- 作業ツリーは担当の間で共有する。コンパイルが通らない状態で手を離さない（「赤でよい」は、実行時に失敗する試験のこと）。ほかの担当の赤い試験は、試験の名前で見分ける。
- ビルド・試験・quint は Docker の `p3-dev:latest` で行う（ホストには zig も quint も無い）。長い試験（T046）だけは、最大メモリを `/usr/bin/time` で測るためホストで流す（`quickstart.md` 5 節）。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm --user 1000:1000 -v "$PWD":/work -w /work -v p3-010-cache:/work/.zig-cache -v p3-010-gcache:/gcache -e ZIG_GLOBAL_CACHE_DIR=/gcache p3-dev:latest "$@"; }
```

- 試験は uid 1000 で流す（root では chmod が効かず、権限の試験が「未確認」を出して飛ばされる。009 の W2 の教訓）。キャッシュのボリュームが root 所有なら、先に `docker run --rm --user 0 -v <ボリューム>:/c p3-dev:latest chown 1000:1000 /c` で持ち主を直す。zig は流した結果をキャッシュするので、流し直しを強いるときは新しいボリュームを使う。
- コミットはしない。試験が赤のまま次の段へ進まない。
- `data-model.md` の項目を使うタスクは、`data-model.md` の `Entity.field` で名前を挙げる。文書にある制約（範囲・桁数・列挙）はタスクに書き写さず、文書に従う。
- 試験の補助を直すタスク（T010〜T012）は、他の人が移しただけのコード・試験を書き換えない。`research.md` 7 節で、対象の 8 か所はどれも p3 の作業で足したもので、他の人の手によるものは無いと確かめてある。
- 長い試験を除き、毎回の `zig build test` で 10,000 を超えるフレームを描かない。大きな値は、描かない関数（`resolveFrameCount`・`validateConfig`・`sequenceFramePath`・`checkFrameCount`・`keyframePositionDecimals`）の境目の試験で確かめる。

## 受け渡しの約束

担当の間で受け渡す名前・引数。`data-model.md`・`contracts/` にあるものはそれに従う（命名は実装のときに合わせてよい。変えたら受け取る担当に知らせる）。

### 1. [書き出し] が出すもの（`src/export/video_exporter.zig`）

- Phase 2（T006）で宣言と仮の実装を先に出す。実装は T013・T018。
  - `sequenceFramePath(buf, dir, total_frames, frame_idx)`（`data-model.md` 1.1）。仮の実装は 4 桁固定。
  - `resolveFrameCount(explicit, mode, total_steps)`（`data-model.md` 1.2）。仮の実装は `explicit orelse 60`。
- 受け取る担当: [GUI接続]・[CLI・MCP]（試験の補助が `sequenceFramePath` を呼ぶ）、[CLI・MCP]（`resolveFrameCount`）。

### 2. [APNG] が出すもの（`src/export/apng_writer.zig`）

- Phase 2（T007）で宣言と仮の実装を先に出す。実装は T025。
  - `ApngEncoder.sink`・`initToWriter`・`finish`、`checkFrameCount`、`sequenceNumbersFor`、`Error` に足す `WriteFailed`・`SequenceNumberOverflow`・`StreamingEncoder`（`data-model.md` 2.1〜2.3）。
  - 仮の実装: `initToWriter`・`finish` は `error.StreamingEncoder`、`checkFrameCount` は今の `init` の検査と同じ、`sequenceNumbersFor` は計算だけ（本物）。
- 受け取る担当: [書き出し]（T026 の `FrameSink` の `apng` と `exportMedia` の `.apng`）。

### 3. [SVG] が出すもの（`src/export/svg_writer.zig`）

- Phase 2（T008）で宣言と仮の実装を先に出す。実装は T029。
  - `Out.sink`・`Out.drain`、`AnimatedSvgWriter.initToWriter`・`finish`、`keyframePositionDecimals`、`SvgError` に足す `WriteFailed`・`StreamingEncoder`（`data-model.md` 3.1〜3.4）。
  - 仮の実装: `initToWriter`・`finish` は `error.StreamingEncoder`、`drain` は何もしない、`keyframePositionDecimals` は 5。
- 受け取る担当: [書き出し]（T030 の `writeAnimatedSvg`）。

## 順番と待ち合わせ

- T001・T002・T003・T004 が終わるまで、実装のタスク（T006 以降のうち「確かめ方」でないもの）は始めない。T001〜T003 は、変える前のバイト列を、変更が 1 行も入っていない今の作業ツリーで採って試験の定数にする（009 の T002 と同じ考え方。plan の「Constraints」）。
- T005（`tools/export/long_frames.sh`）はほかと触るファイルが重ならず、いつでもよい（T046 の前）。
- Phase 2 のあと、ストーリーごとの「確かめ方」は、担当どうしで並べて書いてよい（赤でよい）。
- plan 7 節の順（名前の関数と補助 → 上限とフレーム数 → APNG → Animated SVG）に従うので、US3（Phase 3）を US1（Phase 4）・US2（Phase 5・6）より前に置いている。名前の関数と補助は、桁を変える前に 8 か所を関数呼びにしておけば、後の段の試験が読み戻せなくなることがない。
- [書き出し] は `video_exporter.zig` 1 つなので、次の順に直列で進める: T001 → T006 → T009 → T010 → T013 → T014 → T018 → T022 → T026 → T028 → T030 → T052 → T053 → T054。
- [APNG]（T021・T025）と [SVG]（T027・T029）は別のファイルなので、[書き出し] と並べて進めてよい。[書き出し] の T026 は T025 の後、T030 は T029 の後（受け取る側が先に待つ）。
- 書き手を先に出す。T025 と T029 が終わるまで、T022・T028 の対応する試験は赤のまま。
- T010・T011・T012（補助の置き換え）は T006 の後。`sequenceFramePath` の仮の実装は 4 桁固定なので、置き換えた後も、補助を使う試験は緑のまま（10,000 枚未満しか書かない）。
- T015・T016・T019・T020 は T018 の後（`resolveFrameCount` の本物を呼ぶ）。T019・T020 は T018 の前でも、仮の実装でコンパイルは通る。赤の確かめは T018 の後に行う。
- `sc009_13_*` の 8 件と、T001〜T003 の定数は、010 の間、書き換えない。各ストーリーの最後に変わっていないことを確かめる（8 件はすべて `exportMedia` の試験の値で、除くものは無い）。これとは別に、MCP の時系列で `frames` を省く今の試験（`server.zig:5139-5146`）は、FR-003 で振る舞いが変わるので T016 が直す（SC-010-9）。
- 008 の progress hook の 2 件（`video_exporter.zig:4694`・`4779`）は、書き方が変わるが比べ方の上で通る見込み（`research.md` 8 節）。T031（W2）で流して確かめる。
- Animated SVG の切り替えの位置（T027）は、桁が変わる手前（`9,999,999`・`99,999,999`・`999,999,999`）と `u32` の最大の近くを、全数でなく抜き取り（境目の前後と乱数）で確かめる（毎回の試験を短く保つため。`research.md` 5 節の全数の案は採らない）。抜き取りの範囲は、試験のコメントに書く。
- Phase 7（W2）は、Phase 3〜6 と 6b（T052〜T054）がすべて終わってから。simplify（Phase 8）は W2 の後、improve-code（Phase 9）は W3 の後、W5（Phase 10）は W4 の後。長い試験（T046）は W5 の中で 1 回。

## Phase 1: 準備

**Purpose**: 変える前のバイト列と件数と道具を固定する。

- [x] T001 [書き出し] 変える前の APNG・Animated SVG の書き出しのバイト列を、`exportMedia` の経路（llvmpipe）で試験に固定する（`src/export/video_exporter.zig` の `test`）。固定する出力: APNG（`turntable` 3 フレームで `png_compression` の `default`・`store`、ループ回数 `0`・`2`）、APNG の 1 フレーム、Animated SVG のハイブリッド（`svg_mode = hybrid`、3 フレーム）、Animated SVG の `auto` の途中切り替え（上限を超えるフレームから `<image>` になるもの）、Animated SVG のベクターでループ回数 `2`。ファイルのバイト列を `std.hash.Wyhash` で 64 ビットの値にして定数で持つ（009 の `sc009_13_*` と同じ形。名前は `sc010_5_*`）。データは試験の中で作る小さなメッシュ（上限超過は三角形 25,000 超）。llvmpipe で毎回同じ値になることを 2 回流して確かめる。010 の間、これらの定数を書き換えない。根拠: FR-008・SC-010-5・`research.md` 6 節。 → 記録（2026-12-14）: 試験「SC-010-5: APNG and Animated SVG exports keep their pre-010 bytes on llvmpipe」と定数 `sc010_5_*` 8 つを足した（採る前に、010 の本番の変更が src/ に 0 件であることを確認）。exportMedia（llvmpipe、64x64、fps 10、turntable）の出力の Wyhash。APNG 5 件（default・store × ループ 0・2、1 フレーム）、Animated SVG 3 件（ハイブリッド 3 フレーム、auto の途中切り替え、ベクターのループ 2）。確認用にベクター 3 フレームが `sc009_13_animated_svg` と同じ値になることも見る。キャッシュなしで 2〜4 回流して値が同じ。
- [x] T002 [P] [APNG] 変える前の APNG の書き手だけの出力を、描画なしで試験に固定する（`src/export/apng_writer.zig` の `test`）。合成したフレームで、10,000 フレーム（2x2）、1 フレームが 2 つの `fdAT` に分かれる APNG（`.store` で圧縮した長さが `1 << 24` を超える大きさ）、ループ回数ありの APNG。`encodeApngAlloc` の結果を `std.hash.Wyhash` の 64 ビットの値で定数にする（名前は `sc010_5_apng_*`）。今の試験は書き換えない。根拠: FR-008・SC-010-5・`research.md` 6 節。 → 記録（2026-12-14）: apng_writer.zig の末尾に試験 3 件と定数 `sc010_5_apng_*` 3 つを足した（足す前の apng_writer.zig は HEAD と差分 0）。10,000 フレーム（2x2）、2 枚目の fdAT が 2 つに分かれる 2048x2048 の .store（チャンクを数えて確認）、ループ 2 の 3 フレーム。encodeApngAlloc の Wyhash、2 回流して同じ値。zig test src/export/apng_writer.zig は 17/17。
- [x] T003 [P] [SVG] 変える前の Animated SVG の書き手だけの出力を、描画なしで試験に固定する（`src/export/svg_writer.zig` の `test`）。`writeAnimationStyle` の `N = 10,000` の `<style>`、合成したフレーム（ベクター 1 つとラスタ 1 つ）の `encodeAnimatedSvgAlloc`（ループ回数 `0`・`2`）。`std.hash.Wyhash` の 64 ビットの値で定数にする（名前は `sc010_5_svg_*`）。今の試験は書き換えない。根拠: FR-008・SC-010-5・`research.md` 6 節。 → 記録（2026-12-14）: svg_writer.zig の末尾に試験「SC-010-5: Animated SVG writer bytes keep their pre-010 values」と定数 `sc010_5_svg_*` 6 つを足した（足す前の控えとの diff が末尾の追加だけ）。style_n10000、ベクター・ラスタ（hybrid）× ループ 0・2、上限で 3 枚目だけラスタになる混在 1 件。仮の 0 で赤を確かめてから値を入れて緑。431/431、新しいボリュームでも同じ。
- [x] T004 [指揮者] `p3-dev:latest` があることを確かめ、`run zig build test --summary all` の試験の件数（T001〜T003 の分を含む）を控える（このタスクの行の末尾に書く）。009 の終わりは 426 件（009 の T066）。W2〜W5 で件数が減っていないことの比べる元にする。根拠: SC-010-9。 → 記録（2026-12-14）: p3-dev:latest あり。uid 1000・新しいキャッシュで 14/14 steps・431/431、exit 0。内訳は 009 の終わりの 426 件に T001・T002（3 件）・T003 の 5 件。未確認の表示なし。W2〜W5 の比べる元は 431 件。
- [x] T005 [P] [小変更] `tools/export/long_frames.sh` を新規に書く（`quickstart.md` 5 節。`tools/ffmpeg/e2e.sh` と同じ置き方）。`memory`（SC-010-3: 256x144・30x30x30 の格子の `--mode turntable --software` で 200 と 1,600 フレームの APNG・Animated SVG・GIF・連番PNG の最大メモリを `/usr/bin/time -f %M` で出す。US2 AS-2 のため、1280x720 の Animated SVG の 50 と 600 フレームも測る。Animated SVG は、CLI の出力の `svg_used_mode` も出し、ハイブリッドであることを記録する）と `long`（SC-010-4: 64x64 で 1,000 と 20,000 フレームの 4 形式。`frames_written` が 20,000、ファイルの中のフレーム数が 20,000（APNG は `acTL` のフレーム数と `fcTL` の数、GIF は画像の区切り `0x2C` の数、Animated SVG は `class="p3f"` の数、連番PNG はファイルの数）、連番PNG の名前が `frame_00000.png`〜`frame_19999.png`、APNG・Animated SVG の最大メモリが 1,000 フレームのときと 10MB 以内）の 2 つの命令。数える所はホストの `python3 -I`。`ffmpeg`・`ffprobe` は使わない。`set -euo pipefail` と、一時のフォルダ `mktemp -d`・終わりの `rm -rf -- "${tmp:?}"`。実行ファイルのパスと大きなフレーム数は環境変数で変えられるようにする（010 の実装の前に、今のビルドと小さなフレーム数で、スクリプトそのものが動くことを確かめるため）。`bash -n` が通り、今のビルドの `memory` が 200・1,600 フレームで動くことを確かめる（`long` の 20,000 は今のビルドでは書き出せないので、1,000 と環境変数で小さくした値で確かめる）。根拠: SC-010-3・SC-010-4・`research.md` 11 節。 → 記録（2026-12-14）: tools/export/long_frames.sh を書いた（実行権あり、bash -n 通る）。環境変数 P3_BIN・MEM_FRAMES_SMALL/LARGE・HD_FRAMES・LONG_FRAMES_SMALL/BIG・MEM_TOLERANCE_KB、止まったときは段・行・終了コードを出す。連番PNG の名前の期待は frame_<max(4, 全体の桁数)桁>.png。010 より前のビルド（zig-out/bin/p3）で動作を確かめた: memory（256x144、200 → 1,600 フレーム）は APNG +29,984KB・Animated SVG +25,904KB（hybrid）・GIF +5,192KB・連番PNG +4,844KB で、APNG・Animated SVG が FAIL（main と同じ動きで、スクリプトの判定は狙いどおり）。1280x720 の Animated SVG は 50 → 600 フレームで +72,720KB（hybrid）。long は 1,000・2,000 フレーム（64x64）で 4 形式とも終了コード 0、frames_written とファイルの中のフレーム数が一致。20,000 フレームの long と、010 の入ったビルドでの memory は T046 で流す。 → 足したこと（2026-12-14、改善案の査読の後に利用者が決めた）: `long` でファイルの終わりの印（APNG の `IEND`・GIF の `0x3B`・Animated SVG の `</svg>`・連番PNG の `IEND`）も確かめる。`memory` で FAIL の組だけ測り直す。査読で採った案 32・34・36（p3 の標準エラーの頭を出す・環境変数を始める前に確かめる・数える所の失敗で止まらない）も入れた。`quickstart.md` 5 節・`research.md` 11 節を合わせて直した。

## Phase 2: 基礎（受け渡しの口）

**Purpose**: 担当の間の受け渡しの口（型・関数の宣言と仮の実装）を先に作る。振る舞いは変えない。

- [x] T006 [書き出し] `src/export/video_exporter.zig` に、受け渡しの約束 1 の宣言と仮の実装を足す（`sequenceFramePath`・`resolveFrameCount`）。今の試験がすべて通り、T001 の値が変わっていないことを確かめる。根拠: FR-010・FR-012・`data-model.md` 1.1・1.2。 → 記録（2026-12-14）: validateConfig の前に pub fn `sequenceFramePath`（仮: 4 桁固定、入らないときは NameTooLong）と pub fn `resolveFrameCount`（仮: explicit orelse 60）を足した。名前・引数は受け渡しの約束 1・data-model 1.1・1.2 のとおり。全体 431/431、SC-010-5・SC-009-13 の値は変わらず。
- [x] T007 [P] [APNG] `src/export/apng_writer.zig` に、受け渡しの約束 2 の宣言と仮の実装を足す（`ApngEncoder.sink`・`initToWriter`・`finish`、`checkFrameCount`、`sequenceNumbersFor`、`Error` の追加）。`init` の `frame_count > maxInt(i32)` の検査は、仮では `checkFrameCount` を呼ぶ形に置き換えてよい（条件は今のまま）。今の試験がすべて通り、T002 の値が変わっていないことを確かめる。根拠: FR-006・FR-011・`data-model.md` 2.1〜2.3（`ApngEncoder.sink`）。 → 記録（2026-12-14）: `Error` に WriteFailed・SequenceNumberOverflow・StreamingEncoder、`ApngEncoder.sink`、`initToWriter`・`finish`（仮: StreamingEncoder を返す）、`checkFrameCount`（仮: 条件は今と同じ。init から呼ぶ）、`sequenceNumbersFor`（本物）を足した。apng_writer 17/17、全体 431/431。呼ばれない関数は T021 の試験が呼ぶまで型検査されない点を [書き出し] に共有。
- [x] T008 [P] [SVG] `src/export/svg_writer.zig` に、受け渡しの約束 3 の宣言と仮の実装を足す（`Out.sink`・`Out.drain`、`AnimatedSvgWriter.initToWriter`・`finish`、`keyframePositionDecimals`、`SvgError` の追加）。`writeAnimationStyle` は仮では今のまま（桁は 5）。今の試験がすべて通り、T003 の値が変わっていないことを確かめる。根拠: FR-007・`data-model.md` 3.1〜3.4（`Out.sink`）。 → 記録（2026-12-14）: `SvgError` に WriteFailed・StreamingEncoder、`Out.sink`・`Out.drain`（仮: 何もしない）、`AnimatedSvgWriter.initToWriter`・`finish`（仮: StreamingEncoder）、`keyframePositionDecimals`（仮: 5）を足した。writeAnimationStyle は今のまま。新しい宣言をすべて呼ぶ一時の試験で型検査してから戻した。zig test src/export/svg_writer.zig 16/16（SC-010-5 の 6 定数も一致）。全体は [書き出し] の編集途中のコンパイルエラーで、その時点では流せず。

**Checkpoint**: T006〜T008 が終われば、[CLI・MCP]・[GUI接続]・[画面] は、各ストーリーの「確かめ方」を書き始められる。

## Phase 3: US3 10,000 枚以上の連番PNG を名前の順に並べられる（P2）

**Goal**: 連番PNG の名前の桁を、全体のフレーム数の桁数（最小 4 桁）で決める。名前を作る関数を 1 つにし、本番の 1 か所と試験の補助 8 か所がそれを呼ぶ（FR-010・FR-012）。

**Independent Test**: `sequenceFramePath` が、9,999 で 4 桁、10,000・99,999 で 5 桁、100,000 で 6 桁、`u32` の最大で 10 桁の名前を作ること。本番の `FrameSink` が、全体 10,000 のとき `frame_00000.png` を書くこと。

### 確かめ方（先に書く）

- [x] T009 [US3] [書き出し] 連番の名前の試験を書く（`src/export/video_exporter.zig`。赤でよい。SC-010-7）。`sequenceFramePath` の表（`data-model.md` 1.1）: `total_frames` 1・9,999 で 4 桁、10,000・99,999 で 5 桁、100,000・999,999 で 6 桁、`u32` の最大で 10 桁。`frame_idx` が先頭と末尾のとき。名前の順（文字列の並び）がフレームの順と同じこと（9,999・10,000・20,000・100,000 の各全体で、先頭・末尾・桁の境目の前後を比べる）。`buf` に入らないときは `error.NameTooLong`（`NoSpaceLeft` を返さない）。本番の経路: `FrameSink` を `png_sequence` で開き（`SinkSettings.total_frames` を 10,000）、小さなフレーム（2x2）を 3 枚書いて、`frame_00000.png`〜`frame_00002.png` ができること。全体 9,999 では `frame_0000.png`。動画から連番PNG への切り替え（`writeSequenceInto`）は同じ `FrameSink` を通るので、同じ試験で足りる（全体 10,000 の描画を毎回流さない。`exportMedia` の試験は 4 桁のまま `frame_0007.png` を確かめる今の試験が残る）。根拠: FR-010・FR-012・SC-010-7・`contracts/output-files.md` 1 節。 → 記録（2026-12-14）: 試験「SC-010-7」4 件を足した（total_frames ごとの桁の表 1・9,999・10,000・99,999・100,000・999,999・u32 の最大、全体 9,999・10,000・20,000・100,000 の境目の前後で名前の順、NameTooLong（ちょうど入る・1 バイト足りない・空）、FrameSink の png_sequence で全体 10,000 なら frame_00000.png・9,999 なら frame_0000.png）。4 件とも赤（仮の実装が 4 桁固定）。全体 434 件中 430 通過、赤はこの 4 件だけ。
- [x] T010 [P] [US3] [書き出し] 試験の補助 3 か所を `sequenceFramePath` を呼ぶ形に直す（`src/export/video_exporter.zig`。`readExportBytesAlloc`（`:4914`、引数の `frames` を使う）・`testHashExportResult`（`:5229`、`res.frames_written` を使う）・試験「SC-009-10」の中の名前（`:6006`、数えている全体を使う））。名前を直接書いた期待値（`:4619`・`:4629`・`:4630`・`:4804`・`:6031`）は直さない（`research.md` 7 節）。直した後も今の試験がすべて緑で、T001 と `sc009_13_*` の値が変わらないこと（10,000 枚未満しか書かないので 4 桁のまま）。根拠: FR-012・SC-010-7・`research.md` 7 節。 → 記録（2026-12-14）: 試験の補助 3 か所（readExportBytesAlloc は引数 frames、testHashExportResult は res.frames_written、SC-009-10 の中は anim.frame_count を全体の数として渡す）を sequenceFramePath で名前を作る形に直した。名前を直接書いた期待値は触らず。全体 454 件中 443 通過、[書き出し] の赤は T009 の 4 件だけ。SC-009-13・SC-010-5・EXP-017 は緑で値も同じ。
- [x] T011 [P] [US3] [GUI接続] 試験の補助 2 か所を `sequenceFramePath` を呼ぶ形に直す（`src/render/vk_context.zig`。`testReadFrameAlloc`（`:7207`）・`testFrameExists`（`:7213`）。引数に全体のフレーム数 `total_frames` を足し、呼ぶ側は期待するフレーム数を渡す）。`:8425` の期待値 `sweep_out_frames/frame_0000.png` は直さない（`research.md` 7 節の表。名前を直接書いた期待値で、9,999 枚以下の名前が今と同じことを固定する役目もある）。直した後も `vk_context.zig` の試験がすべて緑。根拠: FR-012・SC-010-7・`research.md` 7 節。 → 記録（2026-12-14）: testReadFrameAlloc・testFrameExists に引数 total_frames を足し、名前を video_exporter.sequenceFramePath で作る形にした（呼ぶ側は期待するフレーム数を渡す）。この 2 つを呼ぶために testExpectFramesDiffer にも引数 frames を足した。期待値 sweep_out_frames/frame_0000.png（今は :8427）は直していない。vk_context.zig に frame_{d:0>4} は 0 件。uid 1000 で 442/453、飛ばされたもの 0、render.vk_context の試験に赤なし（赤 11 件はほかの担当の試験）。
- [x] T012 [P] [US3] [CLI・MCP] 試験の補助 3 か所を `sequenceFramePath` を呼ぶ形に直す（`src/cli/commands.zig` の `testCountFrames`（`:4011`）、`src/mcp/server.zig` の `testHashFrames`（`:4789`、引数の `n` を使う）・`testCountFramesIn`（`:5248`）。数える 2 つは、引数に `total_frames` を足し、名前の桁を決めるためだけに使い、今と同じく名前が無くなるまで数える）。直した後も今の試験がすべて緑。根拠: FR-012・SC-010-7・`research.md` 7 節。 → 記録（2026-12-14）: 試験の補助 3 か所を sequenceFramePath で名前を作る形に直した（commands.zig の testCountFrames と server.zig の testCountFramesIn は引数 total_frames を足し、使わなくなった gpa を外した。server.zig の testHashFrames は引数そのまま）。名前が無くなるまで数える作りは変えず。testHashFrames の doc コメントの `frame_{n-1}` を「names from sequenceFramePath」に直し、commands.zig・server.zig で 'frame_\{' は 0 件。uid 1000 で 451/456、赤 5 件はほかの担当の試験。SC-009-9〜11（CLI）・SC-009-9〜12（MCP）は緑。

### 実装

- [x] T013 [US3] [書き出し] `sequenceFramePath` を本物にし（桁の規則はこの関数の中だけ。`NameTooLong` を返し、記録しない）、`FrameSink.writeFrame` の `png_sequence`（`:2121`）がこの関数で名前を作る形にする（置き場は `[std.fs.max_path_bytes]u8`。今の `allocPrint` をやめる）。T009 を緑にし、T010〜T012 で直した補助を使う今の試験が緑のままであること、`grep -rnE 'frame_\{' src/` が `sequenceFramePath` の中だけになることを確かめる。T001 と `sc009_13_*` は変わらない。根拠: FR-010・FR-012・SC-010-7・`data-model.md` 1.1・4.4。 → 記録（2026-12-14）: sequenceFramePath を本物にした（桁は max(4, total_frames の桁数)、計算はこの関数の中だけ、入らないときは NameTooLong で記録しない）。本番の FrameSink.writeFrame の png_sequence もこの関数で名前を作る形にし、置き場は [std.Io.Dir.max_path_bytes]u8（data-model 1.1 の std.fs.max_path_bytes と同じ値。リポジトリの paths.zig の書き方に合わせた）。T009 の 4 件が緑。全体 454 件中 447 通過、赤 7 件はほかの担当の試験。SC-010-5・SC-009-13・EXP-017・SC-009-10 は緑。grep 'frame_\{' はコードでは sequenceFramePath の中の 1 行だけ（ほかに server.zig の doc コメント 1 件。[CLI・MCP] に知らせた）。

## Phase 4: US1 10,000 を超えるフレームを、丸めずに書き出す（P1）

**Goal**: 書き出しのフレーム数の上限（`1..10,000`）を、`validateConfig`・CLI・MCP から無くし、省いたときの時系列は全ステップを書く（FR-001〜FR-005）。

**Independent Test**: `validateConfig` が 10,001・20,000・`u32` の最大を受け付け、0 を断ること。`resolveFrameCount` が時系列で省くとステップ数（20,000 / 30）を返し、`--frames 5000` ならそのまま 5,000 を返すこと。MCP の `tools/list` の `frames` に `maximum` が無いこと。

### 確かめ方（先に書く）

- [x] T014 [US1] [書き出し] 上限の試験を書く（`src/export/video_exporter.zig`。赤でよい。SC-010-1）。`validateConfig`（`ExportConfig.frame_count`。`data-model.md` 1.3・1.4）が `10_001`・`20_000`・`std.math.maxInt(u32)` を受け付け、`0` を `InvalidExportConfig` で断る。今の試験（`:3091`。`10_001` が失敗）は、受け付ける形に直す（振る舞いが変わる試験。`:3090` の `0` の行は残す）。`resolveFrameCount` の表（`contracts/cli-and-mcp.md` 2 節）: 指定あり（`0` もそのまま返す）、`timeseries` で省く（ステップ 20,000 → 20,000、ステップ 30 → 30、ステップ 0 → 1）、`turntable`・`slice_sweep`・`snapshot` で省く → 60。根拠: FR-001・FR-002・FR-003・FR-004・SC-010-1。 → 記録（2026-12-14）: 既存の試験「ExportConfig validation rejects…」の frame_count = 10_001 の行を受け付ける形に直した（振る舞いが変わる試験。0 の行は残す）。新しい試験「SC-010-1: validateConfig accepts any frame count from 1 and rejects 0」（1・10,000・10,001・20,000・u32 の最大 × png・gif・svg・フォルダ・mp4、0 は InvalidExportConfig）と「SC-010-1: resolveFrameCount follows contracts/cli-and-mcp.md 2」（13 行と既定値 60 との一致）を足した。この 3 件が赤（10,000 の上限と仮の実装）。全体 456 件中 451 通過。
- [x] T015 [P] [US1] [CLI・MCP] CLI の試験を書く（`src/cli/commands.zig`。赤でよい。SC-010-1）。`--frames 20000`（と 10,001、`u32` の最大の 4294967295）が `validateConfig` を通ること（描かずに止めるため、`--codec h264` と `-o x.gif` を組にし、`validateConfig` の後・Vulkan の前の検査で `error: --codec requires mp4|webm|mkv output (resolved format: gif)`、終了コード `2` になること。上限に当たれば `error: export failed: InvalidExportConfig`、終了コード `1`）。`--frames 0` は `error: export failed: InvalidExportConfig`・終了コード `1`、`--frames 4294967296` は `error: invalid --frames '4294967296'`・終了コード `2`（今と同じ）。`--frames` を省いた時系列（`--mode timeseries` と、`--mode` を省いて EXP-021 で `timeseries` になったとき）が、小さな時系列（10 ステップ）の実際の書き出しで `frames_written` がステップ数になること。マルチレイヤー（ステップ数 1 と 10 の 2 レイヤー）で共通タイムラインのステップ数（`globalTotalSteps()`）になること。`--frames 5` を指定すると 5 フレームで、ステップを等間隔に間引くこと（今と同じ）。ステップ 20,000 の数は T014 の `resolveFrameCount` の試験で確かめ、ここでは作らない。根拠: FR-001・FR-002・FR-004・SC-010-1・`contracts/cli-and-mcp.md` 3.1。 → 記録（2026-12-14）: 試験「SC-010-1 (CLI, T015)」を足した（--codec h264 と x.gif の組で --frames 9999（対照）・10001・20000・4294967295 が終了コード 2 と codec の文、0 が終了コード 1 と InvalidExportConfig、4294967296 が終了コード 2 と invalid --frames、10 ステップで --mode timeseries・なし・マルチレイヤーが frames_written 10、--frames 5 の i 枚目が 10 枚の 2i 枚目と同じで 5 枚が互いに違う）。T018 の後の共有ツリーでは最初から緑のため、scratchpad の写しで validateConfig に > 10_000 を戻し、--frames 10001 が InvalidExportConfig で落ちる（9999 は通る）赤を確かめた。0・4294967296・10 ステップ・マルチレイヤーは今のコードでも緑の固定。
- [x] T016 [P] [US1] [CLI・MCP] MCP の試験を書く（`src/mcp/server.zig`。赤でよい。SC-010-1）。`frames: 20000`（と 10,001、`u32` の最大の 4294967295）が受け付けられること（CLI と同じ組: `"codec":"h264"` と `.gif` で `'codec' requires mp4|webm|mkv output (resolved format: gif)` のツールのエラーになれば、フレーム数は受け付けられている。上限に当たれば `Invalid export settings: InvalidExportConfig`）。`frames: 0` が `Export frames 0 out of range (must be >= 1)`（`isError`）。`u32` に入らない値が `Invalid 'frames' integer`（今と同じ）。`tools/list` の `p3_export_media` の `frames` が `"minimum":1` だけで `"maximum"` を持たず、ほかの項目の範囲は変わらないこと。今の試験（`:5139-5146`。`frames` を省くと `mode: "timeseries"` でも `mode` 省略でも 60）は、時系列の 2 件を `frames_written` がステップ数になる形に直し（振る舞いが変わる試験。009 の T042・T045 の決めごとを 010 で変える。`research.md` 8 節）、`mode: "turntable"` で `frames` を省くと 60 のまま、を足す。ステップ数は、その試験のデータの共通タイムラインのステップ数（`timelineTotal()`）。根拠: FR-001・FR-003・SC-010-1・`contracts/cli-and-mcp.md` 3.2・3.3。 → 記録（2026-12-14）: 試験「SC-010-1 (MCP, T016)」を足した（codec の組で 9999（対照）・10001・20000・4294967295、frames 0 が「Export frames 0 out of range (must be >= 1)」、4294967296 が「Invalid 'frames' integer」、tools/list の frames が minimum 1 で maximum なし、ほかの範囲は値で固定）。009 の MCP の試験の「frames を省くと 60」のブロックを、timeseries と mode なしは timelineTotal()（10）、turntable は 60 に直した（振る舞いが変わる試験）。uid 1000 で 458/461、赤は T016 と 009 の「SC-009-9..SC-009-12 (MCP)」（どちらも期待どおり。T020 で緑にする）と [SVG] の SC-010-8。
- [x] T017 [P] [US1] [画面] GUI の決定の試験を書く（`src/ui/studio_overlay.zig`。SC-010-1・FR-005）。`resolveGuiExport` が、ステップ 20,000 と `u32` の最大近くの時系列で `GuiExportPlan.frame_count` がステップ数そのままになり、`validateConfig` を通ること（`validateConfig` の部分は T018 の前は赤）。進み具合の文字列（`{d} / {d} フレーム`。`:5026-5027`）が、`u32` の最大の 2 つでも 64 バイトの領域に収まること（今のコードで緑のはず。変わらないことの固定）。根拠: FR-005・SC-010-1・`contracts/cli-and-mcp.md` 3.4。 → 記録（2026-12-14）: studio_overlay.zig に試験 3 件を足した（本番のコードは変えず）。ステップ数 10,001・20,000・maxInt(u32)-1・maxInt(u32) × APNG 以外の動く形式 5 つで、(1) resolveGuiExport が時系列・ステップ数そのままのフレーム数、(2) ホストと同じ形の設定が validateConfig を通る、(3) 進み具合の「<数> / <数> フレーム」が u32 の最大まで数の行にそのまま描かれる。T018 の前は (2) だけが validateConfig の 10,000 の上限で赤（試験の中でフレーム数を一時的に 10,000 に抑えると緑になり、ほかに落ちる所が無いことを確かめて元に戻した）。T018 の後は 3 件とも緑。全体 455/457、赤 2 件はほかの担当の作業中の試験（T024・SC-010-8）。

### 実装

- [x] T018 [US1] [書き出し] `validateConfig`（`:881`）から上限の条件を消し（`cfg.frame_count < 1` だけを残す）、`resolveFrameCount` を本物にする（`src/export/video_exporter.zig`。`data-model.md` 1.2・1.3・1.4 の `ExportConfig.frame_count`）。T014 を緑にし、T017 の `validateConfig` の部分も緑になることを確かめる。`sc009_13_*` と T001 の値は変わらない。根拠: FR-001・FR-002・SC-010-1・SC-010-2。 → 記録（2026-12-14）: validateConfig の上限の条件を消し、frame_count < 1 だけを残した。resolveFrameCount を本物にした（指定があればその値、省いたときは timeseries なら @max(1, total_steps)、ほかは ExportConfig{}.frame_count の 60。種類は switch で網羅）。T014 の 3 件と studio_overlay の「010 T017 … passes validateConfig」が緑。全体 456 件中 455 通過（赤 1 件は [SVG] の作業中の SC-010-8）。SC-009-13・SC-010-5 は緑で値も同じ。video_exporter.zig の本番のコードに 10000・10_000 は 0 件。
- [x] T019 [US1] [CLI・MCP] `src/cli/commands.zig` の `:2590-2592` の `@min(total_steps, 10_000)` の丸めをやめ、`plan.applyTo` の後に `resolveFrameCount(<--frames を省いていれば null、あれば値>, cfg.mode, total_steps)` で決める（`data-model.md` 5.1）。`--frames` の読み取り（`:2398-2410`）と使い方の文（`:378`）は変えない。T015 を緑にする。根拠: FR-001・FR-004・SC-010-1・SC-010-2・`contracts/cli-and-mcp.md` 2・3.1 節。 → 記録（2026-12-14）: --frames を省いた時系列だけ @min(total_steps, 10_000) にする 3 行をやめ、plan.applyTo の直後で cfg.frame_count = resolveFrameCount(if (frames_explicit) cfg.frame_count else null, cfg.mode, total_steps) と決める形にした（applyTo が format・mode・sequence_in_place しか触らないことを確かめた）。--frames の読み取りと使い方の文は変えず、時系列以外で省いたときは前と同じ 60。T015 は緑のまま（10 ステップでは @min が効かないため赤から緑への変化は無い）。commands.zig の '\b10_?000\b' は 0 件。
- [x] T020 [US1] [CLI・MCP] `src/mcp/server.zig` で、`max_frames`（`:44`）を消し、`frames` を `?u32` のまま持ち（`orelse 60` をやめる）、`0` だけを `Export frames {d} out of range (must be >= 1)` で断り（`:1166-1167`）、`plan.applyTo` の後・`validateConfig` の前に `resolveFrameCount(frames, cfg.mode, self.timelineTotal())` で決める。`tools/list` のスキーマ（`:2278`）の `"maximum":10000` を消す（`data-model.md` 5.2）。`:1197` のコメント「`frames` keeps its default of 60 whatever the mode (1.4)」を、010 の規則（時系列はステップ数、ほかは 60）に合わせて直す。検査の順（大きさ → fps → フレーム数 → 形式と種類 → `validateConfig`）は今のまま。T016 を緑にする。根拠: FR-001・FR-003・SC-010-1・SC-010-2・`contracts/cli-and-mcp.md` 3.2・3.3。 → 記録（2026-12-14）: server.zig で max_frames を消し、frames を ?u32 のまま持って orelse 60 をやめ、0 だけを「Export frames {d} out of range (must be >= 1)」で断り、plan.applyTo の後・validateConfig の前で resolveFrameCount(frames, cfg.mode, self.timelineTotal()) と決め、tools/list の "maximum":10000 を消した。ExportConfig の初期化から .frame_count = frames を外し、既定 60 のコメントを 010 の規則に直した。検査の順は変えず。uid 1000 で 459/461、T016 と 009 の SC-009-9..12 (MCP) が赤から緑、赤 2 件はほかの担当の作業中の試験、未確認の表示なし。server.zig の '\b10_?000\b' は 0 件。

## Phase 5: US2 長い APNG を、メモリを使い切らずに書き出す（P1）

**Goal**: APNG を、フレームを 1 枚描くごとにファイルに書く形にする。10,000 フレーム以下の中身は今と同じ。形式の決まり（通し番号）を超える前に失敗する（FR-006・FR-008・FR-009・FR-011）。

**Independent Test**: 書き手を書き先つきで使うと、T002 の定数と同じバイト列になり、1 フレームごとに段取りが空になること。`checkFrameCount` が `1 << 30` を超える値を断り、途中の通し番号の超過が何も書かずに `SequenceNumberOverflow` になること。権限の無い保存先・空きの無い保存先で、EXP-020 の文で失敗すること。

### 確かめ方（先に書く）

- [x] T021 [US2] [APNG] 書き手の試験を書く（`src/export/apng_writer.zig`。赤でよい。SC-010-5・SC-010-8）。書き先つき（`std.Io.Writer.Allocating` を書き先にする）の `initToWriter`・`addFrame`・`finish` が、T002 の定数と同じバイト列を作り、書き先なし（`encodeApngAlloc`・`finishAlloc`）とも同じであること。`addFrame` の後に `ApngEncoder` の段取り（`out`）が空で、フレーム数を増やしても `out` の容量が 1 フレーム分の大きさを超えて増えないこと（200 フレームで確かめる）。`checkFrameCount` を、`0`（断る。今の `apng_writer.zig:100` と同じ `InvalidFrameCount`。`data-model.md`・`contracts/output-files.md` のとおり）、`1`・`1 << 30`（通る）、`(1 << 30) + 1`・`maxInt(i32)`・`maxInt(i32) + 1`・`maxInt(u32)`（断る）で確かめる。`sequenceNumbersFor` を圧縮した長さ `0`・`1`・`1 << 24`・`(1 << 24) + 1`、1 枚目と 2 枚目以降で確かめる。途中の検査: 書き先つきの書き手で 1 枚書いた後に `next_seq` を限りの近くに置き（試験が欄を直接書く。`data-model.md` 2.1）、超えるフレームで `SequenceNumberOverflow` になり、書き先に何も足されず、`out`・`next_seq`・`frames_written` が変わらないこと。書き先があるときの `finishAlloc` が `StreamingEncoder`。書き先のあるときの `WriteFailed`（書き先が失敗する）を返すこと。根拠: FR-006・FR-008・FR-011・SC-010-5・SC-010-8・`data-model.md` 2.1〜2.3・`contracts/output-files.md` 2・3 節。 → 記録（2026-12-14）: 試験 9 件を足した（SC-010-5 の書き先つきと encodeApngAlloc が T002 の定数に一致、addFrame 後に out が空、200 フレームで out の容量が増えない、checkFrameCount 7 値、sequenceNumbersFor 8 通り、next_seq の限りで SequenceNumberOverflow かつ何も変わらない、書き先ありの finishAlloc が StreamingEncoder、小さな書き先で WriteFailed）。apng_writer 26 件中 18 通過・8 赤（仮の実装の StreamingEncoder 7 件、checkFrameCount((1<<30)+1) が通る 1 件）。既存と T002 は緑。
- [x] T022 [P] [US2] [書き出し] APNG の書き出しの試験を書く（`src/export/video_exporter.zig`。赤でよい）。`exportMedia` の APNG が T001 の定数と同じバイト列になること（今のコードで緑のはず。変えた後も同じ）。`.apng` で `total_frames` が `(1 << 30) + 1` のとき、`writeFrames` の前（ファイルを作らず、同じ名前の既存のファイルが残る）に `error.InvalidFrameCount` で失敗し、記録されないこと（`WriteFailure.recorded` が偽）。書けない保存先（権限の無いフォルダは uid 1000 のコンテナの `chmod`、空きの無い保存先は `/dev/full`。root では未確認を出して飛ばす。009 の T022 と同じ作り）で、EXP-020 の文（`formatWriteFailure`）の 3 つが APNG で出ること。失敗が分かる時点が、権限の無いフォルダではファイルを開くとき（最初のフレームを描く前）、`/dev/full` では書いている途中であること（緩衝が 16KB なので、`/dev/full` の試験は出力が 16KB を大きく超える大きさ・フレーム数で書き、最初の緩衝のはき出しが途中で起きるようにする。US2 AS-5 の「途中で空きが無くなる」を、これで確かめる）。書き込み以外の失敗（描画・読み込み）で、書きかけのファイルが残り、同じ名前の既存のファイルが空になること（GIF と同じ扱い。`Edge Cases`）。保存先にフォルダを置いて書けなくしたとき、フックの有無でエラー名と残ったものが同じ（008 の `:4779` の試験が、変わらず通ること）。根拠: FR-006・FR-008・FR-009・FR-011・SC-010-5・SC-010-6・`contracts/output-files.md` 2.2・3 節。 → 記録（2026-12-14）: 試験「SC-010-6: APNG checks the frame count, opens the file first, and keeps what it wrote on llvmpipe」と補助 testOpenSeqMissingStep1（2 段目のファイルを消した系列）を足した。フック付きでも T001 の定数と同じ（FR-008）、(1<<30)+1 フレームは描く前に InvalidFrameCount で記録せず既存ファイルを残す（FR-011、フックの有無の両方）、EXP-020 の 3 つの文（フォルダが作れない・0o555 で開く時点の AccessDenied・/dev/full に 128x128 store で 1 枚目の後の NoSpaceLeft）、書き込み以外の失敗で書きかけが残る（GIF と並べて比べる）。手前の assert を一時的に外して流し、赤の 4 か所（フックが呼ばれる・権限と /dev/full が FileNotFound・既存が残る）が狙いどおりであることを確かめて元に戻した。全体 459 件中 457 通過。008 の試験は触らず緑。
- [x] T023 [P] [US2] [CLI・MCP] APNG・Animated SVG の失敗の試験を書く（`src/cli/commands.zig`・`src/mcp/server.zig`。SC-010-6 の CLI・MCP の部分）。権限の無い保存先と `/dev/full` で、CLI の標準エラーが `error: export failed: <EXP-020 の文>`（終了コード `1`）、`p3_export_media` が `p3_export_media failed: <文>` になること（APNG・Animated SVG の両方。今のコードで緑のはず。変えた後も同じ文で通ることの固定。009 の T023 と同じ作り）。APNG で形式の決まりを超えるフレーム数（`(1 << 30) + 1`）を渡すと、CLI が `error: export failed: InvalidFrameCount`（終了コード `1`、何も書かない）、MCP がエラー名つきのツールのエラーになること（赤でよい。T026 の後に緑）。根拠: FR-009・FR-011・SC-010-6・`contracts/output-files.md` 2.2・3 節。 → 記録（2026-12-14）: 試験「SC-010-6 (CLI, T023)」「SC-010-6 (MCP, T023)」を足した。APNG・Animated SVG で /dev/full と権限の無いフォルダ（uid 1000 で chmod 555）が、CLI は「error: export failed: <EXP-020 の文>」と終了コード 1、MCP は「p3_export_media failed: <文>」（権限のときはファイルができない。root は未確認を出して飛ばす）。APNG に --frames 1073741825（(1<<30)+1）で、CLI は InvalidFrameCount と終了コード 1、MCP は「p3_export_media failed: InvalidFrameCount」、どちらも big.apng ができない（T026 の後に足した。前に流すと約 10 億フレームを描き始めて止まるため、赤は見ていない）。失敗の文は今のコードで緑の固定。2 つだけの実行は CLI 751ms・MCP 372ms。全体 465/467（赤 2 件は Animated SVG の作業中の試験）、未確認の表示なし。
- [x] T024 [P] [US2] [GUI接続] GUI の失敗の試験を書く（`src/render/vk_context.zig`。SC-010-6 の GUI の部分）。APNG・Animated SVG を GUI の経路（`resolveGuiExport` → `exportMedia`）で、権限の無い保存先と `/dev/full` に書いたとき、overlay に渡る文が EXP-020 の文だけになること（009 の T024 と同じ作り。今のコードで緑のはず。変えた後も同じ文で通ることの固定）。根拠: FR-009・SC-010-6・`contracts/output-files.md` 2.2。 → 記録（2026-12-14）: 試験 2 件を足した。(1) GUI の入口 exportGui で 0o500 のフォルダに APNG・Animated SVG を書き、モーダルの文が EXP-020 の権限の文だけ（root は未確認を出して飛ばす）。(2) /dev/full: exportFromStudioModal と同じ組み立て（resolveGuiExport・ExportSettings.applyTo・cfg.failure・formatWriteFailure → overlay.finishExportFailed）で exportMedia に /dev/full を渡し、文が「ディスクの空きが足りません: /dev/full（NoSpaceLeft）」だけ。名前を決める所（buildOutputPathAlloc・resolveNonClobberPathAlloc）は /dev/full に書けないので通らない（相談のうえ決めた。理由は試験のコメント）。/dev/full が無い・書ける・別のエラーのときは未確認を出して飛ばす。今のコードで 2 件とも緑、uid 1000 で 458/460（赤 2 件はほかの担当の作業中の試験）、未確認の表示なし。T026・T030 の後にもう一度流す。 → 記録（2026-12-14、T026・T030 の後）: uid 1000・新しいキャッシュで 14/14 steps・468/468、exit 0。T024 の 2 件は同じ文で緑、未確認の表示 0 件。

### 実装

- [x] T025 [US2] [APNG] `ApngEncoder` を 1 枚ずつ書く形にする（`src/export/apng_writer.zig`。`data-model.md` 2.1〜2.3、`research.md` 2・4 節）。`initToWriter` は `init` と同じヘッダを作って書き先へ流し、`addFrame` は圧縮した後・何かを書く前に通し番号を検査して（`u64` で計算）から、チャンクを `out` に作って流して空にする（チャンクを作る関数・順・番号・`max_chunk_payload` は変えない）。`finish` は `IEND` を書いて流す（書き先の `flush` はしない）。`checkFrameCount` の本物（`0` または `1 << 30` 超が `InvalidFrameCount`。`init` も呼ぶ）、`sequenceNumbersFor`、`finishAlloc` の `StreamingEncoder`。T021 を緑にし、今の `apng_writer.zig` の試験と T002 の値が変わらないこと。根拠: FR-006・FR-008・FR-011・SC-010-5・SC-010-8。 → 記録（2026-12-14）: init と initToWriter は共通の start でヘッダを作り、書き先があれば drain で流す（out を空にし容量は残す）。addFrame は圧縮の後・何かを足す前に通し番号の超過を u64 で確かめて SequenceNumberOverflow を返し、そうでなければ今と同じ関数・順・番号でチャンクを作って drain。finish は IEND を書いて drain（書き先の flush はしない）。checkFrameCount は本物（0 か 1<<30 超を断る）。apng_writer 26/26（T021 の 9 件・T002 の 3 件・既存 5 件）。全体 454 件中 443 通過、落ちた 11 件はほかの担当の赤（svg 6・SC-010-7 4・T017 1）。書き先なしの init・encodeApngAlloc もフレーム数 1<<30 超で InvalidFrameCount になる（spec どおり）。
- [x] T026 [US2] [書き出し] `FrameSink` の `apng` を、GIF の `GifState` と同じ形の `ApngState`（`data-model.md` 4.1 の `ApngState.write_buf`・`ApngState.file_writer`・`ApngState.enc`・`ApngState.enc_live`）にし、`exportMedia` の `.apng` の分かれ目で `writeFrames` の前に `apng_writer.checkFrameCount(total_frames)` を呼ぶ（`src/export/video_exporter.zig`。`data-model.md` 4.1・4.2）。`open` でファイルを `createFile(.{ .truncate = true })` で開き（16KB の緩衝）、`writeFrame` で 1 枚書き、`finish` で `IEND` と緩衝を流して閉じて大きさをファイルから読む。`WriteFailed` はファイルの本当のエラーに戻して `recordedWriteError` で記録する。`SequenceNumberOverflow`・`InvalidFrameCount`・`CompressionFailed`・`OutOfMemory` は記録しない。失敗のときは緩衝を流さずに閉じる（GIF の `deinit` と同じ）。T022・T023・T024 を緑にし、T001 の定数と、008 の `:4694`・`:4779` の試験が通ること。根拠: FR-006・FR-008・FR-009・FR-011・SC-010-5・SC-010-6。 → 記録（2026-12-14）: FrameSink の apng を GifState と同じ形の ApngState（path・file・file_open・16KB の write_buf・file_writer・enc・enc_live）にした。open は createFile(.truncate = true) → 16KB の file_writer → initToWriter、writeFrame は addFrame、finish は enc.finish → deinit → flush → 閉じる → 大きさをファイルから読む、deinit は緩衝を流さずに閉じる。apngWriteError で WriteFailed（と flush の失敗）だけを file_writer.err に戻して記録し、ほかは記録せずに返す。exportMedia の .apng で、補助スレッドを起こす前・ファイルを開く前に checkFrameCount を呼ぶ。T022 が緑。全体 460 件中 459 通過（赤 1 件は [SVG] の作業中の SC-010-8）。SC-010-5・SC-009-13・008 の progress hook の試験は緑。finishToFile は FrameSink から呼ばれなくなったが、data-model 2.1 のとおり残す。

## Phase 6: US2 長い Animated SVG を、メモリを使い切らずに書き出す（P1）

**Goal**: Animated SVG を、フレームを 1 枚描くごとにファイルに書く形にする。10,000 フレーム以下の中身は今と同じ。約 `10^7` フレームを超えても、隣り合うフレームの切り替えの位置が重ならない（FR-007・FR-008・FR-009）。

**Independent Test**: 書き手を書き先つきで使うと、T003 の定数と同じバイト列になり、`<style>` を 64KB ごとに流すこと。`keyframePositionDecimals` が `u32` の最大まで隣り合う位置を重ならせないこと。

### 確かめ方（先に書く）

- [x] T027 [US2] [SVG] 書き手の試験を書く（`src/export/svg_writer.zig`。赤でよい。SC-010-5・SC-010-8）。書き先つき（`std.Io.Writer.Allocating` を書き先にする）の `AnimatedSvgWriter.initToWriter`・`addFrame`・`finish` が、T003 の定数と同じバイト列を作り、書き先なし（`encodeAnimatedSvgAlloc`・`finishAlloc`）とも同じであること（ベクターとラスタの両方）。`writeAnimationStyle` が、溜まった分が `style_drain_bytes`（64KB）を超えるたびに流すこと（フレーム数を数千にして、書き先への書き込みが複数回になり、全体のバイト列が書き先なしと同じ）。1 フレーム書くごとに段取りが空になり、段取りの容量がフレーム数に比例して増えないこと。`keyframePositionDecimals` の表（`data-model.md` 3.4: 1〜9,999,999 で 5、10,000,000〜99,999,999 で 6、100,000,000〜999,999,999 で 7、1,000,000,000〜`u32` の最大で 8）。実行時の精度 5 の書き方が今の `{d:.5}` と同じ文字列になること（`N` を 1・2・3・10・99・100・1,000・9,999・10,000 とし、それぞれのすべての `i = 0..N`）。隣り合う位置の文字列が重ならないこと: `N` を `9,999,999`・`10,000,000`・`99,999,999`・`100,000,000`・`999,999,999`・`1,000,000,000`・`u32` の最大とし、`i` は 0 の近く・`N - 1` の近く（それぞれ 1,000 個）・`N / 2` の近くと、固定の種の乱数 100,000 個で、`i` と `i + 1` の文字列が違うこと（全数は流さない。抜き取りの範囲を試験のコメントに書く）。書き先があるときの `finishAlloc` が `StreamingEncoder`。`writeAnimationStyle` 全体を大きな `N` で作らない。根拠: FR-007・FR-008・SC-010-5・SC-010-8・`data-model.md` 3.1〜3.4（`Out.sink`）・`research.md` 5 節。 → 記録（2026-12-14）: 試験 7 件を足した（書き先つきが T003 の定数と同じで書き先なしとも一致・5 通り、<style> を 5,000 フレームで流して溜まり 64KB 未満、200 フレームで段取りが空で容量が増えない、書けない書き先で WriteFailed、keyframePositionDecimals の表、精度 5 が今の {d:.5} と同じ（N=1〜10,000 の 9 値の全 k）、隣り合う位置が重ならない（7 つの N で境目の近く各 1,000 と乱数 100,000 の抜き取り。範囲は試験のコメント））。宣言 style_drain_bytes と formatKeyframePosition（仮: {d:.5}）を svg_writer.zig の中に足した。svg_writer の 6 件が想定どおり赤、精度 5 の一致と T003 は緑。全体 442/453。
- [x] T028 [P] [US2] [書き出し] Animated SVG の書き出しの試験を書く（`src/export/video_exporter.zig`。赤でよい）。`exportMedia` の Animated SVG（ベクター・ハイブリッド・`auto` の途中切り替え・ループ回数 `2`）が T001 の定数と同じバイト列になること（今のコードで緑のはず。変えた後も同じ）。書けない保存先（権限の無いフォルダ・`/dev/full`）で EXP-020 の文が出ること。失敗が分かる時点が、権限の無いフォルダではファイルを開くとき（`prepareSvgFrame` の前）、`/dev/full` では書いている途中であること（赤でよい。T022 と同じく、`/dev/full` の試験は出力が 16KB を大きく超える大きさ・フレーム数で書く）。書き込み以外の失敗で書きかけのファイルが残ること（赤でよい）。`vector` で上限を超えたときの警告（`svg_over_limit`）が今と同じこと（009 の T031 が通ったまま）。根拠: FR-007・FR-008・FR-009・SC-010-5・SC-010-6・`contracts/output-files.md` 4.3 節。 → 記録（2026-12-14）: 試験「SC-010-6: Animated SVG opens the file first and keeps what it wrote on llvmpipe」を足し、補助 testOpenSeqMissingStep1 に引数 grid（1 段目を三角形 28,800 のグリッドにし、1 枚目で 16KB の緩衝を超える）を足した（T022 の呼び出しは false で中身は同じ）。バイト列の一致は T001 の SC-010-5 が確かめるので重ねない（試験のコメントに理由）。EXP-020 の 3 つの文（フォルダが作れない・0o555 で 0 枚目の準備より前の AccessDenied・/dev/full で 2 段目を読む前の NoSpaceLeft）と、書き込み以外の失敗で書きかけ（先頭 "<?xml"）が残ることを確かめる。手前を一時的に飛ばして、赤の 3 か所が狙いどおりであることを確かめて元に戻した。009 の svg_over_limit の試験は緑。全体 462 件中 460 通過。

### 実装

- [x] T029 [US2] [SVG] `AnimatedSvgWriter` と `Out` を 1 枚ずつ書く形にする（`src/export/svg_writer.zig`。`data-model.md` 3.1〜3.4、`research.md` 3・5 節）。`Out.drain` は書き先があれば溜まった分を書いて空にする（容量は残す）。`initToWriter` は先頭（ヘッダ・`<style>`・カラーバーの `<defs>`・背景）を作って流し、`addFrame` の後・`finish` の後に流す。`writeAnimationStyle` は、フレームごとの 2 行を書くたびに、溜まった分が `style_drain_bytes` 以上なら流す。切り替えの位置の小数の桁は `keyframePositionDecimals(frame_count)`。位置は `u128` の整数だけで計算して四捨五入し、整数の部分と、0 で埋めた小数の部分を書く（2026-12-14 に変更。`data-model.md` 3.4・`research.md` 5 節）。`finish` は `finishAlloc` と同じ末尾を書いて、`bytes` の無い `SvgResult` を返す。要素を作る関数と順は変えない。T027 を緑にし、T003 の値と今の `svg_writer.zig` の試験が変わらないこと。根拠: FR-007・FR-008・SC-010-5・SC-010-8。 → 記録（2026-12-14）: 案 C（2026-12-14 に利用者と決めた）。formatKeyframePosition を整数だけの計算にした（q = (2 × k × 100 × 10^桁 + N) / (2N) を u128 で求め、q / 10^桁 と 0 で埋めた q % 10^桁 を「.」でつなぐ。f64 の経路は残さない）。桁の表は max(5, 桁数 - 2) のまま。Out.drain・initToWriter・addFrame・finish・writeAnimationStyle の 64KB ごとの流しを本物にした。試験に、前に f64 で重なった組（N = 999,999,999 の k = 499,999,933・934 が 49.9999933・49.9999934）と、u32 の最大・8 桁の 0・1・N の値を足した。svg_writer 23/23（T027 の 7 件・T003 の定数・既存の試験）。全体 467/468（赤 1 件は T030 待ちの T028）。毎回の試験は抜き取り（範囲は試験のコメント）。別の使い捨ての試験（リポジトリの関数の写し、-OReleaseFast、約 55 秒）で N = 9,999,999・99,999,999・999,999,999 の k = 0..N のすべての隣り合う組を数え、重なりは 3 つとも 0 件。
- [x] T030 [US2] [書き出し] `writeAnimatedSvg`（`:2635-2685`）を、0 枚目の準備（`prepareSvgFrame`）の前にファイルを開き（16KB の `std.Io.File.Writer`）、`AnimatedSvgWriter.initToWriter` に書き先として渡す形にする（`src/export/video_exporter.zig`。`data-model.md` 4.3）。終わりに `finish` → `flush` → 閉じる → 大きさをファイルから読む（`SvgOutcome.bytes`）。`WriteFailed` はファイルの本当のエラーに戻して `recordedWriteError` で記録する。途中で失敗したときは緩衝を流さずに閉じる。補助スレッドには載せない（今と同じ）。`writeBytesFile` は 1 枚の SVG（`writeSvgStill`）が今のまま使う。T028 を緑にし、T001 の定数と `sc009_13_animated_svg` が変わらないこと。根拠: FR-007・FR-008・FR-009・SC-010-5・SC-010-6。 → 記録（2026-12-14）: writeAnimatedSvg を、0 枚目の準備（prepareSvgFrame）より前に createFile(.truncate = true) で開き、16KB の File.Writer を AnimatedSvgWriter.initToWriter に渡す形にした（開けないときは recordedWriteError で記録）。仕上げは finish → flush → 閉じる → 大きさをファイルから読む。svgFileError で WriteFailed（と flush の失敗）だけを file_writer.err に戻して記録し、ほかは記録せずに返す。途中で失敗したら緩衝を流さずに閉じ、書き手は initToWriter が成功した後だけ deinit。補助スレッドには載せない（今と同じ）。writeBytesFile は 1 枚の SVG だけが使う。uid 1000 で 468/468（権限の試験の未確認なし）。T028 が緑、APNG の SC-010-6 も緑のまま。

## Phase 6b: US1 の続き ターンテーブルの角度と断面スイープの位置を、フレーム番号から f64 で計算する（FR-013）

**Purpose**: 2026-12-14 の利用者の決定（spec の Clarifications）。各フレームの角度・位置を、前のフレームに足していく形でなく、フレーム番号から f64 で毎回計算し直す。ターンテーブルは 10,000 フレーム以下でも画素がわずかに変わることを受け入れる（SC-010-9 から外した）。断面スイープは今と同じ値（SC-010-11）。`camera.zig`・断面の型は変えない。

### 確かめ方（先に書く）

- [x] T052 [US1] [書き出し] 試験を書く（`src/export/video_exporter.zig`。赤でよい。SC-010-10・SC-010-11）。SC-010-10: `frameState` を描かずに呼び、`FrameState.cam.yaw_rad`（`clampState` の後）と `FrameState.slice_pos` を、f64 で計算した正しい値（ターンテーブルは始めの角度 ＋ 1 周の i/N、断面スイープは i/(N−1)）と比べる。N は 2・3・60・10,000・2^24・2^24+2・6,588,398・`u32` の最大。小さな N は全フレーム、大きな N は最初・真ん中・最後の近くと抜き取りのフレーム。差はターンテーブルが 1×10^-6 ラジアン未満（カメラの f32 の折り返しの丸めを含む）、断面が f32 の ULP の半分以下。フレームの順に戻らないこと（ターンテーブルは 1 周の折り返しを除く）。SC-010-11: 今の f32 の式を試験の中に写し、N = 2〜10,000 の全組で断面スイープの値が今と同じこと（Debug で時間がかかりすぎるなら抜き取りにし、範囲を試験のコメントと記録に書く）。根拠: FR-013・SC-010-10・SC-010-11・`data-model.md` 1.5・`contracts/output-files.md` 5 節・`research.md` 12・13 節。 → 記録（2026-12-14）: frameState を描かずに呼ぶ試験 3 件を足した。SC-010-10 ターンテーブル（始めの角度 0.65・0・-3・2.5 で clampState 後の yaw が f64 の正しい値と 1e-6 rad 未満、隣への 1 歩が 2π/N と 2e-6 未満で戻らない、N≤10,000 は折り返し 1 回以下）、SC-010-10 断面スイープ（slice_pos が i/(N−1) から ULP の半分以下で減らない）、SC-010-11（N=2〜10,000 の全組で今の f32 の式と同じ）。N は 2・3・60・10,000・2^24・2^24+2・6,588,398・u32 の最大。10,000 以下は全フレーム、それより大きい N は先頭・真ん中・末尾・固定の種の乱数の各 1,000 フレーム（範囲は試験のコメント）。断面スイープは今のコードで赤（N=16,777,218、i=1）。ターンテーブルは今の f32 の式でも抜き取りの範囲で許すずれに収まり緑（仕様の許す範囲のため）。SC-010-11 は固定で緑。

### 実装

- [x] T053 [US1] [書き出し] `turntableYawOffset`・`sweepPosition`（f64）を足し、`frameState`（`video_exporter.zig:2727-2742`）から呼ぶ。f32 に直すのは、カメラの角度と断面の位置の 2 か所だけ。`camera.zig` は変えない。T052 を緑にする（T052 の後。同じファイル）。根拠: FR-013・`plan.md` Design 8。 → 記録（2026-12-14）: pub fn turntableYawOffset・sweepPosition（f64）を frameState の前に足し（data-model 1.5）、frameState から呼ぶ形にした。f32 に直すのはターンテーブルの cam.yaw_rad（その後は今と同じく clampState）と断面スイープの slice_pos の 2 か所だけ。camera.zig は変えず。試験「SC-010-10: turntableYawOffset and sweepPosition are the f64 values of the frame number」（8 つの N で i = 0・1・N/2・N−2・N−1）を足した。T052 の断面スイープの赤が緑、ターンテーブルと SC-010-11 は緑のまま。全体 468 件中 466 通過（赤 2 件は Animated SVG の作業中の試験）。
- [x] T054 [US1] [書き出し] T053 の後、`sc009_13_*` の 8 件と T001〜T003 の定数が変わらないこと、GUI の試験 T011（GUI と CLI のフレームが一致する）が緑であることを確かめ、件数と結果を [指揮者] に送る。変わったときは直さずに [指揮者] に知らせる（ターンテーブルが 3 フレームの 1 件は、変わらない見込み。`research.md` 12 節）。根拠: SC-010-9・SC-010-11。 → 記録（2026-12-14）: T053 の後（466/468）と T030 の後（468/468）の 2 回流した。SC-009-13 の 8 件は緑で定数は 009 の値のまま（ターンテーブル 3 フレームの 1 件を含む）。T001〜T003 の SC-010-5 の定数（exportMedia 8 件・apng_writer 3 件・svg_writer 6 件）も変わらず緑。GUI の「GUI export motion … (009 T011, SC-009-5, FR-008)」、008 の progress hook の試験、FR-011 の vector の上限の警告の試験も緑。

---

## Phase 7: W2 実装の直後の試験

**Purpose**: 実装がすべて終わった直後に、`zig build test` だけを流す。

- [x] T031 [指揮者] `run zig build test --summary all` を流す。試験の件数が T004 の件数より減っていないこと、`validation_errors: 0`、T001〜T003 の定数と `sc009_13_*` の 8 件（すべて）が変わっていないこと（これとは別に、`server.zig:5139-5146` は T016 が直した）を確かめる。008 の progress hook の 2 件（`video_exporter.zig:4694`・`4779`）が通ること。落ちて、原因が書き方の変更の結果の違い（APNG の失敗の時点・残るファイル）なら、`research.md` 8 節の見込みと違うので、直さずに指揮者が方針を決める。上の `run()`（uid 1000）で、新しいキャッシュのボリュームを使って流す（権限の試験を飛ばさない）。あわせて `quickstart.md` 2 節の `grep` を流す（SC-010-2: 上限の `10000`・`10_000` が `server.zig`・`commands.zig`・`video_exporter.zig` の `validateConfig` に 0 件、SC-010-7: `frame_\{` が `sequenceFramePath` の中だけ）。落ちたときは、下の「進め方」の「落ちたとき」に従う。根拠: SC-010-1・SC-010-2・SC-010-5〜SC-010-9。 → 記録（2026-12-14）: W2。uid 1000・新しいキャッシュ（p3-010-w2-cache・p3-010-w2-gcache）で 14/14 steps・468/468、exit 0（T004 の 431 件から増えた）。権限の試験の未確認の表示 0 件（飛ばされずに流れた）。T001〜T003 の定数・SC-009-13 の 8 件・008 の progress hook の試験・validation の試験を含めすべて緑（試験の出力に validation_errors の行は出ず、009 の W2 と同じく試験の合否で見た）。research.md 8 節の見込みと違う落ち方は無し。SC-010-2: grep '\b10_?000\b' server.zig・commands.zig は 0 件、'frame_count.*\b10_?000\b' video_exporter.zig は 0 件。SC-010-7: 'frame_\{' は video_exporter.zig:884（sequenceFramePath の中）の 1 件だけ。

## Phase 8: simplify → W3

**Purpose**: 実装がすべて終わってから、実装の担当とは別の [simplify] の担当が、010 の変更全体に 1 回かける。その間、ほかの担当は手を止める。

- [x] T032 [simplify] `/simplify` を、010 のまだコミットしていない変更全体に対して行う。振る舞いを変えない。T001〜T003 の定数、`sc009_13_*`、受け渡しの約束の名前、`contracts/` の決まりを変えない。他の人が移しただけのコード・テストは書き換えない。変えたファイルと理由を一覧にする。根拠: FR-008・SC-010-5・SC-010-9。 → 足すこと（2026-12-14、利用者と決めた）: `svg_writer.zig` で、切り替えの位置（`formatKeyframePosition`。分子 `k × 100`・分母 N・桁は `keyframePositionDecimals`）と全体の再生時間（`writeAnimationStyle` の `animation-duration`。今は `f64` の N / fps を `{d:.4}`。分子 N・分母 fps・桁 4）を、分子・分母・桁を受けて `u128` で四捨五入した文字列を作る 1 つの関数で書く形にまとめる。指揮者が p3-dev の使い捨ての試験（`/tmp/claude-1000/s/797938149917/scratchpad/u128chk/dur.zig`）で、N = 1..10,000 と fps = 1..120 のすべての組で、整数で書いた再生時間が今の `{d:.4}` と同じ文字列になること（違い 0 件）を確かめた。T003 の定数が変わらないこと。 → 記録（2026-12-14）: 変えたもの: (1) svg_writer.zig に formatRoundedQuotient（分子・分母・桁 → u128 の四捨五入）を足し、formatKeyframePosition はこれを呼ぶだけに、animation-duration もこれで書く（fps 0 は今と同じく 1）。試験「010 T032: animation-duration in integers equals the pre-010 f64 {d:.4}」（N = 1..10,000・fps = 1..120 の全組、範囲は絞らず）を足した。(2) video_exporter.zig: svgFileError を fileWriteError に改名して APNG と SVG で使い、apngWriteError（data-model 4.1）はこれを呼ぶ 1 行に。flush → 記録 → 閉じる → 大きさの流れを flushCloseAndSize にまとめた（009 の GIF は変えず）。sequenceFramePath の桁を log10_int の 1 行に。SC-010-6 の試験の 7 回の塊を補助 expectExportWriteFailure に。(3) long_frames.sh: remove_out の重複・増え方の 2 回の計算・Python の seek の式を整理（bash -n と小さな値で all checks passed）。見送った案（理由）: finish と finishAlloc の重複（010 より前の finishAlloc を書き換える）、SVG の finish を書き先なしで呼んだときの assert と APNG の StreamingEncoder の食い違い（振る舞いが変わる）、10,000 フレームの組み立てを 1 回減らす（T021・T027 の直接の比較が減る）、addFrame で out を通さず書き先へ直接書く（T025・data-model 2.1）、checkFrameCount を validateConfig へ（data-model 1.3）、書き手をいつも Writer に書く形に（data-model 2.1・3.1）、ApngState と GifState の統合（009 の書き換え）、enc_live を無くす（data-model 4.1）、CLI と MCP の同じ中身の数える補助（009 の補助）、case.name の比べ方（軽微）。uid 1000 で 14/14 steps・469/469、exit 0、未確認 0 件。sc010_5_*（video_exporter 8・apng 3・svg 6）と sc009_13_* 8 件は簡素化の前と同じ値で緑。zig fmt の指摘は前後で同じ 2 行（010 の行ではない）。
- [x] T033 [指揮者] W3: `run zig build test --summary all` だけを、T031 と同じ見方で流す。根拠: SC-010-9。 → 記録（2026-12-14）: W3。uid 1000・新しいキャッシュ（p3-010-w3-cache・p3-010-w3-gcache）で 14/14 steps・469/469、exit 0（W2 の 468 件に T032 の 1 件）。未確認の表示 0 件。簡素化の前の写しと比べて、定数の行（video_exporter 16・svg_writer 6・apng_writer 3）は同じ。簡素化で変わったのは svg_writer.zig と video_exporter.zig だけ（diff -rq）。

## Phase 9: improve-code（Opus の案出し、Fable の査読）→ W4

**Purpose**: 提案までを出し、査読してから、採るものだけを直す。

- [x] T034 [improve] `/improve-code` を、010 で足した・変えた行（`src/export/video_exporter.zig` の `FrameSink` の `apng`・`writeAnimatedSvg`・`sequenceFramePath`・`resolveFrameCount`、`src/export/apng_writer.zig`・`src/export/svg_writer.zig` の書き先への流し、`src/cli/commands.zig`・`src/mcp/server.zig` のフレーム数の決め方）に対して行い、改善案の一覧（効果・トレードオフ・根拠つき）を出す。コードは書き換えない。根拠: FR-006・FR-007・FR-012。 → 記録（2026-12-14）: 案 14 件（T032 で見送った 10 案を 1 対 1 で評価、新しい 4 案: sweepPosition の前提・APNG の失敗の後の約束の doc・緩衝 16 * 1024 の定数化・CLI の --frames を ?u32 1 つで持つ）。一覧は /tmp/claude-1000/s/797938149917/scratchpad/improve-010/proposals.md。各案に 010 の行か・008/009 に触るか・振る舞いとログへの影響・食い違う data-model 等の節・確かめた事実と見込みの区別を書いた。測った値: APNG のチャンクを書き先へ直接書く案でバイト列が同じ・apng_writer 26 件通過、store で 1280x720 −5.3MB（約 3%）・7680x4320 −127MB（約 12%）、default は −0.9MB（Debug で 1 回ずつ）。10,000 フレームの APNG の試験の符号化を 1 回減らすと 7.2〜7.6 秒 → 4.3 秒。checkFrameCount を validateConfig へ移す案は MCP の文が変わる（振る舞いが変わる案）。担当 1 人で行った（利用者の方針の並列を指示に書き漏らした。並列の知らせは一覧が書かれた後に届いた）。
- [x] T035 [査読] T034 の一覧を、作り手とは別の新しい Fable が査読する（渡すものは「書き方」の [査読] のとおり）。各案を、(a) 010 の範囲内か、(b) 他の人が移しただけのコード・テストを書き換えていないか、(c) 振る舞いが変わらないか、で採る・採らないに分ける。範囲外・移しただけのコードは採らない。main から振る舞いが変わって、監視・発報・ログの数え方に効く案は、採らずに「相談が必要」の案として別に出す。根拠: FR-008・SC-010-9。 → 途中の記録（2026-12-14）: T034 の 14 案を Fable が査読（16 項目に分けて 採る 5・採らない 9・相談 2。全文 /tmp/claude-1000/s/797938149917/scratchpad/review-010/review.md）。採る: 案 2（SVG の finish を書き先なしで StreamingEncoder に）・案 4 の doc・案 5 の 010 の 2 か所（16KB の定数）・案 12（10,000 フレームの試験の符号化を 1 回減らす）・案 14（試験の件を表の欄で選ぶ）。相談の 2 案は、利用者に判断を任された指揮者が、仕様どおり今のままと決めた: 案 6（checkFrameCount を validateConfig へ。MCP の文が変わり data-model 1.3・4.2・contracts 3 節・plan 3 節と食い違う）、案 10（enc_live をやめる。data-model 4.1 の GifState と同じ形と食い違う）。T034 で見ていなかった範囲（turntableYawOffset・sweepPosition と long_frames.sh）を、2 つの担当が並列で補っている（利用者が判断を任せた）。その案の査読の後に完了とする。 → 記録（2026-12-14、完了）: 補った範囲の 10 案（案 15、long_frames.sh の案 31〜39）を同じ Fable が査読（採る 3・採らない 4・相談 3。review.md の末尾の節）。採る: 案 32・34・36（[小変更] が long_frames.sh に入れ、偽の p3 と本物の p3（小さな値）で確かめた）。採らない: 案 15（前の案 3 と同じ判断）・37・38・39。相談の 3 案は利用者が決めた: 案 33（終わりの印も確かめる）は採る、案 35 は FAIL の組だけ測り直す形で採る、案 31（自己試験）は採らない。[小変更] が入れ、偽の p3（途中で切れたファイル・1 回目だけメモリが増える p3）で FAIL と測り直しが働くこと、本物の p3（小さな値）で all checks passed を確かめた。quickstart.md 5 節・research.md 11 節・T005・T046 を合わせて直した。
- [x] T036 [P] [書き出し] 採った案のうち、`src/export/video_exporter.zig` の分を直す（無ければ省く）。T001 の定数と `sc009_13_*` は書き換えない。根拠: T035 の査読の結果。 → 記録（2026-12-14）: (1) 案 5 の 010 の 2 か所: 定数 stream_write_buf_len（16 * 1024。doc に「GifState.write_buf writes the same value directly.」）を足し、ApngState.write_buf と writeAnimatedSvg の write_buf をこれにした。009 の GifState.write_buf は変えず。(2) 案 14: 試験「SC-010-5 … on llvmpipe」の Case に欄 vector_then_one_raster を足し、追加の確かめ（<polygon> があり <image> がちょうど 1 つ）を case.name の文字列でなくこの欄で選ぶ形にした。定数 sc010_5_*・sc009_13_* は触らず。uid 1000 で 470/470、権限の試験の未確認なし。
- [x] T037 [P] [APNG] 採った案のうち、`src/export/apng_writer.zig` の分を直す（無ければ省く）。T002 の定数は書き換えない。根拠: T035 の査読の結果。 → 記録（2026-12-14）: (1) 案 4 の doc: ApngEncoder の Streaming の説明と initToWriter の doc に、SVG と同じ言葉で「On any error, stop writing and call `deinit`.」を足した（frames_written の行は動かさず）。(2) 案 12: T021 の 10,000 フレームの試験は、書き先つきのバイト列が sc010_5_apng_10000_frames と同じことだけを見る形にし、コメント「The buffering encoder giving the same constant is checked by the T002 test.」を書いた。testExpectStreamMatches・T002 の試験・定数 3 つは変えず。その試験の時間（Debug、3 回）は 5,171・5,082・4,940ms → 2,674・2,834・3,164ms。apng_writer 26/26、全体 470/470（uid 1000）。
- [x] T038 [P] [SVG] 採った案のうち、`src/export/svg_writer.zig` の分を直す（無ければ省く）。T003 の定数は書き換えない。根拠: T035 の査読の結果。 → 記録（2026-12-14）: 案 2: AnimatedSvgWriter.finish の std.debug.assert(self.out.sink != null) を、APNG の finish と同じく「sink が無ければ error.StreamingEncoder」に替え、finish と SvgError.StreamingEncoder の doc を合わせた。試験「finish on a writer without a sink is StreamingEncoder」（init の書き手で StreamingEncoder、そのあと finishAlloc で </svg> まで書ける）を足し、直す前に assert の panic（赤）を確かめてから直した。svg_writer 25/25、全体 470/470（469 から 1 件増）。T003 の定数と既存の試験は変えず、直す前の控えとの差分は 3 か所だけ。
- [x] T039 [P] [CLI・MCP] 採った案のうち、`src/cli/commands.zig`・`src/mcp/server.zig` の分を直す（無ければ省く）。根拠: T035 の査読の結果。 → 記録（2026-12-14）: 査読（T035）で採った案に、このファイルの分は無かったので省いた。
- [x] T040 [P] [GUI接続] 採った案のうち、`src/render/vk_context.zig` の分を直す（無ければ省く）。根拠: T035 の査読の結果。 → 記録（2026-12-14）: 査読（T035）で採った案に、このファイルの分は無かったので省いた。
- [x] T041 [P] [画面] 採った案のうち、`src/ui/studio_overlay.zig` の分を直す（無ければ省く）。根拠: T035 の査読の結果。 → 記録（2026-12-14）: 査読（T035）で採った案に、このファイルの分は無かったので省いた。
- [x] T042 [指揮者] W4: `run zig build test --summary all` だけを、T031 と同じ見方で流す。根拠: SC-010-9。 → 記録（2026-12-14）: W4。背景のコマンドで、uid 1000・新しいキャッシュ（p3-010-w4-cache・p3-010-w4-gcache）で 14/14 steps・470/470、exit 0（W3 の 469 件に T038 の 1 件）。未確認の表示 0 件。簡素化の前の写しと比べて定数の行（video_exporter 16・svg_writer 6・apng_writer 3）は同じ。改善案の直しで変わったのは apng_writer.zig・svg_writer.zig・video_exporter.zig（と tools/export/long_frames.sh）。

## Phase 10: W5 全部の確認

**Purpose**: 完了のゲート。コマンドは Docker の `p3-dev:latest` で行う（T046 だけホスト）。指揮者が背景のコマンドで 2〜3 本ずつ同時に流す。

- [x] T043 [指揮者] 全部の確認（Quint 以外）。根拠: 憲章 III・VI、SC-010-9。 → 記録（2026-12-14）: 背景のコマンドで 2〜3 本ずつ流した（ログ 010logs/）。zig build test（uid 1000・新しいキャッシュ p3-010-w5-cache）は 14/14 steps・470/470、exit 0、未確認の表示 0 件（T004 の 431 から増えた）。spirv-val は shaders/spv の 4 つすべて通過、git status --short shaders/ は空。5 ターゲットのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）はすべて終了コード 0。e2e.sh（--network none、uid 1000）は 1 回目（長い試験 T046 と同時）で ok 45・FAIL 2: 7680x4320 の MP4 が png_sequence に戻った。dmesg に「Out of memory: Killed process … (ffmpeg) … anon-rss:4071540kB」があり、ホスト（7.6GB、スワップ 2GB をほぼ使い切り）のメモリ不足で ffmpeg が止められたため。010 は ffmpeg の経路を変えていない。T046 の後に単独で流し直し、ok 47・FAIL 0・all checks passed（7680x4320 も av1,7680,4320,2）。009 の W5 と同じ件数。e2e と長い試験は同時に流さない。
  - `run zig build test --summary all`: すべて通る。`validation_errors: 0`。件数が T004 より減っていない。
  - `spirv-val`: `shaders/spv/` のすべてが通る。`git status --short shaders/` が空（shader を変えていない）。
  - 5 ターゲットのクロスビルド（`for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do run zig build -Dtarget="$t" || echo "FAILED: $t"; done`）: 5 つとも終了コード 0。
  - `tools/ffmpeg/e2e.sh`（`--network none`）: すべて通る（009 の W5 と同じ ok 47・FAIL 0）。
- [x] T044 [指揮者] Quint の全モデルの `typecheck`・`run`・`verify` を流す: `specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`。010 は新しいモデルを足さず、どれも直していないので、結果が 009 の完了のときと同じ（`[ok]`）であることを確かめる。引数は 009 の tasks.md の T057 と同じ（008 は `run --invariant=allInvariants --max-samples=100000 --max-steps=40` と `verify --invariant=allInvariants --max-steps=20`、約 270 秒。001・002・003・005 は `run --invariant=allInvariants --max-samples=1000` と `verify --invariant=allInvariants --max-steps=10`）。モデルを容器の中に写して流す（読み取り専用で渡すと `verify` が `_apalache-out` を作れずに止まる）。根拠: 憲章 III・plan の「Quint のモデルの要否」。 → 記録（2026-12-14）: p3-dev で、モデルを容器の中（/tmp/q）に写して背景で流した（スクリプト /tmp/claude-1000/s/797938149917/scratchpad/010logs/quint.sh、ログ w5-quint.log）。5 つとも typecheck・run・verify が終了コード 0。verify は 001 [ok]（33 秒）、002 [ok]（12 秒）、003 [ok]（15 秒）、005 [ok]（288 秒）、008 [ok]（283 秒）。009 の完了のときと同じ [ok]（時間は長い試験と同時に流したので 005・008 が延びた）。
- [x] T045 [指揮者] `quickstart.md` の 4 節（CLI・MCP）を手で流し、期待のとおりになることを確かめる。CLI: `--frames 10001` の GIF が `frames_written` 10001・終了コード 0（約 7 分）、`--frames 0` が `InvalidExportConfig`・終了コード 1、`--frames 4294967296` が `invalid --frames`・終了コード 2、`-o s/` の連番PNG（`--frames 10000`、約 7 分）が `frame_00000.png`〜`frame_09999.png`。MCP: `<pvd30>`（同じ `.vtk` を 30 回指す `.pvd`）で `mode: "timeseries"`・`mode` なしが `frames_written` 30、`mode: "turntable"` が 60、`frames: 0` が `Export frames 0 out of range (must be >= 1)`、`tools/list` の `frames` に `maximum` が無い。`quickstart.md` 2 節の対応が T014〜T017・T021〜T024・T027・T028 の試験で足りているかも見る。根拠: SC-010-1・FR-003・FR-004・`quickstart.md` 4 節。 → 記録（2026-12-14）: p3-dev（uid 1000）で、010 の入ったビルド（T046 と同じ写し）と 1 ステップの model.vtk・30 ステップの pvd30.pvd で流した（スクリプトとログは /tmp/claude-1000/s/797938149917/scratchpad/t045/）。CLI: --frames 10001 の GIF は frames_written 10001・exit 0・validation_errors 0（37 秒）、--frames 0 は「error: export failed: InvalidExportConfig」・exit 1、--frames 4294967296 は「error: invalid --frames '4294967296'」・exit 2、-o s/ の連番PNG（--frames 10000）は frames_written 10000・exit 0（47 秒）で 10000 ファイル、frame_00000.png・frame_00001.png …… frame_09999.png。MCP: tools/list の frames は {"type":"integer","minimum":1}（maximum なし）、pvd30 で mode timeseries と mode なしが frames_written 30、turntable が 60、frames 0 が isError true と「Export frames 0 out of range (must be >= 1)」。quickstart 2 節の各項目は T014〜T017・T021〜T024・T027・T028・T052〜T054 の試験（記録の名前）に対応していて、足りないものは無かった。かかった時間は見込み（約 7 分）より短かった（64x64 で 1 フレーム約 4〜5ms）。
- [x] T046 [指揮者] 長い試験を 1 回流す（ホストで。`p3-dev` で作った `zig-out/bin/p3` を `--software` で使う）。`tools/export/long_frames.sh memory`（SC-010-3。数分）と `tools/export/long_frames.sh long`（SC-010-4。約 1 時間）。結果（各形式の最大メモリ・かかった時間・フレーム数・連番PNG の名前・終わりの印、`memory` で測り直した組があればその 2 回の値）をこのタスクの行の末尾に書く。期待に届かなければ、直さずに指揮者が [書き出し]・[APNG]・[SVG] のどれに戻すかを決める。1280x720 の 20,000 フレームの最大メモリは測らない（外挿は未確認。未確認の欄）。根拠: SC-010-3・SC-010-4・FR-006・FR-007・FR-010・`quickstart.md` 5 節。 → 記録（2026-12-14）: ホストで、p3-dev で作った 010 の入った zig-out/bin/p3（Debug の既定のビルド、14:16 に作り /tmp/claude-1000/s/797938149917/scratchpad/p3-010-long/p3 に写して使った）を P3_BIN で渡して流した（ログ 010logs/t046.log）。memory（SC-010-3、256x144、200 → 1,600 フレーム、最大メモリ KB / 秒）: APNG 231,480 → 231,440（−40）8.8 → 103.8、Animated SVG 233,968 → 234,136（+168、hybrid）13.0 → 130.2、GIF 231,880 → 237,216（+5,336）12.2 → 95.1、連番PNG 231,636 → 231,656（+20）15.3 → 162.5。APNG・Animated SVG の増え − max(GIF, 連番PNG) は −5,376・−5,168 で 10,240 以内（main の APNG は約 +29MB だった）。測り直した組は無し。1280x720 の Animated SVG は 50 → 600 フレームで 251,200 → 251,708（+508、hybrid。010 より前は +72,720）。12 分 48 秒、all checks passed。long（SC-010-4、64x64、1,000 → 20,000 フレーム）: 4 形式とも exit 0・frames_written 20000。APNG は acTL 20000・fcTL 20000・最後のチャンク IEND、Animated SVG は class="p3f" 20000・末尾 </svg>、GIF は画像 20000・最後のバイト 0x3B、連番PNG は 20000 ファイル・全ファイルの末尾が IEND・名前が frame_00000.png〜frame_19999.png。最大メモリ（KB）と 20,000 フレームの時間: APNG 231,948 → 238,576（+6,628）667 秒、Animated SVG 234,864 → 235,904（+1,040）780 秒、GIF 231,492 → 237,420 660 秒、連番PNG 232,176 → 233,056 782 秒。50 分 51 秒、all checks passed。e2e と Quint・T045 を同時に流していたので、時間はその影響を受けている。

## Phase 11: W6 WSLg の窓の確認

**Purpose**: `quickstart.md` 6 節を、WSLg の窓で行う（`tools/wslg/x11.py`）。

- [x] T047 [指揮者] `quickstart.md` 6 節を、写した画面と、できたファイルの数え方（5 節の `python3 -I`）で確かめる。ステップ 10,001 の `.pvd`（同じ `.vtk` を 10,001 回指す）を `DISPLAY=:0` で開き、窓を 800x600 に縮めて、GIF・「時系列」・大きさ「窓の大きさ」で書き出し、書き出し中のカードの「`<数> / 10001 フレーム`」、完了のモーダル（「書き出しに失敗しました: InvalidExportConfig」が出ない）、できた GIF のフレーム数が 10,001 であること、かかった時間を記録する。p3 の終わりの出力が `validation_errors: 0`（p3-dev の中から WSLg に出す。009 の W6 と同じ）。確かめられなかったものは「未確認（理由）」にする（下の「未確認の欄」）。根拠: FR-005・SC-010-1・`quickstart.md` 6 節。 → 記録（2026-12-14）: p3-dev（uid 1000、Khronos の検証層 1.4.341 あり）から WSLg（DISPLAY=:0）に、010 の入ったビルド（T046 と同じ写し）を出し、同じ model.vtk を 10,001 回指す pvd10001.pvd を開いた（写しは /tmp/claude-1000/s/797938149917/scratchpad/t047/shots/）。窓を 800x600 にすると、上の帯の［書き出し］が窓の外に出て押せない（010 は上の帯を変えていない。もとからの配置。後の「見た目と操作」の feature の候補）。そのため 1280x800 でモーダルを開いてから 800x600 に縮めた。GIF・「時系列」・「窓の大きさ（800 × 600）」が選ばれたことを写して見た。書き出し中のカードに「355 / 10001 フレーム」（押してから 8 秒）。15:22:46 に押し、GIF の最後の書き込みは 15:27:01（約 4 分 15 秒）。完了のモーダル「書き出し完了 /out/p3_export.gif」が出て、「書き出しに失敗しました: InvalidExportConfig」は出なかった。できた GIF は 800x600、167,290,745 バイトで、long_frames.sh の count_in_file の数え方で 10001 フレーム・最後のバイト 0x3B。［OK］の後に WM_DELETE_WINDOW で閉じ、終わりの出力は validation_errors: 0。未確認は無し。出力（ディスク上の /home/kitamura/p3-w6-out）は確かめた後に消した。

## Phase 12: converge と現行仕様への書き写し

- [x] T048 [converge] 実装に関わっていない新しい Opus が `/speckit-converge` を行い、spec・plan・この tasks に対して、まだ作っていない作業が残っていないかを見る。残りは、このファイルの末尾に新しい節として足す（既存の節は書き換えない）。根拠: 全 FR・SC。 → 記録（2026-12-14）: 実装に関わっていない新しい Opus が /speckit-converge を行った。spec（FR-001〜013・SC-010-1〜11・受け入れの場面・Edge Cases）・plan・data-model・contracts・tasks・憲章を、src の 7 つのファイルと tools/export/long_frames.sh と突き合わせ、作り残しは無し（converged）。tasks.md に節は足していない。新しいキャッシュ（p3-010-conv-cache・p3-010-conv-gcache、uid 1000）で 14/14 steps・470/470・exit 0、未確認の表示 0 件。T045〜T047 に使ったビルド（14:16）は src の最終更新（13:45）より後で、記録は今のコードに当てはまる。残りにしなかったもの: specs/current/spec.md への書き写し（T050 にある）、spec・tasks に書いた行番号のずれ（書いた時点の番号）。
- [x] T049 [指揮者] 下の「未確認の欄」を、実際に確かめた結果で埋める。確かめられなかったものは「未確認（理由）」のまま残す。根拠: SC-010-3・SC-010-4・SC-010-8。 → 記録（2026-12-14）: 未確認の欄の 6 件のうち、2 件を確かめた結果に書き換えた（WSLg の書き出しは T047、空き・権限は T031・T042・T043 の記録）。1 件（1280x720 の 20,000 フレーム）は未確認のまま、T046 の近い値（1280x720 の Animated SVG 50 → 600 フレームで +508KB）を書き足した。残る未確認は 4 件（ブラウザの 8 桁の百分率、1280x720 の 20,000 フレーム、APNG の通し番号 2^31 − 1 の実物、本物の ffmpeg のメモリ）で、どれも理由つき。直す前の写しは /tmp/claude-1000/s/797938149917/scratchpad/tasks-before-T049.md。
- [x] T050 [小変更] `specs/current/spec.md` に、010 の差分を書き写す。最後の段階（T043〜T049 の後）に行う。根拠: `spec.md` の「現行仕様との差分」。 → 記録（2026-12-14）: [小変更] が specs/current/spec.md に書き写した。EXP-019（GUI の時系列の項を EXP-022 に置き換え、出典に 010/FR-005）、EXP-021（MCP の時系列で frames を省くとステップ数、出典に 010/FR-003・FR-004）、EXP-022・EXP-023・EXP-AC13 を追加、p3_export_media の frames、ExportConfig の frame_count、QA-009 に 2026-12-14 の確認状況、末尾に新しい節「010 の反映で分かった、main からの変化（2026-12-14）」の 12 項目。書き写しの前の控えは /tmp/claude-1000/s/797938149917/scratchpad/before-T050/spec.md。
  - 追加（ADDED）: EXP-022・EXP-023・EXP-AC13。
  - 変更（MODIFIED）: EXP-019（`:493` の GUI の時系列の上限の項を「ステップ数にかかわらず全ステップを順に書き出す（EXP-022）」に置き換え、出典に 010/FR-005 を足す）、インターフェース一覧 `p3_export_media` の入力（`:775`。`frames`）、EXP-021 の「ほかの既定値は今と同じ」（`:504`。MCP の時系列で `frames` を省くとステップ数）、主なエンティティ `ExportConfig`（`:798`。`frame_count`）、節「009 の反映で分かった、main からの変化」の 1025 行目（既存の文は残し、010 で解消したことを新しい節に足す）。
  - 確認状況の行に日付と結果を書く（009 の反映と同じ形）。削除（REMOVED）: なし。
  - 「main から振る舞いが変わり、ログや出力の数え方に効くもの」（spec の差分の節の 12 項目）を、新しい節「010 の反映で分かった、main からの変化」に書き写す。
- [x] T051 [指揮者] T050 の書き写しを確かめる。`spec.md` の「現行仕様との差分」の各項目が `specs/current/spec.md` に入っていること、ほかの節を書き換えていないこと（009 の書き写しもまだコミットしていなければ、`git diff` でなく、書き写しの前の控えと比べる）。違いがあれば [小変更] に戻す。根拠: `spec.md` の「現行仕様との差分」。 → 記録（2026-12-14）: 控えと diff で比べた。消えた行は 6 行だけで、どれも T050 で置き換えると決めた所（EXP-019 の GUI の項と出典、EXP-021 の本文と出典、p3_export_media の入力、ExportConfig）。ほかは足しただけ。EXP-022・EXP-023・EXP-AC13・QA-009 の確認状況・新しい節（12 項目、spec の差分の節と同じ数）が入っていた。T050 の項目に無かった冒頭の 2 か所（更新日を 2026-12-14 に、「この文書について」の反映した feature に 010 を足す）は、009 の書き写しと同じ形に指揮者が直した。[小変更] に戻すものは無し。

## 未確認の欄

実機・環境の都合で確かめられないものは、ここに「未確認（理由）」と書く。確かめられたものは、確かめた方法と結果に書き換える（T049）。

- ブラウザが 8 桁の百分率（`10^9` フレーム以上の Animated SVG の切り替えの位置）を区別して表示するか: 未確認（10,000,000 フレームの書き出しが手元で約 5 日かかり、実物を作れない）。文字列として隣り合う位置が重ならないことは T027 の抜き取りで確かめる。
- 1280x720 の APNG・Animated SVG（ハイブリッド）で 20,000 フレーム以上のときの最大メモリ・ファイルの大きさ（外挿 約 3.3GB・約 3.9GB）: 未確認（T046 は 64x64 と 256x144 だけを測る。1280x720 の 20,000 フレームは 1 形式で数時間かかる）。近い値として、T046 の memory で 1280x720 の Animated SVG を 50 → 600 フレームにしたときの最大メモリの増えは +508KB（010 より前は +72,720KB）。
- APNG の通し番号が `2^31 - 1` に届く実際の書き出し（約 `2^30` フレーム）: 未確認（手元の速さで 1 年以上かかる）。境目の値の試験（T021）で確かめる。
- 本物の ffmpeg が長い動画で使うメモリ: 未確認（範囲外。手元に ffmpeg が無い。偽の ffmpeg で p3 の側が溜めないことだけ確かめた）。
- WSLg での 10,001 フレームの書き出しの時間と、GUI の窓での確認: 確かめた（T047、2026-12-14）。p3-dev から WSLg に出し、800x600・GIF・「時系列」で、書き出し中のカードに「355 / 10001 フレーム」、約 4 分 15 秒で「書き出し完了」、InvalidExportConfig は出ない。GIF は 800x600・10,001 フレーム・最後のバイト 0x3B。終わりの出力は validation_errors: 0。
- 空きの無いファイルシステム・権限の無い保存先: 確かめた（T031・T042・T043、2026-12-14）。T022・T023・T024・T028 の試験を uid 1000 のコンテナで流し（権限は `chmod 555`、空きは `/dev/full`）、未確認の表示は 0 件で、どれも通った（W5 で 470/470）。

## 依存と並べ方

- T001・T002・T003・T004 → すべての実装。T005 は T046 の前ならいつでも。
- Phase 2: T006・T007・T008 は並べてよい（ファイルが別）。
- Phase 3: T009 は T006 の後。T010・T011・T012 は並べてよい（別の担当）で、T006 の後。T013 は T009・T010 の後（同じファイル）。
- Phase 4: T014 → T018（同じファイル。T013 の後）。T015・T016・T017 は並べてよい。T019・T020 は T018 の後（同じ担当の T019 → T020）。
- Phase 5: T021（[APNG]）と T022（[書き出し]）・T023・T024 は並べてよい。T025 は T021 の後、T026 は T025 と T022 の後。
- Phase 6: T027（[SVG]）と T028（[書き出し]）は並べてよい。T029 は T027 の後、T030 は T029 と T028 の後。Phase 5 と 6 の書き手（T025・T029）は並べてよい。
- Phase 6b: T052 → T053 → T054（同じファイル）。T018（同じファイル）の後に始める。Phase 5・6 の [書き出し]（T022・T026・T028・T030）とは同じファイルなので、同時に手を入れない。
- Phase 7（T031）は Phase 3〜6 と 6b のすべての後。T032 → T033 → T034 → T035 → T036〜T041（並べてよい）→ T042 → T043・T044（並べてよい）→ T045・T046 → T047 → T048 → T049 → T050 → T051。
- [書き出し] は `video_exporter.zig` 1 つなので、T001 → T006 → T009 → T010 → T013 → T014 → T018 → T022 → T026 → T028 → T030 → T052 → T053 → T054 の順（同じファイル）。

### 並べて進める例

- 最初の分かれ目（T001〜T004 の後）: [書き出し]（T006）、[APNG]（T007）、[SVG]（T008）、[小変更]（T005）を同時に進める。
- Phase 3〜4 の間: [書き出し] は T009 → T013 → T014 → T018 を直列に進め、[GUI接続]（T011）・[CLI・MCP]（T012・T015・T016・T019・T020）・[画面]（T017）は自分の試験と補助を進める。
- Phase 5〜6: [APNG] が T021 → T025、[SVG] が T027 → T029 を進める間に、[書き出し] は T022・T028 を書き、[CLI・MCP]・[GUI接続] は T023・T024 を書く。書き手が出てから、[書き出し] が T026・T030 をつなぐ。

## 進め方

- 先に終わらせる: T001〜T004 → Phase 2 → Phase 3（US3）→ Phase 4（US1）→ Phase 5・6（US2）。名前の関数と上限を外すことが先で、書き手の作り替えが後。
- 1 つのストーリーが終わるごとに、そのストーリーの試験が通ることと、T001〜T003 の定数と `sc009_13_*` が変わっていないことを見てから次へ進む。
- 担当ごとのファイルの割り振りと、つなぎ目の順番は、冒頭の「書き方」「受け渡しの約束」「順番と待ち合わせ」のとおり。同じファイルを 2 つの担当が直さない。担当を越える直しが要るときは、直さずに、その担当へ知らせる。
- tasks.md への書き込み: 実装の間は指揮者がまとめて行う。担当は結果を指揮者に報告し、行の末尾の記録（「→ 記録」）とチェック（`[x]`）は指揮者が書く。
- 落ちたとき（W2〜W6 のどれか、またはストーリーの区切りの確認で落ちたとき）: 原因の調べは Opus に任せる。直しはそのファイルの担当が行い、落ちた段からやり直す（例: W4 で落ちたら、直した後に W4 から流す）。

## 試験の対応表

### 成功の基準（SC）

| 基準 | 確かめる試験 |
|---|---|
| SC-010-1 | ・T014（`validateConfig`・`resolveFrameCount` の表）<br>・T015（CLI）<br>・T016（MCP の文・スキーマ・時系列で省く）<br>・T017（GUI の決定） |
| SC-010-2 | ・T019・T020（実装）<br>・T031・T043（`grep`） |
| SC-010-3 | ・T046（`tools/export/long_frames.sh memory`）<br>・T021・T027（書き手の段取りがフレーム数に比例しない） |
| SC-010-4 | ・T046（`tools/export/long_frames.sh long`）<br>・T047（GUI で 10,001 フレーム） |
| SC-010-5 | ・T001・T002・T003（変える前に固定）<br>・T021・T022・T027・T028（変えた後に同じ値）<br>・T031・T033・T042・T043 |
| SC-010-6 | ・T022・T028（`exportMedia`）<br>・T023（CLI・MCP）<br>・T024（GUI）<br>・権限・空きの実環境は未確認の欄（作れないとき） |
| SC-010-7 | ・T009（`sequenceFramePath` の表、`FrameSink`）<br>・T010・T011・T012（試験の補助 8 か所）<br>・T013・T031（`grep`） |
| SC-010-8 | ・T021（`checkFrameCount`・`sequenceNumbersFor`・途中の超過）<br>・T027（`keyframePositionDecimals`・隣り合う位置） |
| SC-010-9 | ・T031・T033・T042・T043・T054（`sc009_13_*` の 8 件（すべて）と、T001〜T003 の定数。ターンテーブルの 10,000 フレーム以下の画素は、利用者の決定で対象から外した。これとは別に `server.zig:5139-5146` は T016 が直す） |
| SC-010-10 | ・T052・T053（角度・位置が正しい値からずれず、戻らない） |
| SC-010-11 | ・T052・T054（断面スイープの値が今と同じ） |

### 機能要件（FR）

| 要件 | 確かめる試験 |
|---|---|
| FR-001 | ・T014・T015・T016・T017 |
| FR-002 | ・T014（`resolveFrameCount`）<br>・T015・T016（`--frames`・`frames` の指定、間引き） |
| FR-003 | ・T016（MCP の文・スキーマ・時系列で省く・`turntable` で省く） |
| FR-004 | ・T014・T015（CLI の時系列で省く、マルチレイヤー） |
| FR-005 | ・T017（`resolveGuiExport`・進み具合の文字列）<br>・T047（WSLg） |
| FR-006 | ・T021・T022（APNG の 1 枚ずつ、段取りが空）<br>・T046（最大メモリ） |
| FR-007 | ・T027（Animated SVG の 1 枚ずつ、`<style>` の流し、切り替えの位置）<br>・T028<br>・T046 |
| FR-008 | ・T001・T002・T003（変える前）→ T021・T022・T027・T028（変えた後） |
| FR-009 | ・T022・T028（`exportMedia`）<br>・T023（CLI・MCP）<br>・T024（GUI） |
| FR-010 | ・T009（名前の桁）<br>・T046（GIF・連番PNG の 20,000 フレーム）<br>・T031（GIF・動画の今の試験が通る） |
| FR-011 | ・T021（書き手の境目）<br>・T022・T023（`exportMedia` の前の検査） |
| FR-012 | ・T009・T010・T011・T012・T013 |
| FR-013 | ・T052・T053・T054 |

### 変わる・残す今の試験

- 直す: `video_exporter.zig:3091`（`frame_count = 10_001` が失敗。T014）、`server.zig:5139-5146`（MCP で `frames` を省くと 60。T016）、試験の補助 8 か所（T010〜T012。名前を作る所だけ）。
- 通るはずのものを流して確かめる: 008 の progress hook の 2 件（`video_exporter.zig:4694`・`4779`。T031）。
- 残す（変わらないことを確かめる）: 名前を直接書いた期待値 5 か所（`video_exporter.zig:4619`・`4629-4630`・`4804`・`6031`）と `vk_context.zig:8425`（`research.md` 7 節。9,999 枚以下の名前が今と同じことの固定）、`sc009_13_*` の 8 件、T001〜T003 の定数、今の `apng_writer.zig`・`svg_writer.zig` の試験（書き先なしの経路）。
