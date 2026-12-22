# Quickstart: 026 の確かめ

作業ツリー `/home/kitamura/projects/zivra-026` で、docker の `zvr-dev` の箱の中で行う（Zig 0.17.1、ffmpeg 8.0.1、quint 0.35.0、llvmpipe）。

## 1. 自動の試験

- `zig build test`（全体）が通る。026 で足す・直す試験は spec の FR-011 と research.md R8 のとおり。
  - 形式ごとの途中の描画の失敗（動画・GIF・APNG・Animated SVG・連番PNG）。進み具合ありと無しの両方。
  - 書き込みの失敗、1 枚の画像の失敗。
  - 前からある同じ名前のファイル・`<名前>_frames`・`-o <フォルダ>/` が、失敗のあとも中身ごと残ること（SC-002）。
  - 動画から切り替えた連番PNG の失敗。
  - `/dev/full` が消えず、失敗の理由が今と同じこと。
  - 前に残った仮のもの（`.<名前>.zvr-tmp`）が、次の同じ名前の書き出しで片付くこと。
  - どの失敗のあとも、出力先のフォルダに `.zvr-tmp` で終わるものが残らないこと（SC-001）。
  - 動いていないプロセスの控えにある仮のものが起動のときの片付けで消え、動いているプロセスの控えと `.zvr-tmp` で終わらないパスが残ること（FR-012）。
  - MCP の `zvr_render_snapshot` の `save_path` と、CLI の `zvr view --headless --out`。
- 成功の出力・失敗の文・終了コードを確かめる今の試験は、変えずに通る。書きかけが残ることを確かめていた 3 か所（research.md R8）だけを直す（SC-003）。

## 2. CLI で手で確かめる

- 途中のステップを壊した時系列のフォルダを用意する。開く時点で弾かれないことを先に確かめる（`zvr inspect` などで、ステップの数が壊す前と同じこと）。
- 同じ名前のファイルを先に置いてから、次を流す。
  - `zvr export <フォルダ> -o out.gif`（ほかに `out.mp4`・`out.apng`）
  - Animated SVG: `-o out.svg` に、時系列の書き出しになる指定を付ける（指定の仕方は `zvr export --help` で確かめ、tasks の記録に書く）。
  - 連番PNG: `-o out_frames/`
- 確かめること:
  - 終了コードは `1`、標準エラーは `error: export failed: <理由>`。理由にパスが出るときは、指定したパス。
  - 先に置いたファイル・フォルダが、中身ごと残っている。`.zvr-tmp` で終わるものが無い。
- 壊していないデータで同じ指定を流し、成功して出力先が新しいものに置き換わることも確かめる。

## 2.5 起動のときの片付けと起動の時間

- 設定のフォルダ（`XDG_CONFIG_HOME` を作業用のフォルダに向ける）の `pending_exports/` に、使われていないプロセスの番号の控えと仮のファイルを置き、`zvr --version` などを 1 回流して、どちらも消えることを確かめる。
- 控えが無いとき・10 件あるときの起動の時間を、026 の前のビルドと比べる（SC-006）。

## 3. モデル

- `tools/quint-check.sh specs/025-quint-model-review/export_fallback.qnt` が `all passed`。
- `grep -n knownViolation specs/025-quint-model-review/export_fallback.qnt` が何も出さない（SC-004）。
- `joinAfterAbort` で描画の失敗のあとに片付けない写しで `noPartialVideoInv` の違反が、どの中断でも片付けない写しで `noPartialOutputInv` の違反が見つかる。
- 全部のモデル（`tools/quint-check.sh`、モデルを渡さない。clone で流す）が `all passed`。

## 4. 文書

- `specs/current/spec.md`: EXP-009 に出力先の決まりが、EXP-002 の GUI の項目に本体の × の動きがある。末尾に 026 の節がある。010・012 の節（1461・1495・1497 行目）は変わっていない（`git diff` で確かめる）。
- `specs/012-bugfix-and-reload/spec.md`: FR-003 と Edge Cases に 026 の注があり、本文は変わっていない（`git diff` で、足した行だけであること）。

## 5. 3 OS

- 5 ターゲットのクロスビルドが通る（憲章 VI。今の手順のとおり）。
- Windows での置き換え（`rename` で既存のファイルを置き換える）と、開いているファイルを消さない順は、#27（実機の確かめ）にまとめる。
