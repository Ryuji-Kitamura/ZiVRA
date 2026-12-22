# Implementation Plan: 書き出しが途中で失敗したときに書きかけを残さない

**Branch**: `026-export-failure-fixes` | **Date**: 2026-12-22 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/026-export-failure-fixes/spec.md`

## Summary

- #34: 書き出しは、出力先と同じフォルダに仮の名前（`.<名前>.zvr-tmp`）で書き、成功したら出力先の名前に置き換える。失敗したら仮のものを消す。出力先と前からあったものには、失敗のときに触らない（research.md R1〜R3、data-model.md）。形式を問わず、GUI・CLI・MCP の `exportMedia` と、`exportMedia` を通らない 2 つの書き込み（MCP の `zvr_render_snapshot` の `save_path`、CLI の `zvr view --headless --out`）で同じにする（R9）。普通のファイルでない出力先（`/dev/null`・`/dev/full` など）は、今のとおり直接書く（R5）。012 の ffmpeg の失敗のときの削除は、仮のファイルを消す形になる（R7）。強制終了の残りは、書き出しの控え（ZiVRA の設定のフォルダの `pending_exports/`）をもとに、次の起動のときに片付ける（R12）。
- #35: コードは変えない。確かめの画面や書き出し中に本体の × を押すとアプリを終える今の動きを、現行仕様に書き、012 の FR-003 に注を足す（R11、contracts/export-failure.md 2 節）。
- モデル: 025 の `export_fallback.qnt` で、どの中断でも書きかけを消す形にし、`knownViolationNoPartialVideo` を消して `noPartialVideoInv` をもとの形に戻す。`noPartialOutputInv` を足す（R10、data-model.md 6 節）。
- 設計は、別のモデルの査読（2026-12-22）を受けて、最初の案（書き換え始めた出力先を失敗のときに消す）から改めた。査読の指摘のうち今の方式でも当てはまるもの（普通のファイルでない出力先、記録の持ち主とパスの寿命、直す試験、モデルの式、現行仕様の置き場所、連番の桁数）は、research.md に入れた。

## Technical Context

**Language/Version**: Zig 0.17.1、Quint 0.35.0、Markdown

**Primary Dependencies**: 今あるものだけ（ffmpeg は外部のプログラムとして今と同じく使う）。新しい依存は足さない。置き換えは Zig の標準ライブラリの `std.Io.Dir.rename`（行き先があれば置き換える）。

**Storage**: 書き出しの出力先のファイルとフォルダ、その隣の仮のもの、ZiVRA の設定のフォルダの書き出しの控え（`pending_exports/`）

**Testing**: `zig build test`（llvmpipe の書き出しの試験に足す・直す。途中のステップのファイルを壊して描画を失敗させる。R8）。`tools/quint-check.sh`。CLI での手の確かめ（quickstart.md 2）。

**Target Platform**: Linux・Windows・macOS（憲章 VI）。試験は docker の `zvr-dev`（Linux）で流す。

**Project Type**: desktop-app ＋ CLI ＋ MCP（ZiVRA）

**Performance Goals**: 成功した書き出しは、置き換え（名前の付け替え 1 回。連番PNG を既存のフォルダへ書くときは枚数ぶん）のぶんだけ増える。中身のコピーはしない。

**Constraints**: 失敗の文・終了コード・MCP のエラーの形を変えない（FR-004。パスは利用者が指定した出力先）。成功した出力を変えない（FR-003）。記録の節（現行仕様の 010・012 の節、025 の文書、012 の本文）は書き換えない。

**Scale/Scope**:
- コード: `src/media/video_exporter.zig`（置き換えと片付け、パスの書き換え、012 の削除）、`src/media/frame_sink.zig`・`src/media/svg_frames.zig`（仮のパスを受け取る所。今も出力のパスを受け取っているので、大きくは変わらない見込み）、`src/mcp/server.zig`（`writeSnapshotFile`）、`src/cli/commands.zig`（`zvr view --headless --out`）。起動の入口（GUI・CLI・MCP）に、控えの片付けを足す。仮の名前・置き換え・控えの関数は `src/media/staged_output.zig` に置いた（実装のときに決めた）。
- 試験: `src/media/video_exporter.zig` に足し、書きかけが残ることを確かめていた 3 か所を直す（R8）。`server.zig`・`commands.zig` に足す。
- モデル: `specs/025-quint-model-review/export_fallback.qnt`。
- 文書: `specs/current/spec.md`（EXP-009、EXP-002 の GUI の項目、末尾の節）、`specs/012-bugfix-and-reload/spec.md`（注 2 か所）。

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- I（Zig ＋ Vulkan の単一言語）: Zig の中で直す。→ 満たす
- II（明示的なメモリ制御）: 仮のパスは書き出しの `gpa` で確保し、`exportMedia` の中で解放する（連番PNG のパスの寿命は research.md R3 のとおり扱う）。→ 満たす
- III（形式検証・ファジング・Vulkan の検証）: 025 のモデルで、描画の失敗のあとも書きかけが残らないことを `allInvariants` で確かめ直す。パーサは変えないので、ファジングの対象は変わらない。書き出しの試験は llvmpipe で、validation layer を有効にして流す（今の試験と同じ）。→ 満たす
- IV（0.2 秒起動・CLI）: 起動のときに、控えのフォルダの一覧を 1 回読む処理が増える。控えが無いとき・10 件あるときの起動の時間を測り、目に見えて延びないことを確かめる（SC-006）。延びるなら、片付けを起動のあとに回すことを相談する。CLI の書き出しの失敗の扱いが GUI と同じになる。→ 満たす（実装のあとに測って確かめる）
- V（Spec Kit の自律実装ループ）: spec → モデル → 実装 → 試験の順に進める。→ 満たす
- VI（3 OS）: 置き換えは標準ライブラリの `rename`（Windows も、行き先があれば置き換える）。ファイルを閉じてから置き換え・削除する（R3）。Windows の予約された名前（`NUL` など）は直接書く（R5）。5 ターゲットのクロスビルドを流し、Windows の実機の確かめは #27 にまとめる。→ 満たす

違反は無い。Phase 1 のあとも同じ（data-model.md・contracts を書き直したあとに見直した）。

## Project Structure

### Documentation (this feature)

```text
specs/026-export-failure-fixes/
├── spec.md
├── plan.md                    # この文書
├── research.md                # R1〜R12
├── data-model.md              # 出力の置き場、片付け、置き換え、渡すパス、起動のときの片付け、モデルの変更
├── quickstart.md              # 確かめの手順
├── contracts/
│   └── export-failure.md      # 出力先の決まり、確かめの画面と本体の ×
├── checklists/
│   └── requirements.md
└── tasks.md                   # T001〜T032
```

### Source Code (repository root)

```text
src/media/staged_output.zig           # 新しく作る: 仮の名前・置き換え・片付け・書き出しの控え
src/main.zig                          # 起動のときの控えの片付け（GUI・CLI・MCP のどれもここを通る）
src/media/video_exporter.zig          # 仮の名前で書かせ、成功で置き換え、失敗で片付ける。012 の削除を仮のファイルに。試験
src/media/frame_sink.zig              # 仮のパスを受け取る（連番PNG の writeSequenceInto は消し、video_exporter.zig の writeSequenceStaged に移した）
src/media/svg_frames.zig              # Animated SVG・SVG の 1 枚
src/mcp/server.zig                    # writeSnapshotFile。試験
src/cli/commands.zig                  # zvr view --headless --out。試験
specs/025-quint-model-review/export_fallback.qnt
specs/current/spec.md
specs/012-bugfix-and-reload/spec.md
```

**Structure Decision**: 書き出しの処理（`src/media/`）で直し、`exportMedia` を通らない 2 つの入口（`src/mcp/`・`src/cli/`）は同じ関数を呼ぶ。GUI（`src/studio/`）は `exportMedia` の結果をそのまま使うので変えない見込み。変える必要が出たら、tasks の記録に書く。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
