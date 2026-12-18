# Quickstart: 名前を ZiVRA に変えたことの確かめ（`014-rename-zivra`）

docker は `.refactor/scripts/zrun.sh <ボリューム>`（2 枠、箱ごとに 4.5GiB）で動かす。GUI は WSLg で、ReleaseFast の `zvr` を `--software` で開く。

1. 名前の残り: `git grep -n -I -E '\bp3\b|P3|p3_|p3-' -- . ':!specs/0*' ':!specs/014-rename-zivra'` が 0 件（名前でないものが残るなら、件数と理由を `tasks.md` に記録する）。
2. 試験: `zig build test --summary all` がすべて通る（013 の終わりの 775 件と、ICO の読み取りに足した試験）。
3. クロスビルド: `zig build -Dtarget=<t>` が x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos で通る。x86_64-windows の `zvr.exe` に ICON のリソースが入っている。
4. CLI: `zvr --version` が `zvr 0.1.0`。`zvr inspect <小さな VTK>` が今と同じ出力。
5. MCP: `zvr mcp` に `tools/list` を送ると 13 個がすべて `zvr_` で始まる。`p3_inspect_dataset` を呼ぶと「Unknown tool」。
6. 環境変数: `ZVR_FFMPEG` に ffmpeg を入れて動画を書き出すと、その ffmpeg を使う。`P3_FFMPEG` だけでは使わない。
7. 設定のフォルダ: `XDG_CONFIG_HOME` を空のフォルダにして書き出すと、`ZiVRA/last_export_dir` ができる。
8. GUI（WSLg）: 窓のタイトル・データを開く前の見出しが「ZiVRA」。［ヘルプ］の項目とカードが「ZiVRA について」、1 行目が「ZiVRA」。窓のアイコン（WSLg のタスクバー）が ZiVRA のアイコン。
9. 配布: `tools/package.sh x86_64-linux` の中の実行ファイルが `zvr`。`zivra.iss`・`release.yml` に `p3` が無い。
10. アイコンの作り直し: `tools/icon/build.sh` を流すと、`assets/icon/zvr.ico` が同じバイト列で作り直される。
11. Windows・macOS の実機: exe・タスクバー・ショートカット・Dock のアイコンと、名前の表示（利用者が確かめる）。
