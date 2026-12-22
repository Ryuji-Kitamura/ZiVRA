# Quickstart: 確かめの手順

作業ツリーは、ブランチ `025-quint-model-review` のもの。docker の箱は `zvr-dev`（枠は 2 つ）。作業ツリーは箱の中から `.git` を読めないので、モデルを渡さずに流すときは、scratchpad に `git clone` した写しを使う（024 の quickstart と同じ）。

## 1. 新しいモデル（SC-001・SC-002）

1. `tools/quint-check.sh specs/025-quint-model-review/playback_reload.qnt specs/025-quint-model-review/export_fallback.qnt` を箱の中で流す。typecheck・`allInvariants`・すべての witness が `ok` で、`all passed` で終わること。
2. data-model.md の 1.4・1.5・2.3・2.4 の名前が、どれもモデルにあること（`grep`）。

## 2. 壊して確かめる（SC-003）

1. 不変条件ごとに、その不変条件だけを破る流れを足した写しを scratchpad に作り（例: 2 回目のロックで gen を確かめない、確かめの画面を通らずに PNG を始める）、`quint run --invariant=<名前>` で違反が見つかることを確かめる。
2. 写しはリポジトリに入れない。どの不変条件をどう壊し、何歩で見つかったかを tasks.md の記録に書く。

## 3. 全部のモデル（SC-001・SC-006）

1. 直したあとの中身を scratchpad に `git clone` して（コミットしたあと）、モデルを渡さずに流す。12 個のモデルがすべて確かめられ、`FAIL` が 0 行で `all passed` で終わること。
2. 既存の 10 個のモデルの行の結果が、024 の記録（確かめの行 66 行がすべて ok）と同じであること（冒頭のコメントのほかは変えていないため）。
3. QA-002 の行に出る `.qnt` の数と、`git ls-files 'specs/*.qnt' | wc -l` が、どちらも 12。

## 4. 案内（SC-004・SC-005）

1. data-model.md の 3 節の表の各行について、モデルの冒頭に書いたことを読み比べる。
2. 既存のモデルの差分が、冒頭のコメントだけであること（`git diff master -- 'specs/0*/*.qnt'` に、コメント以外の行が出ない）。
3. spec の「調べたこと」の 008・012・015 の食い違いの各項目について、新しいモデルで直したか、直さない理由が、tasks.md の記録にあること。

## 5. 範囲（FR-009）

- `git diff --stat master`（コミットの前の変更も含める） に `src/` と試験のファイルが出ないこと。
- `quint verify` は手元で流せる歩数で流し、歩数と結果を記録する（CI には入れない）。
- モデルで見つかったコードとの違い（例: 確かめの画面で窓を閉じるとアプリを閉じる、research.md R5）は、記録に書き、issue の候補として利用者に出す。
