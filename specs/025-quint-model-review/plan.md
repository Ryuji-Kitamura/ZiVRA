# Implementation Plan: Quint のモデルを今の動きに合わせて見直す

**Branch**: `025-quint-model-review` | **Date**: 2026-12-21 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/025-quint-model-review/spec.md`

## Summary

機能をまたぐ 2 つの組み合わせを確かめる Quint のモデルを、`specs/025-quint-model-review/` に作る。
- `playback_reload.qnt`: 015 のモデルを写して広げる。複数のレイヤー、時刻の値でそろえる再生、ロックの外の解析、再読み込み、削除、先読み、バイト数の上限の LRU を表す（research.md R1〜R4）。
- `export_fallback.qnt`: 008 のモデルを写して、自動の切り替えを、描く前の確かめと確かめの画面に置き換える。書き出し中の F5 も足す（R5）。

既存の 10 個のモデルは中身を変えず、冒頭に、今の基準か、後継のモデルと違う点を書く（R6、data-model.md 3 節）。`tools/quint-check.sh` に新しいモデルの確かめの数を足し、現行仕様の QA-002 の一覧を直す。アプリのコードは変えず、モデルで見つかったコードとの違いは記録して issue の候補にする。

## Technical Context

**Language/Version**: Quint（docker の `zvr-dev` の箱にある版）、Markdown、Bash（`tools/quint-check.sh` の 1 行）。アプリの Zig のコードは変えない。

**Primary Dependencies**: `quint`（typecheck・run・verify）。verify は Apalache と Java を使う（箱にある）。

**Storage**: N/A

**Testing**: quickstart.md のとおり。`tools/quint-check.sh` で新しいモデルと全部のモデルを流す。不変条件は 1 つずつ壊して違反が見つかることを確かめる（R7）。

**Target Platform**: 開発の環境（Linux、docker の `zvr-dev`）

**Project Type**: desktop-app ＋ CLI（ZiVRA）の、設計の確かめ（形式検証）

**Performance Goals**: `tools/quint-check.sh` を全部のモデルで流す時間が、024 の記録の 2 分 18 秒から大きく延びないこと（目安として 2 倍の 5 分以内）。超えるときは、数を記録して相談する。

**Constraints**: アプリのコード（`src/`）と試験を変えない（FR-009）。既存のモデルは冒頭のコメントのほかは変えない（FR-005・FR-006）。Quint は CI に入れない。

**Scale/Scope**: 新しいモデル 2 つ（それぞれ 400〜800 行ほど。015 は 393 行、008 は 592 行）、既存のモデルの冒頭 8 つ（001・002・003・005・008・011・012・015）、台本 1 行、現行仕様 1 か所。

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- I（Zig ＋ Vulkan の単一言語）: アプリのコードを変えないので当たらない。→ 満たす
- II（メモリと SoA）: 当たらない。
- III（形式検証・ファジング・Vulkan の検証）: Quint のモデルを今のコードに合わせ、機能をまたぐ組み合わせを確かめる。III の「キャンセル・最新化同期制御をモデル検査する」を、今の読み込みの流れで満たし直すもの。→ 満たす
- IV（0.2 秒起動・CLI）: 当たらない。
- V（Spec Kit の自律実装ループ）: spec → plan → tasks → implement の順で進める。→ 満たす
- VI（3 OS）: アプリのコードを変えないので、クロスビルドの結果は変わらない。→ 満たす

違反は無い。Phase 1 のあとも同じ。

## Project Structure

### Documentation (this feature)

```text
specs/025-quint-model-review/
├── spec.md
├── plan.md                  # この文書
├── research.md              # R1〜R9
├── data-model.md            # 2 つのモデルの状態・動作・不変条件・witness、既存のモデルの案内の表
├── quickstart.md            # 確かめの手順
├── contracts/
│   └── models.md            # モデルの名前の形と、台本の確かめの数
├── playback_reload.qnt      # 新しいモデル（US1）
├── export_fallback.qnt      # 新しいモデル（US2）
├── checklists/
│   └── requirements.md
└── tasks.md                 # /speckit-tasks で作る
```

### Source Code (repository root)

```text
specs/001-mvp/streaming.qnt                       # 冒頭のコメントだけ
specs/002-viewer-studio/playback.qnt              # 同上
specs/003-cross-platform/ui_viewport.qnt          # 同上
specs/005-simulation-comparison/layer_sync.qnt    # 冒頭のコメントだけ（利用者の決定。research.md の最後）
specs/008-export-progress-ui-scale/export_progress.qnt
specs/011-ui-redesign/ui_shell.qnt
specs/012-bugfix-and-reload/reload.qnt
specs/015-fast-playback/fast_playback.qnt
specs/current/spec.md                             # QA-002 の一覧
tools/quint-check.sh                              # args_for に 025 の行
```

**Structure Decision**: 新しいモデルは feature のフォルダに置く（今までのモデルと同じ）。013 の `ui_shell.qnt` は今の基準なので触らない。

## Complexity Tracking

違反が無いので書かない。
