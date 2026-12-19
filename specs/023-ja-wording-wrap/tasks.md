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
- [ ] T013 GUI の目で見る確かめ（quickstart の 7）は利用者に頼む。根拠: quickstart

## Dependencies

- T002 → T003 → T004・T005。T006 → T007 → T008 → T009。T010 は T003 と T008 の後。T011・T012 は最後。
- 折り返し（T002〜T005）と文言の洗い出し（T006・T007）は、並べて進められる（触るファイルが重ならない。T006 はコードを変えない）。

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

