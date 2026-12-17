# Implementation Plan: 画面の配置の作り替えと「?」の説明（`011-ui-redesign`）

**Branch**: `011-ui-redesign`（ブランチは作らず master で進める） | **Date**: 2026-12-14 | **Spec**: `specs/011-ui-redesign/spec.md`

**Input**: `specs/011-ui-redesign/spec.md`。調べたことと決めた理由は `research.md`、型は `data-model.md`、決まりは `contracts/`、確かめ方は `quickstart.md`。

**Baseline**: 2026-12-14 の作業ツリー（010 の実装が乗ったもの）。行番号はこの作業ツリーのもの。

## Summary

GUI の画面を、上からメニューの帯・ツールバー・「左のパネル｜3D 表示」・状態の帯の形に作り替え、右のパネルは 3D 表示の上に重ねる（利用者の答え、2026-12-14）。今の機能は、表 1 のとおりメニュー・ツールバー・パネルへ移し、振る舞いは変えない。3D は、左のパネルと帯に覆われない領域（3D 表示の領域）に描き、書き出しの「窓の大きさ」は「3D 表示の大きさ」になる。

書き出しのモーダルは、利用者の案の画像（`reference/ref-export-modal.jpg`）の形（タブ・形式の横並び・見出しつきのまとまり）に並べ直す（spec の FR-031）。選択肢・既定値・記憶は変えない。

軽い追加として、メニューの帯（ファイル・編集・表示・ヘルプ）とキーのショートカット、パネルの開閉、全画面、グリッド床と境界ボックス、設定カード、ヘルプのカード、状態の帯（状態・メモリ・GPU）を足す。グリッド床と境界ボックスは、GUI の画面・GUI の書き出し・CLI・MCP で同じ画素に描き、既定はオフ。

GUI 全体の 28 か所に「?」を付け、カーソルを合わせると説明書きを出す。

書き出しの画像・動画、CLI の出力、MCP の応答は、グリッド床・境界ボックスの指定を足したこと、MCP の応答に 2 項目がいつも増えること、縦横比が約 0.96 未満の出力で［全体表示］・既定の視点の距離が延びること（FR-032）、MCP の書き出しで zoom が 2 回効いていたのを 1 回に直すこと（FR-033）を除いて変えない（FR-012）。そのため、書き出しの HUD の配置を、画面の配置から切り離して今のまま固定する（`research.md` 1 節）。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig の標準ライブラリ。新しい外部の依存は足さない。OS の機能（全画面・プロセスのメモリ）は、今の `window.zig` と同じく、実行時に読み込む OS のライブラリの関数で呼ぶ。

**Storage**: N/A（表示のオン・オフ・パネルの開閉は、起動の間だけメモリに持つ）

**Testing**: `zig build test`（llvmpipe、`VK_LAYER_KHRONOS_validation`）、`quint`（新しい `ui_shell.qnt` と今の 5 つのモデル。`ui_shell.qnt` の `verify` は、くり返し流すゲート（W5）で 6 手（約 3 分）、モデルを変えたときは 10 手（約 29 分）。到達の確認（witness）15 本は `run --max-samples=20000 --max-steps=30` で、それぞれ `[violation]` になることを見る）、5 つのクロスビルド。すべて Docker イメージ `p3-dev` の中で、uid 1000・ボリューム `p3-011-cache` で行う。GUI の見た目は WSLg の窓でも確かめる（`quickstart.md` 6 節）。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップアプリと CLI（単一の実行ファイル）

**Performance Goals**: 新しい目標は無い。1 フレームの描き直しの頻度は今と同じ（入力・再生・読み込みのあったときだけ）。メモリの値を聞くのは 1 秒に 1 回で、値が変わったときだけ描き直す。

**Constraints**:

- shader（`shaders/*.vert`・`*.frag`）と SPIR-V は変えない（グリッド床・境界ボックスは今の line のパイプライン、パネルの切り抜きは scissor で描く）。
- 書き出しの画素・CLI の出力・MCP の応答は、FR-012 の例外を除いて変えない（SC-011-3）。
- 論理 800x600・960x540・1280x720 と拡大率 1.0〜2.0 で、部品が窓に収まる（FR-025・FR-026）。
- 起動の時間（憲章 IV の 0.2 秒）に効く処理は足さない。

**Scale/Scope**: `src/` の変わるファイル 9（Q8 の答えで `camera.zig` を含む）と `tools/wslg/x11.py`、新しいファイル 6（下の Project Structure）。`studio_overlay.zig`（10,643 行）の画面の部分の多くを書き直す。

## Constitution Check

*GATE: Phase 0 の前に確かめ、Phase 1 の設計の後にもう一度確かめる。*

- I（Zig 単一・FFI 境界ゼロ）: 適合。すべて Zig で書く。`@cImport` は足さない。全画面とメモリの値は、今の `window.zig` と同じく、実行時に読み込む OS の関数を Zig の宣言で呼ぶ（X11 の `xcb` の関数表、Win32 の `user32`・`kernel32`、macOS の Objective-C の送信と `task_info`）。
- II（明示的なメモリ制御）: 適合。新しい純粋なモジュール（配置・メニュー・説明の文面・書き出しの HUD の配置・グリッド床の線）は、確保をしないか、呼び出し側のバッファに書く。グリッド床の線は多くても 94 本の固定長の配列。UI の描画の区切りは、今の頂点の並びと同じく overlay が持つ `ArrayList` に足す。Linux のメモリの値は `/proc/self/statm` を固定長のバッファ（64 バイト）で読む。
- III（形式検証・ファジング・Vulkan 検証。NON-NEGOTIABLE）: 適合。
  - Quint: 新しいモデル `ui_shell.qnt` を作る（下の「Quint のモデルの要否」）。今の 5 つのモデルは書き換えず、今のまま通ることを確かめる。
  - ファジング: 011 は、壊れた入力を読むパーサ・解凍器を足さない・変えない。CLI の新しい指定は値を取らない対の形で、`parseDisplayFlag` の今の試験の形に足す。`/proc/self/statm` の読み取りは、数字の並びの解釈を表の試験で確かめる（空・桁あふれ・区切り無し）。
  - Vulkan: shader は変えない。3D 表示の領域の viewport・scissor、UI の区切りごとの scissor、グリッド床・境界ボックスの線を描いた場面を、`validation_errors: 0` の試験に入れる。`spirv-val` は今の SPIR-V のまま通る。
- IV（0.2 秒の起動・CLI ファースト）: 適合。起動の処理に足すのは、パネルの開閉とメニューの状態の初期値だけ。GPU の名前は今ある値を使う。メモリの値は最初のフレームの後に聞く。新しい機能のうち、画素に効くもの（グリッド床・境界ボックス）は CLI・MCP でも指定でき、GUI だけの機能にしない。
- V（Spec Kit のループ）: 適合。spec → clarify（2 回）→ plan（この文書）→ tasks → 実装の順で進める。仕様どおりに作ると動かない所は、spec を先に直す（下の「spec の直し」）。
- VI（3 OS・OS 依存は薄い層に）: 適合。
  - 全画面は `src/platform/window.zig` の `PlatformWindow.setFullscreen`、メモリの値は新しい `src/platform/process_memory.zig` に置く。UI と描画の層は、OS の違いを `menu_model` の `os` の引数（キーの表記と修飾キー）でしか見ない。
  - 5 つのクロスビルドを完了のゲートにする。
  - Windows・macOS の実機での確認は、5 つのクロスビルドと OS に依存しない部分の自動試験までで完了とし、実機は「未確認（理由）」と記録する（利用者の答え、2026-12-14）。

違反は無い（Complexity Tracking は空）。

**Phase 1 の後の再確認（2026-12-14）**: `research.md`・`data-model.md`・`contracts/`・`quickstart.md` を書いた後も、上の 6 つの判定は変わらない。

**利用者の答えを入れた後の再確認（2026-12-14）**: 右のパネルを重ねる配置、書き出しのモーダルの並べ直し、MCP の応答の 2 項目、書き出し中の画面、カードの中の説明書きを入れた後も、6 つの判定は変わらない。書き出しのモーダルの並べ直しは overlay の中だけで、shader・OS 依存の層に手は入らない。Q8 の答え（案 C）で、`camera.zig` に縦横比を見る関数が増え、GUI・CLI・MCP の 3 つの入口で同じ関数を使う。shader は変えず、判定は変わらない（憲章 IV の「GUI だけの機能にしない」にも合う）。

### Quint のモデルの要否

新しいモデル `specs/011-ui-redesign/ui_shell.qnt` を作る。009・010 は「主スレッドだけで変わる状態なので不要」としたが、011 はその判断を写さない。理由は次のとおり。

- 前例がある。003 の `ui_viewport.qnt` はモーダルとホバーの変化が必ず描き直しを立てることを、005 の `layer_sync.qnt` の `popupExclusivityInv` は「モーダルの間は FPS のポップアップが閉じている」ことを、モデルで示した（現行仕様の UI-009 の出典の「004/FR-012 の Quint モデル」はこの 005 のモデル）。
- FR-028 は、この排他の対象を FPS のポップアップ 1 つから 5 種類（メニュー・FPS のポップアップ・出したままの説明書き・設定カード・ヘルプのカード）に広げ、Esc の順（いちばん上を 1 つだけ閉じる、何も無ければ終えない）と、モーダル・書き出し中・文字の入力中の扱いを決める。組み合わせが 009 の表より大きく、見落としを表の試験より見つけやすい。
- 005 の `layer_sync.qnt` は書き換えない（経緯として残す）。新しいモデルが、005 の `popupExclusivityInv` を含む形で引き継ぐ。

モデルの範囲:

- 状態: `picker_over`（書き出しの設定の上にピッカーが重なる）、`transient`（無し・メニュー 4 種・FPS のポップアップ・出したままの説明書き・設定カード・ヘルプのカード）、`child_tip`（設定カード・モーダルの中の出したままの説明書き）、`hover_tip`（ホバーの説明書き）、`modal`（無し・ピッカー・書き出しの設定・書き出し中・完了・失敗）、`text_focus`（文字の入力中か）、`quit_requested`、`redraw`。
- 遷移: 各物を開く（クリック・キー）、外を押す、Esc、モーダルを開く・閉じる、書き出しを始める・終える、文字の入力を始める・終える、ショートカットのキー、ホバーの出入り、フレームを描く（`redraw` を下ろす）。
- 不変条件:
  - `transient` は同時に 1 つ（型で表すのでなく、開いている物の集合の大きさが 1 以下として書き、型に頼らない）。
  - モーダルが開いている間は `transient` が無い（005 の `popupExclusivityInv` を広げたもの）。
  - `child_tip` は、親（設定カードかモーダル）が開いている間だけある（親を閉じると消える）。
  - 書き出し中は `transient` も説明書きも無い。
  - Esc で `quit_requested` にならない（UI-018）。Esc は 1 層だけ閉じ、文字の入力中は入力をやめるだけ（`ESC_TEXT_FIRST`）。
  - カーソルの説明書き（`hover`）は、モーダルを開く・書き出しを始める・親を閉じるときに消える（`hoverOwnerInv`）。
  - 説明書きを出したモーダルでスクリムを押すと、説明書きだけが消える（利用者の答え、2026-12-14）。
  - 文字の入力中・モーダルの間に、新しいショートカットで状態が変わらない（FR-020）。
  - 状態が変わったら、描くまで `redraw` が立っている（003 の `uiRedrawConsistencyInv` と同じ）。
- 到達の確認（witness）: メニューを開いたまま FPS のポップアップを開くと、メニューが閉じる道。パネルの説明書きを出したまま書き出しのモーダルを開くと、説明書きが消える道。モーダルの中の説明書きを出してから Esc を 2 回で、説明書き → モーダルの順に閉じる道。設定カードの「?」を押しても設定カードが開いたままの道。
- 実装と照らす試験（`data-model.md` 6.2 の表の全行）を overlay の試験に置く。

## Project Structure

### Documentation (this feature)

```text
specs/011-ui-redesign/
├── spec.md
├── plan.md                  # この文書
├── research.md              # Phase 0: 調べたこと、決めた理由
├── data-model.md            # Phase 1: 型と状態
├── quickstart.md            # Phase 1: 基準の採取と確かめ方
├── contracts/
│   ├── screen-layout.md     # 区分の寸法（右のパネルを重ねる）、パネルの中身、丸め、状態の帯、書き出しのモーダルの新しい形
│   ├── help-texts.md        # 「?」の付け先 28 件と説明の文面
│   └── cli-and-mcp.md       # --grid-floor / --bounding-box、p3_set_display の grid_floor / bounding_box
├── ui_shell.qnt             # W0 で Quint の担当が作って検証済み
├── reference/               # 利用者の参考画像 3 枚（書き出しのモーダルの案を含む）
├── checklists/
│   └── requirements.md
└── tasks.md                 # speckit-tasks が作る（この plan では作らない）
```

### Source Code (repository root)

```text
src/
├── ui/
│   ├── studio_overlay.zig   # 変更: 画面の部品の作り直し（メニューの帯・ツールバー・パネル・状態の帯・説明書き・設定とヘルプのカード）、書き出しのモーダルの並べ直し（タブ・チェックボックス）、書き出し中の画面の帯とパネル、UI の描画の区切り、排他の状態
│   ├── shell_layout.zig     # 新規: 区分の計算と物理の矩形への丸め（純粋）
│   ├── menu_model.zig       # 新規: メニュー・命令・OS ごとのキーと表記（純粋）
│   ├── help_texts.zig       # 新規: 「?」の付け先と文面の表（純粋）
│   ├── export_hud_layout.zig # 新規: 書き出しの HUD の配置。今の computeLayout の式を移す（純粋）
│   └── vector_icons.zig     # 変更: 歯車・丸に ?・三角（開閉）・全画面のアイコンを足す
├── render/
│   ├── vk_context.zig       # 変更: DisplayConfig の 2 項目、RenderParams の scene_rect、viewport・scissor・ペインの分割、UI の区切りの scissor、ガイドの線の描画、キーと命令、全画面とメモリの呼び出し、resolveGuiExport を呼ぶ所（`:5819`。関数は `studio_overlay.zig:496` のままで、渡す大きさを `sceneRectPx` に）、イベントのループから切り出す試験用の純粋な関数（キー・メモリ・視点合わせの縦横比）、書き出し中の画面に帯とパネルを描く
│   ├── scene_guides.zig     # 新規: グリッド床・境界ボックスの線（純粋）
│   └── camera.zig           # 変更: 縦横比を見る fit と倍率 k(a)（FR-032）
├── export/
│   └── video_exporter.zig   # 変更: SVG・Animated SVG にガイドの線を足す（オフのときは今と同じ）、書き出しの縦横比で距離を合わせる（FR-032）
├── cli/
│   └── commands.zig         # 変更: --grid-floor / --no-grid-floor / --bounding-box / --no-bounding-box、使い方の文
├── mcp/
│   └── server.zig           # 変更: p3_set_display の grid_floor / bounding_box、writeDisplayJson の 2 項目、描く大きさの縦横比で距離を合わせる（FR-032）
├── platform/
│   ├── window.zig           # 変更: setFullscreen（X11・Win32・Cocoa）
│   └── process_memory.zig   # 新規: プロセスの常駐メモリ（Linux・Windows・macOS）
└── root.zig                 # 変更: 新しいモジュールを並べる（試験を集めるため）

tools/wslg/x11.py            # 変更: move と key の命令（WSLg の窓の確認用）
specs/current/spec.md        # 011 の差分の反映（実装の後）
```

**Structure Decision**: 今の 1 つのプロジェクトの構成のまま進める。新しい決まり（配置・メニュー・説明の文面・書き出しの HUD の配置・ガイドの線）は、10,643 行の `studio_overlay.zig` に積まず、純粋な小さなファイルに分けて、それぞれのファイルに試験を置く。描くことと押した位置の判定は、今と同じく `studio_overlay.zig` に残す。OS 依存の処理は `src/platform/` だけに置く（憲章 VI）。

## Design

### 1. 窓の区分と 3D 表示の領域（US1・US3、FR-001〜FR-010・FR-025〜FR-027）

- 区分の寸法は `contracts/screen-layout.md` 2 節。左のパネルは 3D 表示の横に、右のパネルは 3D 表示の上に重ねる。パネルの幅は `clamp((論理の幅 − 320) ÷ 2, 200, 260)`。論理 800x600・960x540・1280x720 で両方のパネルを開くと、3D 表示の領域は 560 × 504・700 × 444・1020 × 624、見えている部分は 320 × 504・440 × 444・760 × 624（下限 320 × 240 を満たす）。
- 3D 表示の領域（`sceneRectPx`）と見えている部分（`sceneVisibleRectPx`）の物理の矩形を 1 か所ずつで求める。viewport・scissor は 3D 表示の領域。ギズモ・凡例・比較表・トースト・再生の帯・案内は見えている部分。縦横比・［全体表示］・並べて比較のペイン・パンの高さ・「3D 表示の大きさ」の書き出しは、すべて 3D 表示の領域を使い、右のパネルの開閉では変わらない（Q7 は案 A。`research.md` 2・3 節、`contracts/screen-layout.md` 2.2・4 節）。
- `RenderParams.scene_rect` が無いとき（オフスクリーンの書き出し・CLI・MCP）は、今と同じ窓全体の描画になる。
- 見えている部分の幅が 470 未満では、再生の帯を詰めた形（高さ 88）にする。今の部品は幅 320 に入らないため（`research.md` 10 節、`contracts/screen-layout.md` 1 節）。

### 1.1 縦横比を見る［全体表示］（FR-032、Q8 は案 C）

- 距離の式: 範囲を囲む球の半径 r（対角線の半分）、縦の視野の半角 φ（45° の半分）、縦横比 a から、横の半角 θ = atan(a × tan φ)。距離 d = max(対角線 × 1.35, r ÷ sin θ)。a ≥ 0.9626 では、左の値（今と同じ）がそのまま選ばれ、画素は変わらない（`max` が左の値をそのまま返すので、ビットまで同じ）。縦は今の式で収まっている（`research.md` 3 節）。
- 倍率 k(a) = d ÷ (対角線 × 1.35)（a ≥ 0.9626 で 1）。例: 0.89 で 1.07、0.80 で 1.18、0.56 で 1.64。
- 使う縦横比: 描く領域。並べて比較では `computeComparisonPanes`（`layer_manager.zig:294`）のペインのうち、いちばん小さい縦横比。
- `camera.zig`: 今の `fitToBounds`・`fitBoundsKeepOrientation`・`applyPreset`（縦横比を見ない）は残し、縦横比を取る版と k(a) を求める純粋な関数を足す。今の関数の試験は変わらない。
- 入口ごと:
  - GUI の画面: 今カメラを合わせている所（データを開いたとき `vk_context.zig:2131`、視点のボタン `:5429`、［全体表示］`:5438`、レイヤーを足したとき `:5693`・`:5701`）で、そのときの `sceneRectPx`（並べて比較ではペイン）の縦横比を渡す。合わせた後に窓や左のパネルで縦横比が変わっても、合わせ直さない（今と同じ）。
  - GUI の書き出し: 画面のカメラ（`exportMedia` の `initial_cam`）の距離に、k(書き出しの縦横比) ÷ k(画面で最後に合わせたときの縦横比) を掛ける。合わせたときの縦横比はカメラと一緒に持つ（`fit_aspect`。一度も合わせていなければ倍率 1 として扱う）。今の縦横比ではなく合わせたときの値を使うのは、距離に入っている倍率がそのときのものだから（窓を変えた後でも比が正しい）。どちらも 0.9626 以上なら比は 1 で、main と同じ画素。
  - 追記（2026-12-15、実装で分かったこと）: 上の「レイヤーを足したとき `:5693`・`:5701`」は、その行（作り替え前の控え p3/tmp/gui/vk_context.zig.before-T007）を見ると、レイヤーの［X 方向に自動配置］（`layers_auto_space_x`）と［オフセットをリセット］（`layers_reset_offsets`）で合わせ直す所だった。レイヤーを足すときに合わせ直す所は無い。spec FR-032 と tasks の T087・T090 の「レイヤーを足したとき」も、この 2 か所と読む。「一度も合わせていなければ倍率 1」は、書き出しの距離に掛ける k(書き出し) ÷ k(fit_aspect) の全体を 1 とする（距離を変えない）と読む。
  - CLI: `exportMedia` で `initial_cam` が無いとき（`video_exporter.zig:1693`）、`fitToBounds` の距離に k(書き出しの縦横比) を掛ける。`--zoom` などはその後で、今と同じ。
  - CLI の `p3 view --headless`: カメラを `OrbitCamera` でなく `CameraParams`（向きと `zoom`）で渡し、距離は `buildOrbitMvp`・`buildOrbitEye`（`vk_context.zig:6044-6084`）が「球の半径 ÷ sin 22.5° × 1.15 ÷ zoom」で決める。この 2 つの関数に描く大きさ（並べて比較ではペイン。`:2557` で `pw`・`ph` を渡している）を渡し、距離を max(今の値, 半径 ÷ sin(横の半角)) ÷ zoom にする。縦横比 0.852 以上では今の値のまま（`max` が左の値をそのまま返す）。この 2 つの関数は `orbit_camera` が無いときだけ使われ、呼ぶのは `p3 view --headless`（`commands.zig:2193`）と試験（`vk_context.zig:6208`）だけ。
  - MCP: 読み込み・`preset` で合わせる距離は今のまま（縦横比を見ない）持ち、描くとき（`p3_render_snapshot` の `renderOffscreenFrame`、`p3_export_media` の `exportMedia`）に k(描く大きさの縦横比) を掛ける。`zoom` は、合わせた距離に対する倍率のまま。
- 書き出しの中のカメラの動き（ターンテーブル・断面スイープ）は、最初の距離をそのまま使う（球で合わせるので、回しても切れない）。

### 1.2 MCP の書き出しの zoom（FR-033）

- 今の原因: `p3_export_media` は、`zoom` を入れた後のカメラ（距離 = 合わせた距離 ÷ zoom、`server.zig:601`）を `initial_cam` に渡し、同時に `cfg.zoom` = 合わせた距離 ÷ 今の距離（`:1237`）も渡す。`exportMedia` は `initial_cam` の距離を `cfg.zoom` でもう一度割る（`video_exporter.zig:1700`）。`p3_render_snapshot` はカメラをそのまま使う（`renderOffscreenFrame`）。team-lead が 010 の入ったビルドで再現を確かめた（zoom 2 で、`p3_render_snapshot` の板の高さ 346 px、`p3_export_media` 694 px、zoom なし 174 px。`tmp/q8/zoom.sh`）。
- 直し方: `p3_export_media` では `cfg.zoom` を 1 にして、`zoom` を入れたカメラだけを渡す（`server.zig:1237` の 1 か所）。`exportMedia` の `cfg.zoom` は、CLI の `--zoom`（`initial_cam` が無いとき）のためにそのまま残す。GUI の書き出しは `cfg.zoom` が 1 のままなので変わらない。
- FR-032 との合わせ: MCP は、描くとき（`p3_render_snapshot`・`p3_export_media` の両方）に、`zoom` を入れたカメラの距離へ k(描く大きさの縦横比) を 1 回だけ掛ける。2 つのツールで同じ関数を通す。
- 試験: SC-011-13 の試験を `server.zig` の試験に足す（同じ視点・大きさの 2 つのツールの PNG を比べる。zoom 1 と 2）。zoom を 1 以外にして `p3_export_media` の画素を見ている今の試験は、検索して数える（作業の順序の 1）。

### 2. 書き出しの HUD の固定（FR-012、SC-011-3）

- 今の `buildExportHudVertices`（`studio_overlay.zig:2150`）は、画面と同じ `computeLayout` の矩形と、画面と同じ描く関数（`emitScalarCard`・`emitGizmo`・`emitCompareSummaryCard`・`emitSideBySideOverlay`・`emitHudCaption`）を使う。作り替えの前に、矩形の式を `export_hud_layout.zig` に移し、5 つの関数の今の中身を書き出し専用の関数として残す。移した直後に書き出しの HUD の頂点のハッシュが変わらないことを試験で確かめてから、画面の作り替えに入る（`research.md` 1 節）。

### 3. メニュー・キー・パネル・全画面（US1、FR-002・FR-013・FR-020・FR-028・FR-029）

- 命令の表とキーは `data-model.md` 2.2。キーの出来事から命令を引く `commandForKey` は純粋な関数で、OS を引数に取る（macOS は Command）。今あるキーの処理（`vk_context.zig:2236-2304`）は残し、その前に新しい命令を引く（文字の入力中・モーダルの間は引かない）。
- 開いている物の排他と Esc の順は `data-model.md` 6 節と `ui_shell.qnt`。
- 終了（FR-029）: 今のキーの処理の `'q', 'Q' => running = false`（`vk_context.zig:2291`）を消す。終了は `commandForKey` の `quit`（Ctrl+Q、macOS は Command+Q）だけで、文字の入力中・モーダルの間・書き出しの最中は引かない。呼ばれていない `runXcbWindow` の同じ行（`:1767`。`:6170` でコンパイルのためだけに参照）も消す（振る舞いは変わらない）。`ui_shell.qnt` の `LEGACY_Q_CATCHES_CTRL_Q = false` は、この形（Ctrl なしの `q` で終わらない）を表す。
- macOS の Command+Z は、今の Ctrl+Z の処理（`:2293`）と同じ扱いにする（モーダルの間も効き、文字の入力中は効かない）。`commandForKey` で引く新しい命令とは扱いを分ける（FR-013）。
- 書き出しの最中は、窓の `×` だけで終える（今と同じく、書き出しが終わってから閉じる。008 FR-002）。`×` で書き出しを中止するのは次の feature。
- 全画面は `PlatformWindow.setFullscreen`（`research.md` 8 節）。

### 4. グリッド床・境界ボックス（US4、FR-014〜FR-018）

- `DisplayConfig` の 2 項目（既定 `false`）。線は `scene_guides.zig` で作り、GPU の描画（今の line・line_blend のパイプライン、shader は変えない）と SVG の両方が使う（`research.md` 4 節）。
- GUI の書き出しは `vk.display` をそのまま使うので、画面の「表示」メニューに従う。
- CLI・MCP の指定は `contracts/cli-and-mcp.md`。

### 5. 「?」と説明書き（US2、FR-021〜FR-024）

- 付け先と文面は `contracts/help-texts.md`（28 件）。文字数と内部の名前を試験で全件確かめる。
- 書き出しのモーダルは、FR-031 の形に並べ直し、行のラベルの列（104）と見出しの右に「?」を置く（`contracts/screen-layout.md` 7 節、`research.md` 11 節）。

### 5.1 書き出しのモーダルの並べ直し（FR-031・FR-024）

- 上から: 見出し → 「出力タイプ＆形式」とタブ（静止画・アニメーション・動画）→「形式」の横並び →「動き」→「大きさ」2 段 → 形式ごとの設定 →「オーバーレイ表示」のチェックボックス 3 つ →「保存先・ファイル名」（ファイル名の欄と拡張子、保存先フォルダの欄と［フォルダを選択］）→ フッター（出力するパス・［閉じる］・［書き出し］）。
- カードの幅 680・高さ 586（詰めた形 516）は 009 のまま。形式の 3 行がタブと 1 行になって 2 行分空き、そこに見出し 3 つが入る。
- 「3D 表示の大きさ（W × H）」の名前を保って、論理 800 に収める: 1 段目に「3D 表示の大きさ」196 と 3 つの大きさ（89 ずつ）、2 段目に「3840 × 2160」・「その他」・入力欄・範囲の案内。範囲の案内の文を「幅 64〜7680・高さ 64〜4320」から「64〜7680 × 64〜4320」に縮める（範囲の値は同じ）。
- 画像と違えたところ（高さ 586 に収めるため）: 出力するパスは保存先の下の行でなくフッターに置く。ファイル名・保存先フォルダのラベルは欄の上でなくラベルの列に置く。
- 別のタブを押すと、いつもそのタブの最初の形式（PNG・APNG・MP4）を選ぶ（Q9 は案 B）。今のタブを押し直したときは形式を変えない。選んでいるタブの形式は、すべて同時に並べる（UI-024 の読み方。Q10 の答え）。

### 6. 状態の帯・設定カード・ヘルプのカード（US4、FR-016〜FR-019）

- 状態の帯の値は `data-model.md` 7 節。「読み込み中」は、裏のワーカーが働いている間と、レイヤーを足す処理の間に出る。データを開く同期の処理の間はフレームを描かないので出ない（開く処理を裏へ移すのは範囲外。`research.md` 7 節）。
- 書き出し中は、スクリムの下にメニューの帯・ツールバー・パネル・状態の帯（「書き出し中」）を描く（利用者の答え、2026-12-14。`research.md` 7 節）。3D は今と同じく描かない。

### 7. 作業の順序（tasks への申し送り）

1. 基準の採取（`quickstart.md` 1 節）。今の作業ツリーで、書き出しの画素・MCP の応答・CLI の出力・書き出しの HUD の頂点・書き出しのモーダルの中身（選択肢・既定値・記憶）を採って、試験の定数に写す。
2. 書き出しの HUD の配置を `export_hud_layout.zig` に移す（画素が変わらないことを 1 の基準で確かめる）。
3. 純粋なモジュール（`shell_layout`・`menu_model`・`help_texts`・`scene_guides`・`process_memory`）と、その試験。`ui_shell.qnt` もここで並べて書ける。
4. 描画の土台: `scene_rect`、UI の区切りの scissor、ガイドの線（GPU・SVG）、CLI・MCP の指定。ここまでは画面の見た目を変えない。
5. 画面の作り替え: メニューの帯 → ツールバー → 左のパネルと重ねる右のパネル → 3D 表示の上の部品 → 状態の帯 → 設定とヘルプのカード → 「?」と説明書き → 書き出しのモーダルの並べ直し → 書き出し中の画面の帯とパネル。
6. 試験の書き直し（下の「試験への影響」）。`sc0085_hash_*` の新しい値は、WSLg の窓の画面と照らしてから決める。
7. 全画面（3 OS）、`x11.py` の `move`・`key`、WSLg の窓での確認（`quickstart.md` 6 節）。
8. MCP の書き出しの zoom（FR-033）: `server.zig:1237` の直しと SC-011-13 の試験。FR-032 の MCP への当てはめと同じ所なので、続けて行う。
9. 縦横比を見る［全体表示］（FR-032）: `camera.zig` の k(a) と縦横比を取る関数と試験 → GUI の視点合わせ・GUI の書き出し・CLI・MCP への当てはめ → 縦横比 0.9626 未満の基準の作り直しと SC-011-12 の試験。2 より後なら、いつでも入れられる（画面の作り替えとは独立）。
10. `specs/current/spec.md` への反映。

### 8. 試験への影響

- ツールバーのボタンを添字で押す行: `studio_overlay.zig` に 21 行、`vk_context.zig` に 2 行（8831・8896）。並びが変わるので、命令の名前で部品を引く試験の道具（`menu_model.Command` から部品の矩形を返す関数）に置き換えて書き直す。行の一覧は `research.md` 13 節。
- `computeLayout` を使う試験: `studio_overlay.zig` に 56 行、`vk_context.zig` に 3 行。無くなる `Layout` の項目（`slice_card`・`display_card`・`variables_card`・`layer_card`・`scalar_card`・`welcome_card`）を使うものは、パネルの節・3D 表示の中の案内の矩形で書き直す。
- 画面の頂点のハッシュ `sc0085_hash_*`（`studio_overlay.zig:9952-9963`）の 10 個: `buildVertices` 全体のハッシュなので、モーダルの場面を含めて 10 個すべて変わる。書き出しのモーダルの中身（選択肢・既定値・記憶）が変わらないことは、ハッシュとは別に、1 で採った基準と照らす試験で確かめる。
- 書き出しのモーダルの配置の試験（009 の SC-009-3 の試験、`appendExportPart` の一覧、`studio_overlay.zig:7594` 付近）: 新しい形（`contracts/screen-layout.md` 7 節）で書き直す。
- 書き出し中の画面: `sc0085_hash_exporting` と、`vk_context.zig:7921` の「RenderParams.skip_mesh draws only the background, the scrim, and the card」を直す（008 の見た目が変わる。spec の差分に書いた）。
- MCP の応答を比べる試験: `display` に 2 項目が増えた形に直す。
- `q` で終わることを確かめる今の試験: 検索して無かった（`'q'` は `vk_context.zig:1767`・`:2291` の処理だけ）。Ctrl なしの `q` で終わらないこと、Ctrl+Q がモーダルの間に効かないことの試験を足す。
- `p3 view --headless` の画素の試験: 今の試験の大きさは縦横比 0.852 以上なので変わらない見込み。作業の順序の 1（基準の採取）で、`buildOrbitMvp` の距離を仮に 2 倍にしたビルドで落ちる試験を数えて確かめる。
- 「窓の大きさ」の文字を見る試験（`studio_overlay.zig:7561-7566`・`8018`・`8040-8056` 付近）: 「3D 表示の大きさ」に直す。
- 書き出しの画素・MCP・CLI の試験: 縦横比（並べて比較ではペイン）が 0.9626 以上のものは直さない（既定のオフで今と同じになることを確かめる側）。0.9626 未満のものは、FR-032 で画素が変わるので基準を作り直す。
  - コードを読んで数えたもの（2026-12-14）:
    - GUI の書き出しと直接の `exportMedia` を比べる試験（`vk_context.zig:7297-7410`）: 1 レイヤーで書き出し 64x64（縦横比 1）、直接の呼び出しは `env.cam` を渡し（`:7408`）、試験の中で GUI の視点合わせをしないので、GUI の経路の比は k(1) ÷ 1 = 1 で、一致は保たれる。
    - GUI の書き出しの大きさの試験（`:7482-7530`）: 1280x720 から 7680x4320 と 64x64 で、どれも縦横比 1 以上。変わらない。
    - `vk_context.zig:9188-9190` の並べて比較の画面外の描画（1280x720 の 2 ペイン = 0.89）: カメラを試験の中で渡していて、`renderOffscreenFrame` は k を掛けないので変わらない。
    - MCP の並べて比較の描画（`server.zig:4516` の試験。192x128 の 2 ペイン = 0.75 で k が掛かる）: PNG の頭と統計の値だけを見ていて画素を比べないので、通る。
    - CLI の `--layout side-by-side` の試験（`commands.zig:3641` 付近）: 引数の解釈だけで、描かない。
    - 幅が高さより小さい大きさで描く試験: `.width = N, .height = M` と MCP の `"width":N,"height":M` を検索して、描く試験には無かった（`svg_writer.zig` の 2x4 などは図形の単体の試験）。
  - 上は検索と読みで数えたもの。作業の順序の 1（基準の採取）で、k を 1 から変えると値が変わる試験を、実行して確かめる（k を仮に 2 にしたビルドで落ちる試験を数える）。`tools/ffmpeg/e2e.sh` の大きさはどれも 1 以上の縦横比で、変わらない。
- `camera.zig` の試験: 今の `fitToBounds` の試験は変わらない。k(a) の表の試験（0.9626 以上で 1、0.80 で 1.18 など）と、横長の板（x 0〜4・y 0〜1）が縦横比 0.5〜0.96 の正面で左右に切れない試験を足す。
- 追記（2026-12-14、実装で分かったこと）: 並べて比較の区切りの線を見る試験「UI scale: side-by-side divider sits on the physical pane split (1279px at 2.0 -> 639)」（`studio_overlay.zig`）。上の数え方から漏れていた。ペインは 3D 表示の領域（`sceneRectPx`）を割る（FR-001・Q7 の案 A）ので、区切りの線も 3D 表示の領域を割った位置に移し、この試験を 3D 表示の領域の割り方で書き直す（T071。物理の画素にそろえる、という試験の意図は変えない）。
- 追記（2026-12-14、実装で分かったこと）: 細い矩形が物理の画素にそろうことを見る試験「UI scale: thin rects (separators, carets) are whole physical pixels」（`studio_overlay.zig`）。上の数え方から漏れていた。ツールバーの区切りの線を `toolbar.contains(r.x, r.y)`（端を含む）で拾うため、ツールバーの下端（y 72）から下に伸びる左のパネルの境のヘアライン（`contracts/screen-layout.md` 1 節）も数えてしまう。拾う条件を「線の頭がツールバーの下端より上」にする（T069。区切りの線の本数と幅を見る意図は変えない）。
- 追記（2026-12-15、実装で分かったこと）: 書き出しのモーダルの今の試験 3 本（`studio_overlay.zig`）。上の「書き出しのモーダルの配置の試験」の数え方から漏れていた。「StudioOverlay export modal controls stay inside the card without overlapping」「StudioOverlay export modal HUD toggles fit the card and reach ExportConfig.hud」「StudioOverlay export modal: format switch changes the settings rows, WebM disables H.264」。どれも選んでいないタブの形式を直接押す・並べるので、タブの形（FR-031）の後は成り立たない。T081 で、主張は変えずに押す場所を直し（別のタブの形式は先にタブを押す）、配置を見る部分は `contracts/screen-layout.md` 7 節の値に合わせる。
- 追記（2026-12-15、実装で分かったこと）: 書き出しのモーダルの今の試験、さらに 2 本（`studio_overlay.zig`）。「StudioOverlay export modal closes in the same event via ×, ［閉じる］, and outside click」は、［閉じる］を共通の `pickerCloseRect(card)` の位置（右下）で押していて、契約 7.4 の並び（［閉じる］［書き出し］）ではそこが［書き出し］になる。押す場所だけを書き出しのモーダルの×と［閉じる］の矩形に直す（同じイベントで閉じる・action が none・次のフレームにスクリムが無い、の主張は変えない）。「export modal 「その他」 field selects its value on focus: ... (T018)」は、「その他」を押した直後の値を 1280 × 720 と見ていて、「その他」の初期値が 3D 表示の大きさになった（T079 の指揮者の判断 (3)）ので成り立たない。「その他」の前に［1280 × 720］を押す 1 行を足す（後ろの主張と値は変えない。引き継ぐ値そのものは T014 の試験が見る）。どちらも T081。
- 追記（2026-12-15、実装で分かったこと）: 書き出し中の画面に帯とパネルを描く（FR-009）ことで成り立たなくなる今の試験 2 本。上の「書き出し中の画面」の数え方から漏れていた。「010 T017: the progress count shows frame numbers past 10,000 …」（`studio_overlay.zig`）は、補助 `expectGlyphText` が頂点 0 から 6 個ずつ区切って読むため、スクリムより前のパネルの頂点で区切りがずれる。スクリムから後ろの頂点を渡す形にする（T085 で直した 2 本と同じ。主張と値は変えない。T088）。「GUI export size: … the card keeps the window size (009 T016, SC-009-1, FR-005)」（`vk_context.zig`）は、書き出し中のフレームの頂点の範囲が窓とちょうど同じことを見ていて、右のパネルの影（UI-005）が窓の右端の外まで頂点を出すため成り立たない。範囲の確かめを、スクリム（窓全体の四角）が 0〜窓の大きさであることなどに書き直す（窓の大きさで描き書き出しの大きさで描かない、という意図は変えない。T086）。

## 利用者の答え（2026-12-14、plan の段の問い）

- Q1（MCP の応答）: 案 A。`p3_set_display`・`p3_render_snapshot` の応答の `display` に、`grid_floor`・`bounding_box` をいつも出す。spec の FR-012 に例外を足した（`contracts/cli-and-mcp.md` 2.2）。
- Q2（縦長の［全体表示］）: 「右側のメニューは重ねていいですよ。左メニュー｜描画領域と右メニューみたいな構成」。右のパネルを 3D 表示の上に重ねる形にした（spec の FR-001・Clarifications）。この形で出た問いは Q7・Q8（どちらも下のとおり答えが出た）。
- Q3（実機）: 案 A。5 つのクロスビルドと、OS に依存しない部分の自動試験までで完了とし、実機は「未確認（理由）」と記録する（spec の SC-011-6）。
- Q4（書き出し中）: 案 A。スクリムの下に帯とパネルも描く。008 の見た目と試験 2 つが変わる（spec の FR-009・差分）。
- Q5（設定カードの「?」）: 案 A。説明書きは、付いているカード・モーダルと同時に開ける（spec の FR-028）。
- Q6（「3D 表示の大きさ」が入らない）: 利用者の案の画像（`reference/ref-export-modal.jpg`）の形に並べ直す（spec の FR-031、Design 5.1）。並べ直しで、名前を保ったまま論理 800 に収まった。
- 説明の文面の英語の略語: 「併記する」（spec の FR-023、`contracts/help-texts.md`）。
- 終了のキー（analyze の H4）: `q` だけで終わる作りをやめ、終了は Ctrl+Q（macOS は Command+Q）だけ。モーダル・文字の入力中は効かない。macOS の Command+Z は今の Ctrl+Z と同じ扱い（spec の FR-013・FR-029・差分の UI-018、Design 3）。
- 書き出しの最中の終了（analyze の M4）: 窓の `×` だけ（書き出しが終わってから閉じる）。`×` での中止は次の feature（書き出しの別スレッド化）で作る（spec の範囲外）。
- `p3 view --headless`（analyze の M10）: FR-032 を当てる（Design 1.1）。縦長の画素が変わることを spec の差分に書いた。
- MCP の書き出しで zoom が 2 回効く件（team-lead が再現を確かめた）: 利用者の答え「011 の中で直す」。spec の FR-033・SC-011-13、FR-012 の例外、差分、Design 1.2。

その後の問い（同じ日）への答え:

- Q7（右のパネルの下になる 3D）: 案 A。［全体表示］・ペイン・「3D 表示の大きさ」の書き出しは、右のパネルの下も含めた 3D 表示の領域全体で決める（spec の FR-001・SC-011-11）。
- Q9（タブを押したときの形式）: 案 B。別のタブを押したときは、いつもそのタブの最初の形式（PNG・APNG・MP4）を選ぶ（spec の FR-031）。続けて確かめた答え: 今のタブを押し直したときは形式を変えない。
- Q10（タブと UI-024）: 利用者の答え「各タブにおいて選べる値はすべて同時に並べると解釈してください。必要に応じて文書を書き換えてもいいです」。UI-024 は「選んでいるタブの中で、選べる値をすべて同時に並べる」と読む。spec の差分に UI-024 の読み方の明確化を足し、FR-031 を直した。
- Q8（2 ペインの縦長）: 案 C。すべての入口（GUI の画面・GUI の書き出し・CLI・MCP）で、［全体表示］と既定の視点の距離を縦横比を見る式に変える。縦長の書き出し・CLI・MCP の画素が main から変わり、試験の基準も作り直す（spec の FR-032・FR-012・差分、Design 1.1、試験への影響）。続けて確かめた答え: GUI の書き出しは案 A（画面の距離に k(書き出し) ÷ k(合わせたとき) を掛ける。Design 1.1）。利用者に見せた再現は、横長の板 `tmp/q8/wide.vtk` を 1280x800・正面で、1 ペインは全体が入り、2 ペイン（640x800）は両端が切れたもの（`tmp/q8/` の 2 枚の PNG）。

## 問い（利用者の判断が要るもの）

無い（2026-12-14 の答えで、すべて決まった）。

## spec の直し（この plan の段で行ったもの）

- 利用者の答え（2026-12-14）を Clarifications に足し、FR-001・FR-007〜FR-010・FR-012・FR-014・FR-022〜FR-025・FR-028・SC-011-2・SC-011-4・SC-011-6・SC-011-11・Edge Cases・差分を直し、FR-031（書き出しのモーダルの形）と EXP-023 を足した。Q7・Q10 の答えを待つ所に NEEDS CLARIFICATION を置き、答えが出てから外した。Q7・Q9・Q10 の答えを Clarifications に足し、FR-001・FR-031・SC-011-11・EXP-018 の差分を直し、差分に UI-024 の読み方の明確化を足した。Q8 の答えで FR-032 と SC-011-12 を足し、FR-012 の例外・Edge Cases・差分（UI-011・UI-AC15、main から変わるもの）を直し、NEEDS CLARIFICATION は 0 個になった。
- FR-019: 「画像の『P3 3D Studio』には合わせない」は事実と違った。今の題名の既定が「P3 3D Studio」（`vk_context.zig:221`）で、参考画像と同じ。`src/` に題名を上書きする所が無いことも確かめた（`StudioWindowOptions` を作る所と `.title =` を検索。ほかはファイルの選択の窓の題名だけ）。「今の『P3 3D Studio』のまま変えない」に直した。
- 「main から変わるもの」: 「［全体表示］の距離が変わる」は事実と違った（距離の式は縦横比を見ない）。「式は変わらないが、縦横比が変わるので写る範囲が変わる」に直した。その後、Q8 の答え（案 C）で、縦横比が約 0.96 未満では距離も変わる形に改めた（FR-032）。

## Risks

- `studio_overlay.zig` の画面の部分の多くを書き直すので、表 1 の操作の取りこぼしが起き得る。SC-011-1 の試験（表 1 の全操作を新しい部品から行って `UiAction` が今と同じ）を、作り替えの前に、今の部品で書いて通しておき、作り替えの後も通ることで確かめる。
- パネルの中の幅（論理 208）は、今のレイヤーの部品（幅 348）より狭い。段に分けて縦に長くなり、レイヤーが多いとスクロールが要る（`contracts/screen-layout.md` 3 節）。
- 文字の幅は、フォントの送り幅を足した見積もり。収まることは試験で確かめる（009 と同じ）。
- 説明の文面の事実（選択肢の名前・範囲の決まり方）は、2026-12-14 に照らした。実装の段でもう一度照らす（`contracts/help-texts.md` 1 節）。
- 書き出しのモーダルを並べ直すので、009 の寸法・座標を前提にした試験と、009・010 の窓で確かめる手順は書き直しになる。選択肢・既定値・記憶は基準の試験で守る。
- FR-032 で、縦横比 0.9626 未満の出力の画素が main から変わる。基準の作り直しで、変わるはずの無い出力（横長の大きさ）まで作り直さないよう、作り直すのは縦横比で選んだ試験だけにする。
- 右のパネルが 3D の上に重なり、写し方は 3D 表示の領域全体で決める（Q7 は案 A）ので、800x600 で両方のパネルを開くと、データの右半分ほどが右のパネルの下に入る。見るには右のパネルを閉じる。
- 拡大率 1.25 などの見た目は WSLg の窓（X11 は 1.0）で確かめられない。overlay の試験（1.25・1.5・2.0）で確かめる。
- WSLg の窓の確認には `x11.py` の `move`・`key` が要る。足すまで、ホバーとキーは自動試験だけで確かめる。

## Complexity Tracking

憲章の違反は無いので、書くことは無い。
