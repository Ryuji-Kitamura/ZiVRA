# Specification Quality Checklist: GUI の書き出しの設定と書き出しの扱いのそろえ

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-13
**Updated**: 2026-12-13（Clarifications の 7 つの答えを反映した後と、plan の段階の 4 つの決定（配置・SC-009-3 の最小の窓・`out_dir_frames` の試験・`x11.py`）を反映した後に付け直した）
**Feature**: [spec.md](../spec.md)

## Content Quality

- [x] No implementation details (languages, frameworks, APIs)
- [x] Focused on user value and business needs
- [x] Written for non-technical stakeholders
- [x] All mandatory sections completed

## Requirement Completeness

- [x] No [NEEDS CLARIFICATION] markers remain
- [x] Requirements are testable and unambiguous
- [x] Success criteria are measurable
- [x] Success criteria are technology-agnostic (no implementation details)
- [x] All acceptance scenarios are defined
- [x] Edge cases are identified
- [x] Scope is clearly bounded
- [x] Dependencies and assumptions identified

## Feature Readiness

- [x] All functional requirements have clear acceptance criteria
- [x] User scenarios cover primary flows
- [x] Feature meets measurable outcomes defined in Success Criteria
- [x] No implementation details leak into specification

## Notes

- 1 回目（clarify の前）は、[NEEDS CLARIFICATION] の 3 件のために 3 項目が未チェックだった。Clarifications（Session 2026-12-13）の 7 つの答えを FR・SC・受け入れシナリオ・Edge Cases・差分の節に入れ、マーカーは 0 件になった。
- FR と、受け入れシナリオ・SC の対応:
  - FR-001〜FR-005: US1、SC-009-1〜SC-009-4
  - FR-006〜FR-008: US2、SC-009-5
  - FR-009・FR-010: US3、SC-009-6・SC-009-7
  - FR-011: US4、SC-009-8
  - FR-012〜FR-016: US5、SC-009-9〜SC-009-12
  - 変えないもの: SC-009-13
- 「Requirements are testable and unambiguous」: 利用者の「使いやすくて見やすい UI」は、FR-003 のラベル・選択状態・範囲の表示・重ならないことと、SC-009-3（オフスクリーンの描画で確かめる 4 項目）・SC-009-4（クリック 2 回）に置き換えて、試験できる形にした。よく使う大きさの並びと数は利用者の答えのとおり plan で決めるもので、FR-001 は「3 つ以上、範囲の中」とだけ決めている。
- 「No implementation details」: Zig のエラー名・スワップチェーン・ffprobe・llvmpipe・CLI のフラグと MCP の項目名が出てくるが、どれも外から見える振る舞い（エラーの文字列・コマンドの引数・確かめ方）を指すもので、008 の spec と同じ書き方。p3 は CLI と MCP が利用者の入口のため、フラグと項目名は要件の一部として扱った。
- 2 回目の付け直し（plan の段階の決定の反映）: SC-009-3 の窓を「論理の窓の大きさ 1280x720 と 800x600」にし、測れる形のまま。Assumptions の `out_dir_frames` の試験は「残す」にそろえ、FR-014 の確かめ方（別の試験）と矛盾しない。16 項目はすべて通る。
- 3 回目の付け直し（analyze の段階の決定の反映、2026-12-13）: FR-014 に MCP `p3_export_media` の `output_path` を足し、SC-009-9・FR-013 と食い違わない。SC-009-3 の論理の窓に 960x540 を足し、測れる形のまま（収め方は plan で決める見た目の話で、要件は FR-003 の今の文面）。EXP-019 の出典を「動きの 3 つの種類」に直した。Clarifications に analyze の段階の 4 つを足し、[NEEDS CLARIFICATION] は 0 件のまま。16 項目はすべて通る。
- 4 回目の付け直し（I3 の決定の反映、2026-12-13）: Clarifications に「低い窓だけ詰めた形にする（案 B）」を足した。FR・SC の文面は変えていない（収め方は plan・contracts の見た目の話）。16 項目はすべて通る。
- 5 回目の付け直し（再 analyze の N1 の反映、2026-12-13）: FR-003 に下限（窓の中の論理の高さ 528）を足し、SC-009-3 の窓を「窓の中の論理の大きさ」と明記した。下限の理由と未確認の見積もりは Assumptions。測れる形のままで、16 項目はすべて通る。
