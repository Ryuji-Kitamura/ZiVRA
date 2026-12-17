# Implementation Plan: 書き出しのフレーム数の上限を無くす（`010-no-frame-limit`）

**Branch**: `010-no-frame-limit`（ブランチは作らず master で進める） | **Date**: 2026-12-14 | **Spec**: `specs/010-no-frame-limit/spec.md`

**Input**: `specs/010-no-frame-limit/spec.md`。調べたことと決めた理由は `research.md`、型は `data-model.md`、決まりは `contracts/`、確かめ方は `quickstart.md`。

**Baseline**: 2026-12-14 の作業ツリー（009 の実装が乗ったもの。HEAD の `2d45750` は 005 までで、006〜009 は commit されていない）。行番号はこの作業ツリーのもの。

## Summary

書き出しのフレーム数の上限（`1..10,000`）を、`validateConfig`・CLI・MCP から無くす。残る限りは内部の型（`u32`）と APNG の形式の決まり（通し番号 `2^31 - 1`）だけにする。

`--frames`（MCP は `frames`）を省いた時系列は、CLI・MCP とも全ステップを書く。省いたときのフレーム数は 1 つの純粋な関数で決め、CLI・MCP がそれを呼ぶ。GUI は今もステップ数そのままなので、`validateConfig` の上限を外せば通る。

APNG と Animated SVG は、全体をメモリに溜めてから書く今の作りをやめ、1 枚ずつファイルに書く。今の書き手のメモリ上の置き場を「1 フレーム分の段取り」に使い、書き先（`*std.Io.Writer`）があれば 1 フレームごとに流して空にする。チャンク・要素を作る関数と順は今のままなので、10,000 フレーム以下の中身は今と同じバイト列になる（FR-008）。どちらの形式も、後で書き戻す所は無い（`research.md` 2・3 節）。

連番PNG の名前は、全体のフレーム数の桁数（最小 4 桁）で 0 を埋める。名前を作る公開の関数を 1 つ置き、本番の 1 か所と試験の補助 8 か所がそれを呼ぶ。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig の標準ライブラリ。新しい外部の依存は足さない。ffmpeg は今までどおり別のプロセス。

**Storage**: N/A（書き出すファイルの形式は変えない。10,000 フレーム以下の APNG・Animated SVG の中身も変えない）

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、`quint`（今の 5 つのモデルを今のまま流す）、5 つのクロスビルド、`spirv-val`、`tools/ffmpeg/e2e.sh`。すべて Docker イメージ `p3-dev` の中で行う。長い一度きりの試験（SC-010-3・SC-010-4）は `tools/export/long_frames.sh` を手で流す（毎回の `zig build test` には入れない。`quickstart.md` 5 節）。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: 新しい速さの目標は無い（spec の Assumptions）。メモリは、APNG・Animated SVG の書き出しで、フレーム数に比例して増えない（SC-010-3・SC-010-4）。

**Constraints**:

- 10,000 フレーム以下の APNG・Animated SVG（ベクター・ハイブリッド）のバイト列は、今と同じ（FR-008・SC-010-5）。比べる元は、変更が 1 行も入っていない作業ツリーで採る（009 の T002 と同じ考え方）。
- 009 の `sc009_13_*` の 8 件の定数は変えない（SC-010-9）。
- shader（`shaders/*.vert`・`*.frag`）と SPIR-V は変えない。
- 書き出しの経路（008 の補助スレッド・長さ 1 の待ち行列・進み具合）は変えない。APNG は今と同じく `FrameSink` を通り、Animated SVG は今と同じく自分の関数で同期に書く。
- 書き込みの失敗は、GIF の今の扱い（`file.writer` の `WriteFailed` を、ファイルの本当のエラーに戻してから記録する）にそろえる（FR-009）。
- 書きかけのファイルは消さない（GIF と同じ。spec の Assumptions）。

**Scale/Scope**: 変えるファイルは 7 つ（下の Project Structure。FR-013 は `video_exporter.zig` の中だけ）。`src/` に新しいファイルは無い。`tools/export/long_frames.sh` を足す。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。すべて Zig で書く。`@cImport` は足さない。書き先は Zig の標準の `std.Io.File.Writer`（GIF の今の書き方と同じ）。
- II（明示的なメモリ制御）: 適合。この feature の目的そのもの。
  - APNG・Animated SVG の書き手が持つメモリを「1 フレーム分の段取り＋決まった大きさの書き込みの緩衝（16KB）」に抑える（`data-model.md` 2・3 節）。
  - Animated SVG の先頭の `<style>`（フレーム数に比例する大きさ）は、64KB ごとに流す。
  - 隠れた確保は足さない。連番PNG の名前は、呼び出し側が持つ置き場に書く（`data-model.md` 1.1）。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 新しいモデルは要らないと判断した（下の「Quint のモデルの要否」）。今の 5 つのモデルを今のまま流す。上限の値（`10,000`）を持つモデルは無い（`research.md` 9 節）。
  - ファジング: 010 は、壊れた入力を読むパーサ・解凍器を足さない・変えない。APNG の通し番号と SVG の切り替えの位置は、境目の値を表にした試験で確かめる（`research.md` 4・5 節）。
  - Vulkan: shader は変えない。上限を超えるフレーム数の受け付けは、描画をしない試験で確かめる。描く試験（APNG・Animated SVG のバイト列、失敗の文）は今と同じく `validation_errors: 0` を見る。
- IV（0.2 秒の起動・CLI ファースト）: 適合。起動の処理は変えない。CLI・MCP のフレーム数の決め方は、Vulkan を起こす前に済ませる（今と同じ）。
- V（Spec Kit のループ）: 適合。spec → clarify → plan（この文書）→ tasks → 実装の順で進める。
- VI（3 OS・OS 依存は薄い層に）: 適合。OS 依存の処理は足さない。連番PNG の名前の区切りは今と同じ `/`（今の本番の行と同じ）。5 つのクロスビルドを完了のゲートにする。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-14）**: `data-model.md`・`contracts/` を書いた後も、上の 6 つの判定は変わらない。

### Quint のモデルの要否

新しいモデルは要らない。今のモデルも直さない。理由は次のとおり。

- 上限の値を持つモデルは無い。5 つのモデル（`001-mvp/streaming.qnt`・`002-viewer-studio/playback.qnt`・`003-cross-platform/ui_viewport.qnt`・`005-simulation-comparison/layer_sync.qnt`・`008-export-progress-ui-scale/export_progress.qnt`）を `10000`・`10_000`・`frame_count`・`max_frames` で探し、0 件だった。
  - フレーム数に当たるのは、008 の `export_progress.qnt:52` の `pure val TOTAL: int = 2` だけ。これは、状態の数を小さく保つための抽象の値で、上限ではない。010 で上限を無くしても、モデルの前提（フレームを渡す・書く・仕上げる・失敗とやり直し）は変わらない。
- 並行の制御は変わらない。
  - APNG は今と同じく `FrameSink` を通る。変わるのは `FrameSink` の中の「開く・1 枚書く・仕上げる」の中身だけで、補助スレッド・長さ 1 の待ち行列・`stop`・`no_more`・`exited` の扱いは変えない。
  - Animated SVG は今と同じく補助スレッドを使わず、主スレッドで同期に書く。
- APNG のフレーム数の検査（FR-011）は、補助スレッドを起こす前に、呼び出し側のスレッドで行う（`research.md` 4 節）。補助スレッドの `open` の失敗の扱い（008 のモデルの `helperFail` に当たる）は今のまま。
- 連番PNG の名前・CLI・MCP のフレーム数は、並行しない純粋な関数で、境目の値を表にした試験で確かめる方が確実。

## Project Structure

### Documentation (this feature)

```text
specs/010-no-frame-limit/
├── spec.md
├── plan.md                  # この文書
├── research.md              # Phase 0: 調べたこと、決めた理由
├── data-model.md            # Phase 1: 型と関数
├── quickstart.md            # Phase 1: 確かめ方
├── contracts/
│   ├── cli-and-mcp.md       # フレーム数の受け付け、省いたときの数、MCP の文とスキーマ
│   └── output-files.md      # 連番PNG の名前、1 枚ずつ書く APNG・Animated SVG の中身と失敗
├── checklists/
│   └── requirements.md
└── tasks.md                 # speckit-tasks が作る（この plan では作らない）
```

### Source Code (repository root)

```text
src/
├── export/
│   ├── apng_writer.zig      # 書き先への流し、通し番号の検査（FR-006・FR-011）
│   ├── svg_writer.zig       # 書き先への流し、切り替えの位置の桁（FR-007）
│   └── video_exporter.zig   # 上限を外す、フレーム数の決め方、連番の名前の関数、APNG・Animated SVG のファイルの開き方と失敗の記録
├── render/
│   └── vk_context.zig       # 試験の補助 2 か所だけ（本番のコードは変えない）
├── ui/
│   └── studio_overlay.zig   # 試験だけ（ステップ 20,000 の resolveGuiExport）
├── cli/
│   └── commands.zig         # 10,000 への丸めをやめる、試験の補助
└── mcp/
    └── server.zig           # 上限・文・スキーマ、frames を省いた時系列、試験の補助

tools/
└── export/
    └── long_frames.sh       # 新規。SC-010-3・SC-010-4 の手で流す試験

specs/
└── current/spec.md          # 010 の差分の反映（実装の後）
```

**Structure Decision**: 今の 1 つのプロジェクトの構成のまま進める。試験は、今と同じく各ファイルの中の `test` に書く。長い試験だけは `tools/` の下のシェルにする（`tools/ffmpeg/e2e.sh` と同じ扱い）。

## Design

### 1. 上限を外す（US1、FR-001・FR-002）

- `validateConfig`（`video_exporter.zig:881`）: `cfg.frame_count > 10_000` の条件を消し、`cfg.frame_count < 1` だけを残す。
- MCP（`server.zig`）: `max_frames`（`:44`）を消す。範囲の検査（`:1166-1167`）は `0` だけを `Export frames 0 out of range (must be >= 1)` で断る。`tools/list` のスキーマ（`:2278`）の `"maximum":10000` を消す。
- CLI（`commands.zig:2590-2592`）: `@min(total_steps, 10_000)` の丸めをやめる。
- GUI: 本番のコードは変えない。時系列のフレーム数は今もステップ数そのまま（`studio_overlay.zig:506-510`）で、`validateConfig` の上限を外せば通る。
- 文面と決まりは `contracts/cli-and-mcp.md`。

### 2. 省いたときのフレーム数（US1、FR-003・FR-004）

- `video_exporter` に純粋な関数 `resolveFrameCount(explicit, mode, total_steps)` を置く（`data-model.md` 1.2）。指定があればその値、無ければ `timeseries` はステップ数（最小 1）、ほかは `60`。
- CLI: `--frames` を省いたかを今の `frames_explicit` で持ち、`plan.applyTo` の後に `resolveFrameCount` を呼ぶ。
- MCP: `frames` を `?u32` のまま持ち、`plan.applyTo` の後に `resolveFrameCount(frames, cfg.mode, timelineTotal())` を呼ぶ。`0` の検査は今と同じ位置（Vulkan の前）。
- GUI は `resolveGuiExport` のまま（CLI・MCP と同じ規則を、すでに満たしている）。

### 3. APNG を 1 枚ずつ書く（US2、FR-006・FR-008・FR-009・FR-011）

- `ApngEncoder` に書き先 `sink: ?*std.Io.Writer` を足す。今の `out`（`apng_writer.zig:85`）は、書き先があるときは「1 フレーム分の段取り」として使い、`init` の後と `addFrame` の後と `finish` の後に、書き先へ流して空にする（`data-model.md` 2 節）。
- チャンクを作る関数（`appendChunk`）・順・通し番号・`max_chunk_payload` は変えない。`acTL` のフレーム数は `init` の時点で決まっているので、書き戻す所は無い（`research.md` 2 節）。
- `FrameSink` の `apng`（`video_exporter.zig:2022-2030`・`2118`・`2145-2148`・`2200`）を、GIF と同じ形にする: `open` でファイルを開き（16KB の緩衝）、`writeFrame` で 1 枚書き、`finish` で `IEND` と緩衝を流して閉じる。`WriteFailed` はファイルの本当のエラーに戻して `recordedWriteError` で記録する。
- FR-011: フレーム数だけで決まる検査（`apng_writer.checkFrameCount`）は、`exportMedia` の `.apng` の分かれ目で、`writeFrames` を呼ぶ前（補助スレッドを起こす前、ファイルを開く前）に行う。途中で超えるときは `addFrame` が、何も書く前に `error.SequenceNumberOverflow` を返す（`data-model.md` 2.3）。どちらも記録しない（EXP-020 の対象外）。

### 4. Animated SVG を 1 枚ずつ書く（US2、FR-007・FR-008・FR-009）

- `svg_writer` の `Out` に書き先 `sink: ?*std.Io.Writer` を足す。`AnimatedSvgWriter` は、書き先があるとき、`init` の後・`addFrame` の後・`finish` の後に `Out` を流して空にする。`writeAnimationStyle` は、溜まった分が 64KB を超えるたびに流す（`data-model.md` 3 節）。
- 文書の先頭（ヘッダ・`<style>`・カラーバーの `<defs>`・背景）は、フレーム数・fps・ループ回数・0 枚目の値の範囲だけで決まる。どれも `init` の時点で分かっているので、書き戻す所は無い（`research.md` 3 節）。
- 切り替えの位置の小数の桁は、フレーム数の桁数から決める: `max(5, フレーム数の桁数 - 2)`。10,000,000 フレーム未満は今と同じ 5 桁（FR-008）、`u32` の最大値で 8 桁（FR-007）。位置は `u128` の整数だけで計算して四捨五入する（2026-12-14、T029 で `f64` の誤差による重なりが分かり、利用者と決めた）。決め方と確かめた結果は `research.md` 5 節。
- `writeAnimatedSvg`（`video_exporter.zig:2635-2685`）: 0 枚目の準備（`prepareSvgFrame`）の前にファイルを開き、`AnimatedSvgWriter` に書き先として渡す。終わりに緩衝を流して閉じ、大きさはファイルから読む（GIF と同じ）。`WriteFailed` の扱いは 3 節と同じ。
- 補助スレッド（`FrameSink`）には載せない（今と同じ）。

### 5. 連番PNG の名前（US3、FR-010・FR-012）

- `video_exporter` に公開の関数 `sequenceFramePath(buf, dir, total_frames, frame_idx)` を置く（`data-model.md` 1.1）。桁の規則はこの関数の中だけに置く。
- 本番の `FrameSink.writeFrame` の `png_sequence`（`video_exporter.zig:2121`）は、この関数で名前を作る。動画から連番PNG に切り替えたとき（`writeSequenceInto`）も同じ `FrameSink` を通る。
- 試験の補助 8 か所は、すべてこの関数を呼ぶ形に直す。全体のフレーム数を知らない 4 つの補助は、引数に全体のフレーム数を足す。名前を直接書いた試験の期待値（5 か所）は直さない。線引きと理由は `research.md` 7 節。

### 6. 変わる試験と、足す試験（tasks への申し送り）

- 先に、変える前の値を採る（009 の T002 と同じ考え方）: APNG のバイト列（Wyhash）と、Animated SVG のハイブリッド・auto の途中切り替え・ループ回数ありのバイト列を、変更が 1 行も入っていない作業ツリーで試験の定数に固定する（`research.md` 6 節）。
- 振る舞いが変わるので直す試験（`research.md` 8 節）:
  - `video_exporter.zig:3091`（`frame_count = 10_001` が失敗）。
  - `server.zig:5139-5146`（MCP の時系列で `frames` を省くと 60 フレーム。009 の T042・T045）。
- 書き方が変わっても通るはずの試験（008 の `progress hook` の 2 件、`video_exporter.zig:4694`・`4779` の試験）: フックの有無で同じエラー・同じ残りのファイルになることを比べている。APNG の失敗の時点と残るファイルは変わるが、フックの有無の両方で同じに変わる。流して確かめる。
- 足す試験は `quickstart.md` 2 節（SC-010-1〜SC-010-9 との対応）。

### 7. 作業の順序（tasks への申し送り）

- 変える前の値の採取（6 節）→ 名前の関数と補助（5 節）→ 上限とフレーム数（1・2 節）→ APNG（3 節）→ Animated SVG（4 節）。3 節と 4 節は別のファイル（`apng_writer.zig`・`svg_writer.zig`）が主なので、`video_exporter.zig` を触る担当を 1 つにすれば並べて進められる。
- 試験と検証の段（W2〜W6）は、009 の tasks.md と同じ流れにする: W2（実装の直後の全体の試験）→ simplify → W3 → improve-code（Opus の案出し、Fable の査読）→ W4 → W5（全体の試験・`spirv-val`・5 つのクロスビルド・`tools/ffmpeg/e2e.sh`・Quint の 5 つのモデル・`quickstart.md` の CLI と MCP）→ W6（WSLg の窓）。
- 長い一度きりの試験（`tools/export/long_frames.sh`、SC-010-3・SC-010-4）は W5 の中で 1 回流し、結果を tasks.md に記録する。
- `specs/current/spec.md` への反映は、実装の後に行う（spec の「現行仕様との差分」）。

### 8. ターンテーブルの角度と断面スイープの位置（FR-013、2026-12-14 の利用者の決定）

- `video_exporter` に純粋な関数 `turntableYawOffset(i, N) f64` と `sweepPosition(i, N) f64` を置き、`frameState`（`video_exporter.zig:2727-2742`）がこれを呼ぶ（`data-model.md` 1.5）。
- `f32` に直すのは、カメラの角度（`cam.yaw_rad`）と断面の位置（`slice_pos`）に入れる 2 か所だけ。`camera.zig`・`plane_slice`・GPU の行列は変えない。
- 断面スイープは、10,000 フレーム以下で main と同じ値になる（全数で確かめた）。
- ターンテーブルは、10,000 フレーム以下でも一部のフレームの角度が最大約 `9.5 × 10^-7` ラジアン変わり、60 フレームの書き出しで一部のフレームの画素が変わる。3 フレームの書き出し（`sc009_13_*` と T001 の形）は変わらない。全体の試験は、作業ツリーの写しで 426/426 通った（`research.md` 12 節）。利用者は、変わることを受け入れた（案 1。式は 1 つ）。SC-010-9 からターンテーブルを外した。
- `f32` の型との境目は、案 X に要件の言い直しを加える形に決まった（利用者の答え、2026-12-14）。`camera.zig`・断面の型は変えない。各フレームの値は、フレーム番号から計算し直し（前のフレームに足さない）、正しい値から丸めの分しかずれず（ターンテーブルはカメラの `f32` の折り返しを含めて `1 × 10^-6` ラジアン未満）、フレームの順に戻らない。隣り合う値・絵が同じになることは許す（ターンテーブル約 659 万・断面スイープ約 1,678 万フレームから値が同じになり得る）。確かめた結果は `research.md` 13 節。
- 試験は SC-010-10（`frameState` を描かずに呼び、正しい値との差と単調さを見る）・SC-010-11（断面スイープの値が main と同じ）。どちらも描かない（`quickstart.md` 2 節）。

## Risks

- CLI・MCP で、APNG・Animated SVG が書き込み以外の理由で途中で失敗すると、同じ名前の既存のファイルが失われる（spec の Edge Cases と差分の節。GIF の今の扱いと同じ）。APNG のフレーム数の検査（FR-011）は、ファイルを開く前に行うので、この検査で断るときは既存のファイルは残る。
- 1 枚ずつ書く形では、APNG の 008 の試験（`progress hook` の 2 件）が比べる「残ったファイル」の中身が変わる（main は作らない、010 は書きかけを残す）。フックの有無の比較なので通る見込みだが、緩衝の流し方で書きかけのバイト数が変わり得る。GIF と同じく、失敗のときは緩衝を流さずに閉じる形にそろえる（`data-model.md` 2.2）。
- Animated SVG の切り替えの位置の桁を 10,000,000 フレーム以上で 6〜8 桁に増やす。ブラウザが 8 桁の百分率を区別して表示するかは、未確認（手元で 10,000,000 フレームを書き出すと約 5 日かかり、実物で確かめられない）。文字列として隣り合う位置が重ならないことは、`u32` の最大値まで確かめた（`research.md` 5 節）。
- 長い試験（SC-010-4）は、1 形式あたり約 14 分、4 形式で約 1 時間かかる（spec の Edge Cases の実測からの見積もり）。メモリの測り方（`/usr/bin/time` の最大メモリ）は、`p3-dev` に `time` が無いので、2026-12-13 の測り方と同じくホストで流す（`quickstart.md` 5 節）。
- 本物の ffmpeg が長い動画で使うメモリは、この feature では測らない（spec の Assumptions）。
- FR-013（角度と位置の `f64`）で、ターンテーブルの 10,000 フレーム以下の出力の一部の画素がわずかに変わる（最大約 `5.5 × 10^-5` 度）。利用者が受け入れ、SC-010-9 から外した（Design 8）。
- カメラ・断面・GPU の行列が `f32` なので、フレーム数が大きいと、隣り合うフレームが同じ値・同じ絵になり得る（ターンテーブル約 659 万・断面スイープ約 1,678 万フレームから値が同じになり得る。絵はもっと少なくても同じになり得る）。要件（FR-013）はこれを許す形に言い直した（Design 8）。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
