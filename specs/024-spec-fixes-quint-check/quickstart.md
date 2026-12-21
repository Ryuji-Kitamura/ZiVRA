# Quickstart: 確かめの手順

作業ツリーは、ブランチ `024-spec-fixes-quint-check` のもの。docker の箱は `zvr-dev`（枠は 2 つ。メモ「docker のメモリの上限」）。

## 1. quint-check（SC-005・SC-006）

1. 直す前の出力を取る: メインのリポジトリ（`.git` が読める所）で、直す前の台本を、モデルを渡さずに箱の中で流し、出力を保存する。
2. 直したあと、メインのリポジトリと同じ中身の所（作業ツリーは箱の中から `.git` を読めないので、scratchpad に `git clone` した写しの台本を直した中身に替えたもの）で、同じ方法で流し、1 の出力と行ごとに比べる。確かめた行の数・結果・最後の `quint-check: all passed` が同じであること（10 個のモデル）。
3. git の一覧を作れない場合: scratchpad に、台本と、読めない先を指す `.git` ファイルだけを置いた写しを作り、モデルを渡さずに流す。終了コード 2 と、`contracts/quint-check.md` の 1 つ目の文が標準エラーに出て、`all passed` が出ないこと。
4. モデルが 0 個の場合: scratchpad に、台本と空の git リポジトリだけを置いた写しを作り、流す。終了コード 2 と `quint-check: no models to check` が出て、`all passed` が出ないこと。
5. モデルを 1 つ渡した場合: 直したあとの台本で、モデルを 1 つ（例: `specs/018-time-and-layers/time_sync.qnt`）渡して流し、そのモデルだけが確かめられること。
6. `bash -n tools/quint-check.sh` が通ること。shellcheck は手元にも箱にも無いので、「未確認（道具が無い）」と記録する。

## 2. 現行仕様（SC-001〜SC-004）

1. `grep -n 'zvr info' specs/current/spec.md` が 32 行目の 1 行だけ（SC-001）。
2. 対象の一覧の行と末尾の節の見出しに、014・015・016・018・021・023・macOS の Vulkan のローダーの 7 つが出ること（SC-002）。
3. QA-002 の行に出る `.qnt` の数と、`git ls-files 'specs/*.qnt' | wc -l` が、どちらも 10（SC-003）。
4. #19 の 5 つの項目ごとに、直した行か、直さなくてよい理由（spec の「調べたこと」）を、PR の本文から 1 か所でたどれること（SC-004）。
5. 新しい 3 つの節の中身が、research.md の R1 の材料（各 feature の spec・tasks の記録）に無いことを書いていないこと。読み比べて確かめる。

## 3. 範囲（SC-007）

- `git diff --stat master...HEAD` に、`src/` と試験のファイルが出ないこと。出るのは `specs/024-spec-fixes-quint-check/`・`specs/current/spec.md`・`tools/quint-check.sh` だけ（`.specify/feature.json` は git の管理の外）。
- PR の CI（8 つのチェック）がすべて通ること。
