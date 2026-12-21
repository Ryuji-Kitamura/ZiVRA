# Contract: `tools/quint-check.sh`

開発者が手元か docker の `zvr-dev` の箱で流す台本。この feature で変えるのは、確かめるモデルが無いときの扱いだけ。

## 呼び方（変えない）

```text
tools/quint-check.sh [--verify] [--steps N] [model.qnt ...]
```

## 出力と終了コード

- 確かめた行: `<モデルのパス> <段>` と `ok` / `FAIL ...` の行（変えない）。
- 最後の行: 全部通れば `quint-check: all passed`（終了コード 0）、どれかが失敗なら `quint-check: FAILED`（終了コード 1）（変えない）。
- 新しく足す 2 つ（次の文を標準エラーに出し、`all passed` も `FAILED` も出さない。一覧を作れないときは、その前に git のエラーの行も出る）
  - モデルを渡されず、`git ls-files` で一覧を作れなかったとき: `quint-check: could not list the models with git ls-files; pass the model files as arguments`、終了コード 2。
  - 確かめるモデルが 0 個のとき: `quint-check: no models to check`、終了コード 2。
- 引数の誤り（`--steps` に数でないもの）: 今と同じく終了コード 2。

## 変えないこと

- モデルを渡したときは、渡したモデルだけを確かめる。
- モデルを渡さず、`git ls-files` が使えるときは、`specs/*.qnt` のうち git が管理するものを確かめる。フォルダを探して足すことはしない。
- 各モデルの引数（`args_for`）、確かめの段（typecheck・run・witness・`--verify` のときの verify）、出力の形。
- 出力の文は英語のまま（台本の既存の出力が英語のため。リポジトリの決まりに従う）。
