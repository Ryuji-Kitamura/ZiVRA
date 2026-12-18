# Research: 不具合の直しと、フォルダの再読み込み（`012-bugfix-and-reload`）

行番号は 2026-12-17 の作業ツリー。spec の節「調べたこと」に書いたことは繰り返さず、plan で決めたことの理由と、spec の後に調べたことを書く。

---

## 1. ffmpeg が無いときの扱い

### 1.1 既定の値を、部品でなく入口で決める

- Decision: `ExportConfig.ffmpeg_fallback` の既定（`.png_sequence`、`src/export_config/export_config.zig:303`）は変えない。GUI・CLI・MCP の入口が、`.fail` か `.png_sequence` を決めて渡す。
- Rationale:
  - 「失敗にする」仕組みは、もう部品にある。`applyVideoFallback`（`export_config.zig:825-833`）は `.fail` のとき `FfmpegNotFound`・`FfmpegEncoderUnavailable`・`FfmpegFailed` を返し、`ffmpeg_failed` のときは、その前に書きかけの動画を消している（`src/media/video_exporter.zig:302-307`）。
  - 部品の既定を変えると、`video_exporter.zig` の試験のうち少なくとも 3 件（`:1211`・`:1931`・`:4106` の試験）が、既定の切り替えを前提にしていて変わる。入口で決めれば変わらない。
- Alternatives considered: 部品の既定を `.fail` に変える案。3 つの入口のどれも値を書かずに済むが、部品の試験が変わり、GUI でも既定に頼ることになる。入口ごとに意図を書くほうが読みやすいので採らない。

### 1.2 GUI の事前の確かめの場所

- Decision: ［書き出し］を受け取った所（`.export_media`、`src/studio/studio_host.zig:1960`）で、`beginExportProgress` の前に確かめる。
- Rationale:
  - 書き出しの本体（`exportFromStudioModalFitted`、`:2229-2345`）の中で確かめると、もう「書き出し中...」の画面を 1 枚出した後になる（`:1958-1963` の注記。`exportProgressFlushInv`）。確かめの画面に「書き出し中」が一瞬はさまる。
  - 判定は、書き出しの中で使うものと同じ `chooseFfmpeg`（`src/media/ffmpeg_job.zig:178`）を、同じ候補（`StudioOptions.ffmpeg_candidates`、`studio_host.zig:70`。CLI と同じ `resolveFfmpegCandidates` で作る、`src/cli/commands.zig:67-69`）とコーデック（`resolveVideoCodec`、`export_config.zig:816`）で呼ぶ。中身は候補ごとに `ffmpeg -hide_banner -encoders` を 1 回動かすだけで、描画はしない。
- Alternatives considered: 書き出しの画面を開いたときに確かめて、画面に出しておく案。押す前に分かるが、画面を開くたびに ffmpeg を動かすことになり、形式を変えるたびに確かめ直す必要がある。spec の求め（押したときに尋ねる）より広いので採らない。

### 1.3 途中の失敗（`ffmpeg_failed`）

- Decision: GUI は `.fail` を渡し、`FfmpegFailed` が返ったら、`failed` でなく `confirm_fallback`（理由 `ffmpeg_failed`）へ移す。［連番PNG で書き直す］は、形式を `png_sequence` にして、もう一度書き出しの流れに入れる（描き直す）。
- Rationale: 部品は、`.fail` のとき、書きかけを消してからエラーを返す（`video_exporter.zig:302-307`）。今の切り替え（`.png_sequence`）も、全フレームを描き直している（`writeSequenceInto`、`:311-312`）ので、描く量は今と同じ。
- Alternatives considered: 描いたフレームを控えておき、連番PNG に書くだけにする案。描き直しを省けるが、フレームをすべてメモリに溜めることになり、010 で決めた「溜めない」に反する。

### 1.4 既定が「失敗」に変わって、変わる試験

既定（`.fail`）の動きに合わせて書き換える試験は 4 件。ffmpeg を見つからない場所にして、連番PNG への切り替えを期待している。

- CLI: `src/cli/commands.zig:3498` の試験（`:3523`・`:3545-3557`）、`:3632` の試験（`:3655`）。
- MCP: `src/mcp/server.zig:3557` の試験（`:3653`・`:3660`）、`:4651` の試験（`:4694`・`:4715-4728`・`:4806`・`:4817`）。

書き換え方: 既定のままの呼び出しはエラーになることを確かめる形に変え、同じ試験に、指定（`--ffmpeg-fallback png-seq`・`ffmpeg_fallback: "png_sequence"`）を付けて今と同じ結果になる呼び出しを足す。今の期待（`<名前>_frames`、`fallback_reason`）は、指定を付けた呼び出しで残す。

- `commands.zig:2278` の試験は、MP4 か切り替えのどちらでもよい形（`:2444`）なので、ffmpeg が手元に無い環境で、失敗を許す形に直す必要がある（tasks で中身を読んで決める）。
- 実装の結果（2026-12-17）: 書き換えたのは CLI `:2278`・`:3498` と MCP `:3557`・`:4651` の 4 件。CLI `:3632`（SC-010-1）は動画を書き出さないので変わらなかった。ほかに、011 の基準のハッシュの試験（CLI の help・MCP の tools/list）を、012 で足した分を落としてから比べる形にした（`tasks.md` の記録）。
- `studio_host.zig:2994`・`:3365` の試験は `/nonexistent/ffmpeg` を使うが、動画の形式を書き出しているかは未確認（読んだ範囲 `:3036-3060` に動画の指定は無い）。tasks の最初に確かめる。

---

## 2. Windows のフォルダの画面

- Decision: `IFileOpenDialog` を `FOS_PICKFOLDERS` で使う。出せないときは今の `SHBrowseForFolderW` へ下がる。
- Rationale: `IFileOpenDialog` は Windows Vista からの、ファイルを開く画面と同じエクスプローラーの形の画面で、フォルダを選ぶ形にできる。今の `GetOpenFileNameW`（ファイルを開く）と見た目がそろう。
- 呼び方（`@cImport` を使わず、関数表を `extern struct` で宣言する）:
  - `CoCreateInstance(&CLSID_FileOpenDialog, null, CLSCTX_INPROC_SERVER, &IID_IFileOpenDialog, &dialog)`（`ole32.dll`）。
    - `CLSID_FileOpenDialog` = `{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}`
    - `IID_IFileOpenDialog` = `{D57C7288-D4AD-4768-BE02-9D969532D960}`
    - `IID_IShellItem` = `{43826D1E-E718-42EE-BC55-A1E261C37BFE}`
  - 関数表の並び（`IFileOpenDialog`）: IUnknown（QueryInterface・AddRef・Release）、IModalWindow（Show）、IFileDialog（SetFileTypes・SetFileTypeIndex・GetFileTypeIndex・Advise・Unadvise・SetOptions・GetOptions・SetDefaultFolder・SetFolder・GetFolder・GetCurrentSelection・SetFileName・GetFileName・SetTitle・SetOkButtonLabel・SetFileNameLabel・GetResult・AddPlace・SetDefaultExtension・Close・SetClientGuid・ClearClientData・SetFilter）、IFileOpenDialog（GetResults・GetSelectedItems）。全部で 29 項目。
  - `IShellItem` の並び: IUnknown の 3 つ、BindToHandler・GetParent・GetDisplayName・GetAttributes・Compare。全部で 8 項目。
  - 選択肢: `FOS_PICKFOLDERS`（`0x20`）・`FOS_FORCEFILESYSTEM`（`0x40`）・`FOS_PATHMUSTEXIST`（`0x800`）。今の値に足す（`GetOptions` → `SetOptions`）。
  - 最初のフォルダ: `SHCreateItemFromParsingName`（`shell32.dll`）で作った `IShellItem` を `SetFolder` に渡す。
  - パス: `GetDisplayName(SIGDN_FILESYSPATH = 0x80058000)` の文字列を UTF-8 に直し、`CoTaskMemFree` で返す。
  - キャンセル: `Show` が `0x800704C7`（`HRESULT_FROM_WIN32(ERROR_CANCELLED)`）を返す。
- 親の窓: 今と同じく `null`（`dialog.zig:308`・`:335`）。親を渡すと画面が窓の上に固定されるが、今のファイルの画面とそろえて、012 では変えない。
- 確かめられないこと: 関数表の並びと GUID の誤りは、Windows の実機で動かさないと分からない。手元は Linux で、Windows はクロスビルドまで。並びは Microsoft の公開の `shobjidl_core.h` の宣言の順に書き、関数表の項目の数（29・8）を試験で固定する。実機での確認は「未確認（実機が無い）」と記録し、利用者が Windows で確かめる手順を `quickstart.md` に書く。
- Alternatives considered: PowerShell の `FolderBrowserDialog`（今の切り替え先）を前に出す案。これも古い形の画面なので、報告の不具合が直らない。

---

## 3. 再読み込み

### 3.1 フォルダで開いたことの記録

- Decision: `DatasetSequence` に `opened_from_directory`（bool）を足し、`openDirectory` で `true` にする（当初の enum `source_kind` の案は、今の型 `SourceKind`（`dataset_sequence.zig:16`）と CLI・MCP の出力 `source_kind` に名前がぶつかるので、T007 で変えた）。`.kind` は変えない。
- Rationale: 今は、フォルダで開いたものも、ファイルを複数選んだものも `.kind = .file_list`（`src/mesh/dataset_sequence.zig:721`・`:1004`）で、区別できない。`kind` を変えると、読み込みの分岐（`.file_list` を見る所）が変わるので、別の項目にする。
- Alternatives considered: 再読み込みのときに `source_path` をディレクトリか stat して決める案。ファイルを 1 つ選んで開いたあとに、同じ名前のフォルダができた、などの場合に誤る。開いた時点で覚えるほうが確か。

### 3.2 中身の差し替えと、古い結果の捨て方

- Decision: `LayerManager.replaceSeq(index, new_seq)` を足して、層の設定を残したまま中身だけを差し替える。差し替えた層の、番号で当たりを決めるキャッシュ（`LayerStepCache`・`uploaded_step`・`loader.gpu_keys[id]`）を消し、今の世代番号（`epoch`）を `resetDatasetShape` で進める。
- Rationale:
  - 今は、層の設定を残して中身だけを差し替える処理が無い（`.seq =` の代入はどこにも無い）。層を消して足し直すと、識別色・名前・順番が変わる（`addLayer` は新しい id と色を割り当てる、`src/mesh/layer_manager.zig:497-526`）。
  - キャッシュは番号だけで当たりを決める（`LayerStepCache.cached_step`、`layer_manager.zig:199-262`。`WorkerGpuKey.local_step`、`studio_host.zig:645-650`）。中身を差し替えると、同じ番号の別のファイルを当たりと見るので、消す必要がある。
  - 読み込みのスレッドは、ディスクを読む間ずっと鍵（`loader.mutex`）を握っている（`studio_host.zig:542`〜`:693`）。UI が鍵を取って差し替えれば、読み込みの途中には割り込まない。鍵を離してから UI が受け取るまでの隙間の結果は、`resetDatasetShape` が `epoch` を進めて捨てる（`:258-276`）。新しい世代番号は要らない。
- Alternatives considered: 層ごとに一覧の世代番号を持たせ、結果に付ける案。`epoch` で足りるので、今は採らない。`reload.qnt` で、`epoch` だけで不変条件が保てることを確かめる。

### 3.3 再生と時間軸

- 総数が変わると、`resetDatasetLocked` が再生を止める（`src/mesh/playback_controller.zig:263`）。spec の Edge Cases（再生は止めない）のため、再読み込みの前に再生中だったら、後で `setPlaying(true)` を呼ぶ。
- 時間の候補（`TimeSourceOption.values`）は一覧の長さに結び付いている（`dataset_sequence.zig:72-73`）ので、層 0 を差し替えたら探し直す（`scan_requested`、`studio_host.zig:1931-1946`）。時間軸の選択は番号（`time_axis_id`）で持つので、再読み込みの前に名前を控え、探し終わったら `findTimeAxis`（`dataset_sequence.zig:315-339`）で選び直す。今の `pending_time_var` の流れ（`studio_host.zig:7196-7213`）を使う。

### 3.4 今のステップの選び直し

- Decision: 表示していたファイル名（`TimestepEntry.label`）を新しい一覧で探す。無ければ、名前の自然な順（`naturalLessThan`）で、そのファイル名より前にある、最後のファイルを選ぶ。それも無ければ 0。
- Rationale: 一覧は名前の自然な順に並ぶ（`dataset_sequence.zig:690-694`）ので、二分探索で「前にある最後のもの」が決まる。消えたファイルの「すぐ前に残っているもの」（spec の US5 の 4）と同じ。
- 純粋な関数として `src/mesh/reload.zig` に置き、表の試験で確かめる（`data-model.md` 4 節）。

---

## 4. 比較サマリの呼び名

- 変える所（「比較表」→「比較サマリ」）:
  - `src/ui/studio_overlay.zig:4096`（左パネルのボタン）
  - `src/ui/help_texts.zig:79`（ヘルプの見出し）、`:113`（説明の「右上の表」）
  - `src/ui/help_texts.zig:174`（見出しの期待値の試験）、`src/ui/studio_overlay.zig:12473`（試験の名前）
  - `specs/011-ui-redesign/contracts/help-texts.md` は 011 の記録なので変えない。012 の `contracts/gui-behavior.md` に新しい文を書く。
  - 現行仕様（`specs/current/spec.md`）の「比較表」「比較 HUD」（`:236`・`:305`・`:318`・`:346`・`:409`・`:608`・`:621`・`:640`）は、実装の後の反映で直す。
- カードの見出し（`studio_overlay.zig:6521`・`:1894`）はもう「比較サマリ（…）」なので、文字は変わらない。書き出しの画素は変わらない。

---

## 5. CLI の `--preset fit`

- 今の動き: `parsePreset` は `fit` を `.isometric` にする（`src/cli/flags.zig:79`）。書き出しは、`fitToBoundsAspect(bbox, preset, …)` で合わせた後に、`--yaw`・`--pitch` を上書きする（`src/media/video_exporter.zig:234-244`）。距離は向きに関係なく対角線 × 1.35（`src/render/camera.zig:86`）で、等角の角度は既定の向き（0.65・0.45 ラジアン、`camera.zig:25-26`・`:305`）と同じ。
- そのため、今の CLI の `fit` は、結果として「既定の向きで全体を収め、`--yaw`・`--pitch` を後から当てる」動きになっている見込み。新しい形（向きを入れてから `fitBoundsKeepOrientationAspect`）と画素が同じかは未確認（試験で比べる）。違うのは、`--yaw`・`--pitch` を入れた後に収め直すかどうかで、範囲を囲む球で合わせるので、距離は同じになる見込み。
- Decision: `CameraPreset.fit` を足し、意味を「向きを変えずに収める」と型で表す。CLI のヘルプに載せる。画素が今と変わらなければ、それを試験で固定する。変わるなら、spec の SC-001a（CLI と MCP で同じカメラ）を優先し、変わることを quickstart に書く。

---

## 6. 012 の範囲の外で見つけたこと（F-004）

- UI のスレッドが、鍵（`loader.mutex`）を取らずに `loader.layers` を書き換える・読む所がある。
  - `studio_host.zig:7245`（`setGlobalStep`。鍵は `:7238-7239` のブロックの中だけ）
  - `:7105-7138`（結果を受け取った後のループ）
  - `:1912-1925`（`.set_active_scalar`）
- 読み込みのスレッドは、鍵を取って同じ層（`global_step` など）を読む（`:542`〜）。そのため、データの競合（片方が書く間に片方が読む）の恐れがある。表に出た不具合は、まだ見ていない。
- 012 より前からの作りで、012 の要件には無いので直さない。`.refactor/findings.md` に F-004 として記録し、利用者の判断（2026-12-17）で後の feature で扱う。012 の再読み込みは、鍵を取って書き換えるので、この問題を増やさない。
