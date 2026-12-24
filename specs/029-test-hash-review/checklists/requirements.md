# Specification Quality Checklist: 固定のハッシュ値で比べる試験と古くなった名前・コメントを見直し、足りない試験を足して、見つかった不具合を直す

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-23
**Feature**: [spec.md](../spec.md)

## Content Quality

- [X] No implementation details (languages, frameworks, APIs)
- [X] Focused on user value and business needs
- [X] Written for non-technical stakeholders
- [X] All mandatory sections completed

## Requirement Completeness

- [X] No [NEEDS CLARIFICATION] markers remain
- [X] Requirements are testable and unambiguous
- [X] Success criteria are measurable
- [X] Success criteria are technology-agnostic (no implementation details)
- [X] All acceptance scenarios are defined
- [X] Edge cases are identified
- [X] Scope is clearly bounded
- [X] Dependencies and assumptions identified

## Feature Readiness

- [X] All functional requirements have clear acceptance criteria
- [X] User scenarios cover primary flows
- [X] Feature meets measurable outcomes defined in Success Criteria
- [X] No implementation details leak into specification

## Notes

- 試験そのものを直す feature なので、利用者は「コードを直す人」で、「調べたこと」に試験の名前と行を書いている（024〜028 と同じ形）。要件は、試験が何に気づき、何を示すかを決め、直し方は plan に任せている。
- [NEEDS CLARIFICATION] は残っていない。範囲は 2026-12-23 と 2026-12-24 に利用者が決めた（spec の Clarified）。
- 2026-12-23 に別の担当が査読した。指摘のうち、対象と段階（FR-006）、7 本の試験の扱い（FR-005・FR-009・FR-012）、全文の比較（FR-001）、変えてよい範囲（FR-011）、固定値のコメントの漏れ（調べたことの 5）を spec に入れた。
- 2026-12-23 に、#18 を足した分も同じ担当が査読した。指摘のうち、読み直しの前後で描かれるもの（US5 の 3）、断面で見るもの（US5 の 5）、比べる相手と HUD（FR-016）、途中のシークの起こし方（FR-014）、回数の数え方（SC-010）、差分の仕分け（FR-011・SC-006）、#18 で終わらないもの（Assumptions）を spec に入れた。
- 2026-12-24 に、不具合 3 つの直し（US7〜US9、FR-022〜FR-024、SC-012〜SC-014）を足した。足した分のうち US7・US8 は、別の担当が査読した。指摘 11 件（入口ごとの違い、試験に使うデータの形、値の誤り、MCP の応答の時刻、今の仕様への反映、画素の数え方、枠の幅など）を、どれも確かめて spec に入れた。US9 も同じ担当が査読し、指摘 5 件（入口の名前、点だけのデータ、比べる相手、数える位置、読み込みに失敗したとき）を、確かめて spec に入れた。
- 2026-12-24 の時点で、調べたことの 8 のうち 2 つ（断面の色、レガシー VTK の `float` の時刻）は、029 で直すかの答え待ち。今の要件には入れていない。直すと決まったら、要件と受け入れ条件を足す（`handoff.md` の 3）。
- Items marked incomplete require spec updates before `/speckit-clarify` or `/speckit-plan`
