# Implementation Plan: 現行仕様の食い違いと quint-check の空振りを直す

**Branch**: `024-spec-fixes-quint-check` | **Date**: 2026-12-21 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/024-spec-fixes-quint-check/spec.md`

## Summary

現行仕様（`specs/current/spec.md`）の #19 の項目を直し（`zvr info` の書き違い、DATA-004 の読み分け、対象の一覧と更新日、015・016・018 の節、QA-002 のモデルの一覧、018 の GUI の部品。実装の途中で、DATA-005 の再読み込みのトーストの書式も足した。FR-010）、`tools/quint-check.sh` が確かめるモデルの無いまま「all passed」で終わる件（#29）を直す。要件の本文と冒頭はその場で直し、末尾の「main からの変化」の節は `zvr info` の 1 か所のほかは書き換えず、015・016・018 の節を末尾に足す（research.md R2）。台本は、一覧を作れないときとモデルが 0 個のときに、理由を出して終了コード 2 で終える（R4）。

## Technical Context

**Language/Version**: Markdown（現行仕様）、Bash（`tools/quint-check.sh`）。アプリの Zig のコードは変えない。

**Primary Dependencies**: 台本が呼ぶ `quint` と `git`（docker の `zvr-dev` の箱にある。shellcheck は無い）

**Storage**: N/A

**Testing**: quickstart.md のとおり。台本は直す前と後の出力を比べ、失敗の 2 つの場合を scratchpad の写しで流す。現行仕様は `grep` で数える。アプリの試験は CI に任せる（R5）。

**Target Platform**: 開発の環境（Linux、docker の `zvr-dev`）

**Project Type**: desktop-app ＋ CLI（ZiVRA）の、開発用の文書と台本

**Performance Goals**: N/A

**Constraints**: アプリのコード（`src/`）と試験を変えない（SC-007）。モデルを渡したときと、メインのリポジトリでの台本の動きを変えない（FR-009）。過去の節は `zvr info` の 1 か所のほかは書き換えない。

**Scale/Scope**: 文書 1 つ（約 1,600 行のうち、直す所は 8 か所ほどと、新しい節 3 つ）、台本 1 つ（約 10 行の変更）

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- I（Zig ＋ Vulkan の単一言語）: アプリのコードを変えないので当たらない。台本は開発用で、既存の Bash の台本を直すだけ。→ 満たす
- II（メモリと SoA）: 当たらない。
- III（形式検証・ファジング・Vulkan の検証）: Quint のモデルは変えない。台本の直しは、Quint の確かめが空振りしないようにするもので、III を強める。10 個のモデルが今と同じく通ることを確かめる（quickstart 1）。→ 満たす
- IV（0.2 秒起動・CLI）: 当たらない。
- V（Spec Kit の自律実装ループ）: spec → plan → tasks → implement の順で進める。→ 満たす
- VI（3 OS）: アプリのコードを変えないので、クロスビルドの結果は変わらない。CI のクロスビルドで確かめる。→ 満たす

違反は無い。Phase 1 のあとも同じ（設計で足したものは、台本の終了コード 2 の 2 つの場合だけ）。

## Project Structure

### Documentation (this feature)

```text
specs/024-spec-fixes-quint-check/
├── spec.md
├── plan.md              # この文書
├── research.md          # R1〜R5
├── data-model.md        # 直す所の形と、台本の状態の移り
├── quickstart.md        # 確かめの手順
├── contracts/
│   └── quint-check.md   # 台本の出力と終了コード
├── checklists/
│   └── requirements.md
└── tasks.md             # /speckit-tasks で作る
```

### Source Code (repository root)

```text
specs/current/spec.md    # 現行仕様（冒頭・DATA-004・UI-024・UI-027・QA-002・1525 行目・末尾に 3 節）
tools/quint-check.sh     # モデルの一覧を作る所（37〜39 行目）
```

**Structure Decision**: アプリのソース（`src/`）には触れない。直すのは上の 2 つのファイルと、この feature の文書だけ。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
