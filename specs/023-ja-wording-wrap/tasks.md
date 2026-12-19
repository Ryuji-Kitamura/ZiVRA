# Tasks: 画面の日本語と折り返しを直す

**Input**: `specs/023-ja-wording-wrap/` の spec.md・plan.md・research.md・data-model.md・contracts/line-break.md・quickstart.md
**Tests**: 折り返しは試験を先に書く（憲章 III）。文言は、今の試験を直した文言に合わせる。

## Phase 1: Setup

- [X] T001 分岐元（`4e57755`）で `zig build test --summary all` を流し、試験の件数をこの文書の「記録」に書く。根拠: SC-003

## Phase 2: Foundational（US2 の折り返しの本体）

- [X] T002 [US2] `src/ui/overlay_logic.zig` に、`contracts/line-break.md` の「守ること」1〜6 を確かめる試験を先に書く（行頭の禁止・行末の禁止・英数字の並び・長いパスの区切り・1 文字で幅を超えるとき・`out.len` に達したとき）。今の `wrapByEstimate` で失敗することを確かめる。根拠: FR-006〜FR-009
- [X] T003 [US2] `src/ui/overlay_logic.zig` に、文字の種類と 2 文字の間の種類（`data-model.md` の BreakKind）を決める関数と、幅の測り方を引数にした `wrapWith` を作り、`wrapByEstimate` を `wrapWith` の上に載せ替える。T002 の試験が通る。根拠: FR-006〜FR-010、research R1〜R4
- [X] T004 [US2] `src/ui/studio_overlay.zig` の `wrapByAdvance` を、フォントの実際の幅で `wrapWith` を呼ぶ形にする。根拠: FR-010
- [X] T005 [P] [US2] `src/ui/overlay_logic.zig` に、乱数で作った文字列（日本語・英数字・括弧・句読点・空白を混ぜる）と乱数の幅で、「守ること」1〜6 が成り立つことを見る試験を足す。根拠: 憲章 III、FR-009

## Phase 3: User Story 1・3（文言）

- [X] T006 [US1] [US3] 利用者に見える日本語の文字列を、ファイルごとに洗い出し、直す案（場所・直す前・直した後・当てはまる決まり・変えない部分）を作る。対象は spec の「調べたこと」の 18 ファイル。試験が自分の記録にだけ出す文字列は外す。根拠: FR-001〜FR-004、research R5・R6
- [X] T007 [US1] [US3] 案を `specs/023-ja-wording-wrap/wording.md` にまとめ、同じものを同じ語で呼ぶようにそろえる。FR-004 に当たる部分を変える案が無いことを確かめる。根拠: FR-005
- [X] T008 [US1] [US3] `wording.md` の文字列ごとに、同じ文字列を使う所（`src/` のコードと試験、`specs/current/spec.md` の引用）を置き換える。`{s}` の数と順を変えない。根拠: FR-003・FR-011
- [X] T009 [US1] [US3] 試験を流し、落ちた試験を見て、文言の置き換えの漏れと、入りきらなくなった所（SC-006）を直す。入りきらない所は、文言を短くして `wording.md` も直す。根拠: SC-003・SC-006

## Phase 4: User Story 2 の仕上げ

- [X] T010 [US2] `src/ui/overlay_logic.zig` か `src/ui/studio_overlay.zig` に、GUI で折り返す文（ヘルプ・ようこその画面・データが無いときの説明・確かめの画面・書き出しの警告と失敗の文）を、いくつかの幅で折り返し、決まりに反する切れ目が 0 か所であることを見る試験を足す（直した後の文言で）。根拠: SC-001

## Phase 5: Polish

- [X] T011 `specs/current/spec.md` の末尾に「023 の反映で分かった、main からの変化」の節を足す（変わった出力は、日本語の文言と GUI の折り返しの位置だけであること、FR-004 の部分は変わらないこと）。根拠: FR-011
- [X] T012 空のキャッシュで `zig build test --summary all`、5 つのクロスビルド、`tools/quint-check.sh` を流し、結果を「記録」に書く。`wording.md` の件数と、変わった文字列の数が合うことを確かめる。根拠: SC-002〜SC-005
- [ ] T013 GUI の目で見る確かめ（quickstart の 7）は利用者に頼む。根拠: quickstart（2026-12-20: 1 回目の実装を利用者が見て、語の途中の改行が見つかった。2 回目の確かめは T030 に引き継ぐ）

## 2 回目（2026-12-20。文節の切れ目と印。spec の FR-012〜FR-015、research の R7〜R13）

T014〜T030 は、1 回目（T001〜T013）のあとに足した。T003 の `BreakKind` は、T021 で `data-model.md` の BreakLevel に置き換える。

## Phase 6: Setup（モデルとライセンス）

- [X] T014 BudouX の固定の版（リリースのタグ）を決め、その版の `budoux/models/ja.json` を `assets/budoux/ja.json` に置く。版・入手先の URL・sha256 を「記録」に書く。根拠: research R7・R9、`data-model.md` の PhraseModel（版と sha256）
- [X] T015 [P] `licenses/BudouX-LICENSE.txt`（BudouX のリポジトリの LICENSE、Apache-2.0）と `licenses/KNBC-LICENSE.txt`（KNB コーパスの `README.txt` の「ライセンス」の節。著作権表示・条件・免責をそのまま）を置く。根拠: FR-014
- [X] T016 GUI で折り返す、コードに固定で書いた日本語の文を洗い出し、`src/ui/testdata/phrases_ja.txt` の 1 欄目に、印を除いた文を 1 行に 1 つ書く（ヘルプの見出しと本文・ようこその画面・データが無いときの説明・確かめの画面・書き出しの警告と失敗の文・トーストの固定の部分）。BudouX の README の日本語の例「今日は天気です。」も 1 行入れる。根拠: SC-007、`data-model.md` の「文節の区切りの一覧」
- [X] T017 T014 と同じ版の公式の BudouX（Python の `parse_boundaries`）で、T016 の文を区切り、`phrases_ja.txt` の「公式」の欄を埋める。取ってきたコードを手元で動かすので、流す前に利用者の了承を得る。了承が得られないときは research R13 の代わりの手で作り、SC-008 を満たせないことを「記録」に書いて相談する。根拠: SC-008、research R13

## Phase 7: Foundational（文節の計算と段）

- [X] T018 `tools/budoux_table.zig` に、`assets/budoux/ja.json` を読んで 13 個の表（キーの順に並べた、キーと点の組の配列）と `total_score` を Zig のファイルに書くプログラムを作り、`build.zig` で、ビルドのときに動かしてモジュール（`budoux_ja`）として `src/ui` から取り込めるようにする。表を作るプログラムはビルドする機械（host）向けにビルドする。根拠: research R9、`data-model.md` の PhraseModel（13 個の表・`total_score`）
- [X] T019 [US2] `src/ui/phrase_break.zig` に試験を先に書く: README の例が「今日は|天気です。」になること、`phrases_ja.txt` の「公式」の欄と一致すること、U+200B と U+2060 を除いて計算すること、表の数が 13 個・合わせて 1,619 項目であること。根拠: SC-008、research R7・R8
- [X] T020 [US2] `src/ui/phrase_break.zig` に、文字の間 `i` が文節の切れ目かを返す関数（前後 3 文字ずつだけを見る。印を飛ばす。書記素のまとまりの途中は切れ目にしない）と、文字列から印を除く関数を作る。T019 の試験が通る。根拠: FR-012・FR-013・FR-015、`contracts/line-break.md` の「文節の計算」
- [X] T021 [US2] `src/ui/overlay_logic.zig` に試験を先に書いてから、`BreakKind` を `data-model.md` の BreakLevel（5 つの段）に置き換え、`wrapWith` を「いちばん上の段の切れ目のうち、いちばん後ろで切る」形にする。試験は `contracts/line-break.md` の「守ること」7〜9、数字と単位（`30 fps`・`3 行`）、U+2060 の前後、U+200B の所、印が同じ所に 2 つあるとき。1 回目の試験（T002・T005・T010）は、段の名前に合わせて直す。根拠: FR-012・FR-013、research R8・R11
- [X] T022 [P] [US2] 印の幅を 0 にし、描かないようにする: `src/ui/overlay_logic.zig` の `EstimateWidth`、`src/ui/overlay_layout.zig` の `estimateTextWidth`、`src/ui/studio_overlay.zig` の `AdvanceWidth` と文字を描く所、`src/font/ttf_rasterizer.zig` の `whitespaceAdvancePx`。それぞれに、印を含む文と含まない文の幅が同じになる試験を足す。根拠: FR-013、research R10、`data-model.md` の width_of（印は 0）
- [X] T023 [US2] `src/ui/overlay_logic.zig` の乱数の試験（T005）に、印（U+200B・U+2060）と数字と単位を混ぜ、「守ること」1〜9 が成り立つことを見る。根拠: 憲章 III、plan の Constitution Check

## Phase 8: User Story 2 の仕上げ（文節の一覧と行の上限）

- [X] T024 [US2] `phrases_ja.txt` の「印のあと」の欄を、ZiVRA の計算で埋める。語の途中で切っている所（例: 「切り|替え」）は、文言に U+2060 を入れて直すか、「理由」の欄に直さない理由を書く。U+200B で切れ目を足した所も同じ欄に出る。試験で、2 つの欄が ZiVRA の計算と一致することを見る。根拠: SC-007、FR-013
- [X] T025 [US2] `src/ui/overlay_logic.zig` の SC-001 の試験（T010 の `breakViolations023`）を、段で許した位置でない所で切れた行を数える形に直し、0 行であることを見る。あわせて、折り返すすべての文（直していない文言も含む）で、吹き出し 12 行・ようこそ 4 行・バナー 4 行・警告 3 行の上限を超えて切られるようになった所が 0 か所であることを見る試験を足す。根拠: SC-001・SC-006・FR-009

## Phase 9: User Story 3（印を GUI の外に出さない）

- [X] T026 [US3] 印を入れた文言が CLI の標準出力・標準エラー、MCP の応答、ログ、ファイルに出る所を洗い出し、場所を「記録」に書く（少なくとも `src/export_config/export_config.zig` の `formatWriteFailure` を使う所）。CLI と MCP の出力を作る試験に、U+200B と U+2060 が 0 個であることを見る試験を先に足す。根拠: FR-015・SC-004、research R12
- [X] T027 [US3] T026 の場所で、`src/ui/phrase_break.zig` の印を除く関数を通す（`src/cli/commands.zig`・`src/mcp/server.zig` ほか、T026 で見つけた所）。T026 の試験が通り、FR-004 の部分を見る今の試験も通る。根拠: FR-015・FR-004

## Phase 10: User Story 1（文言の一覧）

- [X] T028 [US1] T024 で印を入れた文言を、`wording.md` に「印」の種類で足す（印は `⟨WJ⟩`・`⟨ZWSP⟩` と書く）。文言をそのまま比べる試験は、印を除いて比べる形にし、`specs/current/spec.md` の引用には印を入れない。根拠: FR-005・FR-011・SC-002、`data-model.md` の「文言の一覧」（決まりの「印」）

## Phase 11: Polish

- [X] T029 README の「同梱しているもの」に BudouX（版・入手先・`assets/budoux/ja.json` の sha256・計算を Zig に書き直したこと・ライセンス文の場所）を足す。`specs/current/spec.md` の末尾に、2 回目で変わったこと（文節の切れ目で折り返すこと、印、CLI と MCP の出力は変わらないこと）の節を足す（1 回目の節は書き換えない）。空のキャッシュで `zig build test --summary all`、5 つのクロスビルド、`tools/quint-check.sh`（PR #10 がマージ済みなら）を流し、結果と `sha256sum assets/budoux/ja.json` を「記録」に書く。根拠: FR-014・FR-011・SC-003・SC-005、quickstart の 1〜9
- [ ] T030 GUI の目で見る確かめ（quickstart の 10）を利用者に頼む。根拠: quickstart

## Dependencies

- T002 → T003 → T004・T005。T006 → T007 → T008 → T009。T010 は T003 と T008 の後。T011・T012 は最後。
- 折り返し（T002〜T005）と文言の洗い出し（T006・T007）は、並べて進められる（触るファイルが重ならない。T006 はコードを変えない）。
- 2 回目: T014 → T016 → T017 → T019。T014 → T018 → T019 → T020 → T021 → T023 → T024 → T025。T015 は T014 と並べて進められる。T022 は T020 と並べて進められる（触るファイルが重ならない。`overlay_logic.zig` の `EstimateWidth` だけは T021 の後に直す）。T026 → T027 は T020 の後。T028 は T024 の後。T029・T030 は最後。
- 並べて進める例: T015 と T018、T022 と T021（`EstimateWidth` を除く）、T026 と T024。
- 先に作るもの（MVP）: T014〜T025 で、GUI の折り返しが文節の切れ目になる（User Story 2）。T026〜T028 は、印を入れた文言を足してから要る。

## 記録

- T001（2026-12-19）: 分岐元 `4e57755` の写しを空のボリュームで流し、`46/46 steps succeeded; 886/886 tests passed`。
- T002（2026-12-19）: 足した 5 つの試験を、分岐元の写し（今の `wrapByEstimate`）に入れて流すと、行頭の禁止・行末の禁止・英数字の並び 2 件の 4 つが失敗した。上限の試験（1 文字で幅を超える・`out.len`）は、前から同じ振る舞いなので通った。作業ツリーでは 5 つとも通った。
- T006・T007（2026-12-19）: 4 つの担当に分けて洗い出し、直す案は合わせて 20 件。見直した数と、迷って直さなかったものは `wording.md` に書いた。ヘルプの本文は `specs/011-ui-redesign/contracts/help-texts.md` を元にしているので（`help_texts.zig` の冒頭のコメント）、その文書の同じ文も直した。
- T009（2026-12-19）: 置き換えのあと、試験は落ちなかった。文言を比べている試験は、同じ文字列を一緒に置き換えたため。
- T010（2026-12-19）: 試験を分岐元の写しに入れて流すと、ヘルプなどの文で、変な切れ目が 110 か所見つかった（この数は、下の例外を入れる前の数え方）。作業ツリーでは、幅 200 で「（UnknownOutputExtension）。」が行に入りきらない 1 か所が残った。これは contracts の「切ってよい所が行に無いとき」の例外なので、試験の数え方をその例外に合わせ、0 か所になった。
- T012（2026-12-19）
  - 空のボリュームで `zig build test --summary all`: `46/46 steps succeeded; 893/893 tests passed`（分岐元の 886 件に、足した試験 7 件）。`failed command` の行は分岐元と同じ 3 つで、試験が出した記録の見出し（失敗ではない）。
  - 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）: すべて終了コード 0。
  - Quint: モデルは変えていない（`git diff 4e57755 -- 'specs/*.qnt'` は空）。`tools/quint-check.sh` は PR #10 にあり、まだ master に無いので、023 のブランチでは流していない。PR #10 の確かめで、9 つのモデルは typecheck・run・到達の確認・verify がすべて通っている。
  - `wording.md` の件数（20）と、置き換えの台本が数えた文字列の件数は合う。どの案の文字列も、1 か所以上で置き換わった（見つからなかった案は 0 件）。
- 途中の誤り: 1 回目の全体の試験は 891 件だった。同じボリュームで先に流した試験の段が 1 つ cached になり、その段の試験が数に入らなかったため。数えた結果には、空のボリュームで流した上の 893 件を使う。

- T014（2026-12-20）: BudouX v0.11.0（タグのコミット `d6cba4664d1e3fff1389e4838f9a6a3ff00edacb`）の `budoux/models/ja.json` を置いた。入手先は `https://github.com/google/budoux/blob/v0.11.0/budoux/models/ja.json`。19,738 バイト、sha256 `bbfb3a6e3bcfd4e808ce6cbd65518cfa4730d398de40692e0f7057d4d01b4dc3`（main のものと同じ）。
- T015（2026-12-20）: `licenses/BudouX-LICENSE.txt` は v0.11.0 の LICENSE。`licenses/KNBC-LICENSE.txt` は、KNB コーパスの配布物の中の README.txt の「ライセンス」の節（3 条項 BSD、京都大学大学院情報学研究科黒橋研究室、2009）を、前置きの 3 行のあとにそのまま写した。配布のページにはライセンスの記述が無いため。
- T016（2026-12-20）: 文は 68 個（ヘルプの見出しと本文 60、`left_no_data_text`、`welcome_heading_text`、`welcome_note_text`、`fallback_prompt_path_missing_line`、代わりの手の確かめの理由 2 つ、WebM の警告、H.264・H.265 の警告）と、README の例「今日は天気です。」の 69 行。
- T017（2026-12-20）: 利用者の了承を得てから、v0.11.0 の Python の `parse_boundaries` を手元で流して「公式」の欄を埋めた。T020 の計算で同じ 69 行を区切った結果と比べ、69 行とも同じだった（diff が空）。
- T018〜T020（2026-12-20）: 表は 13 個で、合わせて 1,619 項目。T019 の試験 4 つは、T020 の前に 3 つが失敗し（表の数の試験は通った）、T020 のあとですべて通った。書記素のまとまりの判定のうち、結合文字（`isCombiningMark`）は Unicode のデータベースを持たないため、おおよその範囲で見ている。
- T021（2026-12-20）: 先に足した 4 つの試験（文節の切れ目・U+200B・U+2060・数字と単位）は、置き換える前の処理で 3 つが失敗した（U+200B の試験だけは前の処理でも通った）。置き換えたあと、1 回目の FR-006 の試験の 2 行目が「う、え」から「う、」に変わった。「、」の後ろが文節の切れ目（段 1）で、禁則だけを守る切れ目（段 4）より上の段のため。試験をそれに合わせた。
- T022（2026-12-20）: 先に足した 3 つの試験（見積もりの幅 2 つ、フォントの幅と描画）は、直す前にすべて失敗し、直したあと通った。`studio_overlay` の `AdvanceWidth` と描く所は、フォントの幅（`ttf_rasterizer` で 0 にした）をそのまま使うので、別に直す所は無かった。
- T023（2026-12-20）: 乱数の試験に、印 2 つ・「行」・「書き出す」・「画像の」を混ぜ、各行の切れ目より上の段の切れ目がその行の中に無いことを見る確かめを足した。2,000 回とも通った。
- T024（2026-12-20）: 公式の区切りで語の途中の切れ目は「ダーク・ライトの切り|替えに」の 1 か所だった。`help_texts.zig` の文言に U+2060 を入れ、「印のあと」の欄をそれに合わせた。ほかの 68 行の「印のあと」は「公式」と同じ。2 つの欄を ZiVRA の計算と比べる試験（SC-007）を足した。
- T025（2026-12-20）
  - SC-001 の試験は、段の無い所（段 5）で切った行を、その行に段のある切れ目があるときに数える形にした。折り返しを一時的に「幅を超えた所で切る」に壊すと、SC-001 を含む 023 の試験が 9 つ失敗し、戻すと通ることを確かめた。
  - 行の上限の試験（SC-006）を `studio_overlay.zig` に足した。吹き出しはフォントの幅で 12 行以内、ようこそは幅 200 で 4 行以内、結果の文は 4 行以内、完了の警告は 3 行以内、書き出しの画面の警告は 2 行以内（`emitWarningLines` の上限）。
  - 全体の試験で、頂点の基準の試験が 3 画面で変わった（ようこそ・ファイルを選ぶ画面・SVG の警告の完了画面）。ようこそとファイルを選ぶ画面は、左の欄の文が「ここにデー|タの」から「ここに|データの」に変わったため。警告の完了画面は、「書|き出しました」が「|書き出しました」に変わったため。文節の判定を一時的に止めた試し、分岐元・1 回目・今の 3 つの行の出力の比べで確かめた。基準の値は、前の値をコメントに残して更新した。
- T026（2026-12-20）: 印を入れた文言はヘルプの本文 1 つだけで、GUI の外（CLI の標準出力・標準エラー、MCP の応答、ログ、ファイル）には出ていない。GUI と CLI・MCP が共有する文は `formatWriteFailure` で、出る所は `src/cli/commands.zig`（書き出しの失敗の標準エラー）と `src/mcp/server.zig`（ツールの失敗の文）。`src/studio/studio_host.zig` の 2 か所（ほかの 1 か所は試験）は GUI の画面とトーストだけに出す。CLI と MCP の書き込みの失敗の試験（SC-009-6）に、出力に印が無いことの確かめを足した。共有の文にまだ印が無いので、この確かめは T027 の前から通った。
- T027（2026-12-20）: 上の 2 か所で `phrase_break.stripMarks` を通した。SC-009-6 の試験（CLI・MCP）は通り、文言をそのまま比べる今の試験も通った。
- T028（2026-12-20）: `wording.md` に 21 番として「印」の種類で足した。印を入れた文言をそのまま比べる試験は無かった。`specs/current/spec.md` にこの文言の引用は無く、`specs/011-ui-redesign/contracts/help-texts.md` の同じ文には印を入れていない。
- T022〜T028 の見直し（2026-12-20。上の T022・T024・T026 の記録を補う）
  - T024: 上の記録の「語の途中の切れ目は 1 か所」は見落としだった。公式の区切りには、ほかに「と|して」4 か所（45・54・55・57 個目の文）、「大きい|ほど」「小さい|ほど」（35・39 個目）、比較モードの名前「並べて|比較」（50 個目）があった。この 7 か所にも U+2060 を入れ、`wording.md` の 22〜28 に足した。印を入れた文言は合わせて 8 か所。
  - T022: 上の記録の「別に直す所は無かった」は、画面の側では確かめていなかった。実際のフォントで、「切り替え」と、その間に U+2060・U+200B を入れた文の、測った幅と描いた頂点の数が同じになる試験を足し、直さずに通った。
  - 数字と単位: 空白の無い「3行」の間も、段 1〜4 では切らないようにした（spec の境目の場合「数字と単位の間では切らない」）。試験は直す前に失敗し、直したあと通った。
  - T025: 頂点の基準の試験の中で、左の欄の文は幅 228 で描かれ、ようこその画面とファイルを選ぶ画面で 1 回ずつ描かれていた。幅 228 の行は、1 回目の処理で「…ここにデー|タの…」、今の処理で「…ここに|データの…」で、基準の値のコメントの引用と合う。
  - T026・T027: 印を除くのは共有の文の全体なので、書き出し先のパスに U+200B・U+2060 が入っていると、CLI と MCP の出力から除かれる（main ではそのまま出ていた）。`specs/current/spec.md` の 2 回目の節にそう書いた。共有の文にまだ印が無いので、SC-009-6 の印の確かめは直す前から通る。
- T027 の直し（2026-12-20）: 利用者の決定（案 B）で、印を除くのを、書き込みの失敗の文の決まった部分（前置き）だけにした。`export_config.formatWriteFailureText` を足し、CLI と MCP はそれを使う（GUI は今までどおり `formatWriteFailure`）。パスに U+200B と U+2060 を入れた試験で、パスの印が残り、前置きの印を除く処理が働くことを見る試験を先に足した（関数が無い間はコンパイルで失敗し、書いたあと通った）。SC-009-6 の試験（CLI・MCP）も通った。
- T029（2026-12-20、コミット `95ea776`）
  - 空のボリュームで `zig build test --summary all`: `50/50 steps succeeded; 910/910 tests passed`。1 回目の 893 件に、2 回目で足した試験 17 件（phrase_break 4、表を作るプログラム 1、overlay_logic 7、overlay_layout 1、ttf_rasterizer 1、studio_overlay 2、export_config 1）を足した数と合う。`failed command` の行は 1 回目と同じ 3 つで、試験が出した記録の見出し（失敗ではない）。
  - 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）: すべて終了コード 0。
  - `sha256sum assets/budoux/ja.json`: `bbfb3a6e3bcfd4e808ce6cbd65518cfa4730d398de40692e0f7057d4d01b4dc3`（T014 の記録と同じ）。
  - Quint: モデルは変えていない（`git diff 4e57755 -- 'specs/*.qnt'` は空）。PR #10 はまだ OPEN で `tools/quint-check.sh` が master に無いので、流していない。
