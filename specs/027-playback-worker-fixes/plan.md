# Implementation Plan: 再生と読み込みのワーカーの不具合をまとめて直す

**Branch**: `027-playback-worker-fixes` | **Date**: 2026-12-22 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/027-playback-worker-fixes/spec.md`

## Summary

- #33・#32: ワーカーの結果に「この結果が描くはずのもの」の印を持たせ、画面の側が受け取るときに、今の GPU の印と比べる。同じなら今と同じに記録し、違えば記録せずに要求を 1 回だけ出し直す。印を null のまま開く所は無くなる（research.md R2、data-model.md 1・2 節）。
- #16 の 2 つ目: 2 回目のロックで、書き換える前に捨てるかを決める。捨てる結果では、統計・範囲・開始前で隠す印を書かない。キャッシュの扱いは今と同じ（R3）。「時刻の同期」と時刻の軸の切り替え・レイヤーの追加は、要求の番号を進めるまでをロックの中で行う（R4）。
- #16 の 3 つ目: 時刻の値でそろえているとき、レイヤーの並びや見え方が変わった所で、ワーカーと同じ順で時刻の軸を当ててから数え直して渡す。全体の走査が終わるまで時刻が分からない再読み込みでは、前の数を保ち、走査の結果を受け取ったときに合わせる（R5）。一覧を消すだけでは足りないことを、写しで確かめた（R1）。
- 統計と範囲: ステップを動かしてすぐ戻したときに、別のステップの値が残らないよう、「GPU に載っている」として読み込みを省く条件に、統計が同じステップのものであることを足す（R11）。
- 選んでいる時刻: 時刻の値でそろえているとき、レイヤーの並びや見え方が変わっても、選んでいた時刻にいちばん近いステップを選ぶ（R12）。
- データが無い間: レイヤーが無い要求を「済んだ」として終え、次の要求まで待つ（R13）。
- #36: 4 か所のコメントを、025 の `playback_reload.qnt` に向ける（R9）。
- モデル: `convergenceInv` などを `allInvariants` に入れ、`knownViolation` を無くす。#32・#33 の流れを決め打ちで流す `quint test` を足し、`tools/quint-check.sh` から流す（R8）。
- 設計は、書く前に写しで試作して確かめた。直す前の不具合が全部再現し、直した形では出ない（R1・R2）。

## Technical Context

**Language/Version**: Zig 0.17.1、Quint 0.35.0、Bash、Markdown

**Primary Dependencies**: 今あるものだけ。新しい依存は足さない。

**Storage**: 変えない（メモリの中のキャッシュと、レイヤーの情報だけ）

**Testing**: `zig build test`（llvmpipe）。ワーカーに試験だけの割り込みの口を足し、画面の側の受け取りを関数に切り出して、順を決めた試験で確かめる（R7）。`tools/quint-check.sh`。

**Target Platform**: Linux・Windows・macOS（憲章 VI）。試験は docker の `zvr-dev`（Linux）で流す。

**Project Type**: desktop-app ＋ CLI ＋ MCP（ZiVRA）

**Performance Goals**: 食い違いの起きない再生で、要求・解析・キャッシュの当たり・GPU への転送の数が、直す前と同じ（SC-006）。食い違ったときに増えるのは、そのレイヤーの要求 1 回と転送 1 回（キャッシュに無ければ解析 1 回）まで（FR-003・FR-011）。

**Constraints**: 今ある試験を書き換えない（SC-005）。ステップ番号でそろえるときの、ステップ数・選んでいるステップ・再生の続き方を変えない（FR-005）。時刻の数が 4,096 件を超える場合の決まりは作らない（まとまり B）。025 の文書は、モデルのほかは書き換えない。

**Scale/Scope**:
- コード: `src/studio/studio_host.zig`（ワーカー、受け取り、「時刻の同期」、見せる・隠す、削除・元に戻す、再読み込み、コメント 3 か所）、`src/mesh/layer_manager.zig`（`rebuildTimeTimeline`・`replaceSeq`・`removeAt`、コメント 1 か所）。`src/mcp/server.zig` は、試験だけの見込み。
- 試験: 上の 3 つのファイルに足す。
- モデル: `specs/025-quint-model-review/playback_reload.qnt`、`tools/quint-check.sh`。
- 文書: `specs/current/spec.md`（QA-002 の注と、末尾の 027 の節）。

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- I（Zig ＋ Vulkan の単一言語）: Zig の中で直す。→ 満たす
- II（明示的なメモリ制御）: 新しい確保は、時刻の一覧の作り直し（今ある道と同じ `gpa`）だけ。結果のメッシュの持ち主は変えない。→ 満たす
- III（形式検証・ファジング・Vulkan の検証）: 025 のモデルを直したコードに合わせ、破れていた 2 つの性質を `allInvariants` に入れる。パーサは変えないので、ファジングの対象は変わらない。受け取りの試験は、validation layer を有効にした llvmpipe で流す。→ 満たす
- IV（0.2 秒起動・CLI）: 起動と CLI の道は変えない。→ 満たす
- V（Spec Kit の自律実装ループ）: spec → モデル → 失敗する試験 → 実装 → 試験の順に進める。→ 満たす
- VI（3 OS）: OS に依存する処理は触らない。5 ターゲットのクロスビルドを流す。→ 満たす

違反は無い。Phase 1 のあとも同じ。

## 決まったこと（2026-12-23 に利用者が決めた）

どれも案 A。spec の Clarified・US3・US4・FR-005・FR-008・FR-011 に書いた。

- 全体の走査をしないと時刻が分からないデータの再読み込みでは、走査が終わるまで前のステップ数を保ち、走査の結果を受け取ったときに合わせる（research.md R5）。
- ステップを動かしてすぐ戻すと、統計と範囲が別のステップのまま残る不具合も、027 で直す（research.md R11）。
- 時刻の軸の切り替えとレイヤーの追加のあとのステップ数も、正しい数に合わせる（research.md R5 の 3 段目）。

実装のあとに、範囲の外としていた 3 つも 027 で直すと決めた（research.md R10。spec の US3 の 6・US4 の 7・US6・FR-012）。そのあとの確かめで見つけた、データが無い間に CPU を使い続ける不具合も直すと決めた（R13。US7・FR-013）。028 の plan で見つけた、時刻の軸を選ばずに開いた PVD の直し漏れも、027 で直すと決めた（R10 の 5・R12。US6 の 6）。

## Project Structure

### Documentation (this feature)

```text
specs/027-playback-worker-fixes/
├── spec.md
├── plan.md                    # この文書
├── research.md                # R1〜R13
├── data-model.md              # 結果の印、受け取り、2 回目のロック、ステップ数、選んでいる時刻、割り込みの口、モデル
├── quickstart.md              # 確かめの手順
├── checklists/
│   └── requirements.md
└── tasks.md                   # speckit-tasks で作る
```

外に見せる形（CLI の引数・MCP の JSON の形）は変えないので、`contracts/` は作らない。MCP の `total_steps` の値が変わることは、現行仕様の 027 の節に書く（FR-008）。

### Source Code (repository root)

```text
src/studio/studio_host.zig            # ワーカー、受け取りの切り出し、操作の直後の数え直し、試験
src/mesh/layer_manager.zig            # 時刻の一覧の作り直し、いちばん近い時刻のステップ、試験
src/mesh/playback_controller.zig      # 結果を作らずに要求を済ませる終わり方、試験
src/mesh/dataset_sequence.zig         # 全体の走査を済ませた印と、走査し直しが要る印（使うのは GUI だけ）
src/mcp/server.zig                    # 試験（削除のあとの total_steps と zvr_set_timestep の範囲）
tools/quint-check.sh                  # run を持つモデルで quint test も流す
specs/025-quint-model-review/playback_reload.qnt
specs/current/spec.md
```

**Structure Decision**: 新しいファイルは作らない。受け取りは `studio_host.zig` の中の関数に切り出し、イベントループと試験の両方から呼ぶ。ワーカーの本体は段ごとに分けず、試験だけの割り込みの口を 2 か所に足す。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
