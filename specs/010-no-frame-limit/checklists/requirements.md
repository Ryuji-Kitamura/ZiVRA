# Specification Quality Checklist: 書き出しのフレーム数の上限を無くす

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-13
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

- 1 回目（clarify の前、2026-12-13）: [NEEDS CLARIFICATION] のマーカーが 3 か所に残る。問いは次の 2 つ（GUI の時系列の超過は、US1 の受け入れシナリオ 8 と FR-005 の 2 か所に同じ問いを書いた）。
  - GUI でステップ数が上限を超えたとき（US1 の受け入れシナリオ 8・FR-005）。
  - 連番PNG のファイル名の桁（Edge Cases・FR-010）。
  - このため「No [NEEDS CLARIFICATION] markers remain」と「All functional requirements have clear acceptance criteria」（FR-005・FR-010 の一部）が未チェック。ほかの 14 項目は通る。
- FR と、受け入れシナリオ・SC の対応:
  - FR-001〜FR-003: US1（シナリオ 1〜4）・US3、SC-010-1・SC-010-2
  - FR-004: US1（シナリオ 5・6）、SC-010-1
  - FR-005: US1（シナリオ 7・8）、SC-010-1
  - FR-006〜FR-009: US2、SC-010-3〜SC-010-6
  - FR-010: US1・Edge Cases、SC-010-4・SC-010-7
- 「No implementation details」: `validateConfig`・`acTL`・`frames_written`・CLI のフラグ・MCP の項目名とスキーマ・ファイル:行が出てくる。フラグ・項目名・出力の行は利用者から見える振る舞い（p3 は CLI と MCP が利用者の入口）で、008・009 の spec と同じ書き方。`validateConfig` と「名前の付いた定数 1 つ」は、利用者がはっきり決めた作りなので、要件（FR-002）に入れた。ファイル:行は「調べたこと」と Assumptions の根拠に限った。
- 「Success criteria are measurable」: メモリは「N と 4N 以上のフレームで最大メモリの差が GIF・連番PNG と同じ程度（例 10MB 以内）」とし、今の値（APNG 200・1,600 フレームで 227MB・256MB）を添えた。72,000 フレームそのものは 1 形式約 50 分かかる見込みのため、SC-010-4 で一度きりの長い試験とした。
- 2 回目（clarify の後、2026-12-14）: 利用者の決定で、上限を 72,000 に上げる案から、上限を無くす案に変わった。フォルダを `specs/010-frame-limit-72000/` から `specs/010-no-frame-limit/` に移した。spec の [NEEDS CLARIFICATION] は 0 か所（GUI の時系列の超過は上限が無くなって問いが消え、連番PNG の名前の桁は案 C に決まった）。16 項目すべてが通る。
  - FR の番号: FR-001・FR-003〜FR-005 は書き直し、FR-002 は「1 つの定数」から「黙って丸めない」に変え、FR-011（APNG の形式の決まり）を足した。FR-006〜FR-010 は番号を変えていない（FR-010 に名前の桁を入れた）。上限を 1 か所で変える User Story 3 は消し、連番PNG の名前の User Story 3 に置き換えた。
  - FR と、受け入れシナリオ・SC の対応:
    - FR-001〜FR-005: US1（シナリオ 1〜8）、SC-010-1・SC-010-2
    - FR-006〜FR-009: US2、SC-010-3〜SC-010-6
    - FR-010: US3・Edge Cases、SC-010-4・SC-010-7・SC-010-9
    - FR-011: Edge Cases、SC-010-8
- 3 回目（2026-12-14、決定 3 の変更と、名前を作る関数の追加の後）: 連番PNG の名前の桁を「全体のフレーム数の桁数に合わせ、最小 4 桁」に変え（FR-010）、名前を作る公開の関数を 1 つにする FR-012 を足した。US3 に 100,000 枚のシナリオを足した。[NEEDS CLARIFICATION] は 0 か所のまま。16 項目すべてが通る。
  - FR-012: US3、SC-010-7
- 4 回目（2026-12-14、MCP の既定と、足した要件の確認の後）: MCP で時系列の `frames` を省いたときを、`60` から全ステップに変えた（FR-003。009/contracts 1.4 の 46 行目を 010 で置き換える）。FR-002 の例外と、Assumptions の「60 のまま」を消した。FR-007 の一文と FR-011 は、利用者の確認で残した。[NEEDS CLARIFICATION] は 0 か所のまま。16 項目すべてが通る。
  - FR-003: US1（シナリオ 4・5・8）、SC-010-1
