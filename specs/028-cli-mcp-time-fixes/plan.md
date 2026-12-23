# Implementation Plan: CLI と MCP の時刻の扱いの不具合をまとめて直す

**Branch**: `028-cli-mcp-time-fixes` | **Date**: 2026-12-23 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/028-cli-mcp-time-fixes/spec.md`

## Summary

- 時刻の軸（US1）: MCP のサーバーが、選んだ時刻の指定を覚えておき、足した・見せたレイヤーにも当てる。走査は、その時刻がまだ見つからないレイヤーだけにする（research.md R2）。
- 選んでいた時刻（US2）: ステップを最後に動かしたときの時刻を覚えておき、レイヤーが増減したら、いちばん近い時刻へ移る。GUI の 027 と同じ決め方（R3）。
- 番号とメッシュ（US2）: 切り替えも増減も、要るファイルを全部読めてから確定する。失敗したら何も変えず、レイヤーを名指したエラーを返す（R4）。
- 画像と応答の時刻（US4）: 開始前と、時刻の軸を持たないレイヤーの印を、レイヤーの順によらず 1 つの関数で付ける。SVG の文字は、`zvr_export_media` と同じ関数で作る（R5・R6）。
- 時刻の数（US5）: 4,096 件分の場所に並べるのをやめ、確保なしで数える。メモリが足りないときも、番号でそろえる動きには戻らない（R7）。
- `zvr view --headless`（US3）: `--layer` があるときは、`zvr export` と同じ決め方でステップを選ぶ（R8）。
- 自動の間隔・応答の時刻・エラー文（US6・US7）: 切り替えたあとの値を使う（R9）。
- GUI の「=値」（US7）: 全体の時刻を別の欄で渡し、再生の帯だけが読む（R10）。
- モデル: 018 の `time_sync.qnt` に、選んでいた時刻を足し、レイヤーを見せる・隠すときの決まりを FR-002 に合わせる（R11）。
- 設計は、書く前に写しで試作して確かめた。今ある 973 件の試験で落ちたのは、直した動きを確かめている 1 件だけ（R1・R12）。

## Technical Context

**Language/Version**: Zig 0.17.1、Quint 0.35.0、Bash、Markdown

**Primary Dependencies**: 今あるものだけ。新しい依存は足さない。

**Storage**: 変えない（MCP のサーバーのメモリに、時刻の指定と時刻を 1 つずつ持つ）

**Testing**: `zig build test`（llvmpipe）。MCP はツールの呼び出しから応答まで、CLI はコマンドの実行から終了コードと画像まで。`tools/quint-check.sh`。

**Target Platform**: Linux・Windows・macOS（憲章 VI）。試験は docker の `zvr-dev`（Linux）で流す。

**Project Type**: desktop-app ＋ CLI ＋ MCP（ZiVRA）

**Performance Goals**: 時刻が 4,096 件までのデータでは、応答も再生も遅くしない。それより多いデータの GUI の再生では、1 ステップごとに「一覧なしで選ぶ」時間（10 万件で 62ms）をかけない（R7）。

**Constraints**: GUI の動きは、「=値」と、時刻が 4,096 件を超えるときの 1 つ（R7）のほか変えない（FR-013）。ステップ番号でそろえるときに描くものと、`zvr export` の出力（`--auto-space-x` を除く）を変えない。今ある試験は、R12 の 1 件のほか書き換えない（SC-006）。

**Scale/Scope**:
- コード: `src/mcp/server.zig`（いちばん多い）、`src/cli/commands.zig`、`src/mesh/layer_manager.zig`、`src/ui/ui_state.zig`、`src/ui/studio_overlay.zig`、`src/studio/studio_host.zig`（「=値」を渡す 2 か所と、ワーカーの 2 行の順）
- 試験: 上のファイルに足す
- モデル: `specs/018-time-and-layers/time_sync.qnt`
- 文書: `specs/current/spec.md`

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- I（Zig ＋ Vulkan の単一言語）: Zig の中で直す。→ 満たす
- II（明示的なメモリ制御）: 新しい確保は、時刻の指定の文字列だけ。持ち主は MCP のサーバーで、`deinit` と `zvr_load_dataset` で放す。レイヤーを取り出して戻す道（`takeAt`・`putBack`）は、持ち主を 1 つに保つ。→ 満たす
- III（形式検証・ファジング・Vulkan の検証）: 018 のモデルを、直したあとの動きに合わせ、不変条件を足す。パーサは変えないので、ファジングの対象は変わらない。画像の試験は、validation layer を有効にした llvmpipe で流す。→ 満たす
- IV（0.2 秒起動・CLI）: 起動の道は変えない。CLI の `view --headless` は、`--layer` があるときだけ道が変わる。→ 満たす
- V（Spec Kit の自律実装ループ）: spec → モデル → 失敗する試験 → 実装 → 試験の順に進める。→ 満たす
- VI（3 OS）: OS に依存する処理は触らない。5 ターゲットのクロスビルドを流す。→ 満たす

違反は無い。Phase 1 のあとも同じ。

## plan で決めたこと

spec の Assumptions で plan に任せていたもの:

- `time_sync.qnt` は、018 のファイルを直接直す（R11）。
- 時刻の数の上限は、確保なしで数える共用の関数にしてなくす。メモリ不足の動きを別に決めなくてよくなる（R7）。
- 時刻を保つ仕事は MCP のサーバーに置く。共用の `LayerManager` の見せる・隠す・足す・消すの動きは変えない（R3）。

試作で分かり、spec を直したもの:

- `zvr view --headless` の断面の位置は、描かれる最初のレイヤーから決める（R8。spec の Edge Cases）。
- 時刻が 4,096 件を超えるデータでは、GUI で時刻の同期をやめたときの行き先も正しくなる（R7。spec の FR-013 の例外と、「調べたこと」の 6）。

利用者が決めたもの（2026-12-23）:

- 時刻の軸を選ばずに開いた PVD で、GUI の選んでいた時刻が保たれない件（027 の直し漏れ。R13）は、027 のブランチで直して 028 に取り込む。

## Project Structure

### Documentation (this feature)

```text
specs/028-cli-mcp-time-fixes/
├── spec.md
├── plan.md                    # この文書
├── research.md                # R1〜R13
├── data-model.md              # MCP の状態、操作ごとの動き、印、共用の関数、GUI、CLI、モデル
├── quickstart.md              # 確かめの手順
├── contracts/
│   └── cli-mcp.md             # 応答と CLI の、変わる所
├── checklists/
│   └── requirements.md
└── tasks.md                   # speckit-tasks で作る
```

### Source Code (repository root)

```text
src/mcp/server.zig                    # 時刻の軸、選んでいた時刻、番号とメッシュ、印、文字、応答、試験
src/cli/commands.zig                  # view --headless、export の自動の間隔、試験
src/mesh/layer_manager.zig            # 確保なしで数える、takeAt・putBack、試験
src/ui/ui_state.zig                   # 全体の時刻の欄、再生の帯の「=値」の文字
src/ui/studio_overlay.zig             # 再生の帯の「=値」、試験
src/studio/studio_host.zig            # 全体の時刻を渡す、ワーカーの 2 行の順、試験
specs/018-time-and-layers/time_sync.qnt
specs/current/spec.md
```

**Structure Decision**: 新しいファイルは作らない。MCP の時刻の仕事は `McpServer` の小さな関数に集め、時刻の軸・そろえ方・レイヤーの増減のツールの全部がそれを呼ぶ。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
