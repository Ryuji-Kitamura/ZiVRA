# Quickstart: 021 の確かめ方

手元（Linux）で確かめられるのは 1〜3。4 は Windows の実機が要り、利用者が行う（spec の SC-008）。

## 前提

- 開発用の docker のイメージ `zvr-dev:latest`（Zig 0.17.1）。
- 試験は空のボリュームで流す（012〜014 と同じ。ボリュームの名前は `zvr-021-*`）。

## 1. 試験

```sh
docker run --rm -v "$PWD":/work:ro -w /work -v zvr-021-test:/work/.zig-cache \
  -e ZIG_GLOBAL_CACHE_DIR=/work/.zig-cache/global zvr-dev:latest \
  zig build test --prefix /work/.zig-cache/out --summary all
```

期待すること:
- すべての試験が通る（spec SC-006）。期待値を変えた試験は、名前と理由を `tasks.md` の記録に書く。
- 次の試験がある（spec SC-001〜SC-005）。どれも `windows` を引数にした関数を Linux で試す。
  - 候補の作り方: Windows で PATH に `ffmpeg.exe` が無いと候補に区切りの無い名前が入らず `path_missing` が真になる。PATH に `ffmpeg.cmd` だけでも同じ。Linux では今と同じ（`data-model.md`）。
  - 起動の手前の確かめ: Windows で区切りの無い `bundled`・`path` の候補は起動しない。`option`・`env` は起動する。
  - 候補が 0 件: 内蔵の形式の書き出しが通り、動画は `ffmpeg_not_found` になる。
  - 失敗の文: `contracts/messages.md` の 1・3・4 の例のとおり。`path_missing` が偽なら今と同じ。
  - PowerShell の引数: システムのフォルダを渡すと、最初の引数が `<そのフォルダ>\WindowsPowerShell\v1.0\powershell.exe` になる。

## 2. クロスビルド

5 つのターゲット（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）で `zig build -Dtarget=<ターゲット>` を流す（spec SC-007。014 の `quickstart.md` の 3 と同じ）。Windows 向けで、`SetDllDirectoryW` の宣言と `getSystemDirectoryWtf16Le` の呼び出しがビルドできることを確かめる。

## 3. 文書

- `specs/current/spec.md` の EXP-014・EXP-015、PowerShell の行、Vulkan のローダーの記述が、spec の FR-009 のとおりになっている。
- README の「動画の書き出しと ffmpeg」に、Windows の PATH の探し方、`.cmd`・`.bat` の指定、区切りの無い名前を指定したときのことが書いてある。
- `specs/backlog.md` に、macOS の名前だけの `dlopen` の件がある。

## 4. Windows の実機（利用者）

012 の実機の確かめと一緒に行える。ビルドした `zvr.exe` と同梱の `ffmpeg.exe` を、PATH に ffmpeg の無い Windows に置く。

1. 空のフォルダに、偽の `ffmpeg.exe` を置く（例: `C:\Windows\System32\notepad.exe` を写して名前を変えたもの。動くとメモ帳の窓が開くので、動いたかが目で分かる）。そのフォルダで `zvr export <データ> -o out.mp4 --codec h264` を実行する。
   - 偽物が動かないこと。
   - 標準エラーが `contracts/messages.md` の 1 の例の形になること（`path (ffmpeg.exe not found on PATH)`）。
2. 同じフォルダで `zvr export <データ> -o out.mp4`（既定の AV1）と `-o out.webm`（VP9）を実行し、今と同じに書き出せること。
3. GUI を起動し、今と同じに起動すること。［開く］・「フォルダを開く…」の画面が今と同じに出ること。
4. 作業フォルダに偽の `vulkan-1.dll`（中身は何でもよい）を置いて GUI を起動し、今と同じに起動すること（システムの Vulkan が読まれる）。
