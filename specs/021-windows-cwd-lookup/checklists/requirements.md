# Specification Quality Checklist: Windows で、作業フォルダに置かれたプログラムを動かさない

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-19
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

- 「調べたこと」の節と FR・SC には、ファイルの名前と `vulkan-1.dll`・`powershell.exe` のような名前が出てくる。このリポジトリの spec は、014 と同じく調べた場所を書く決まりで書いているため、実装の詳細の項目は合格とした。どの Windows の API で実現するかは plan で決める。
- 2026-12-19 に、別のエージェント（Fable）が spec を見直した。指摘をコードで確かめ、次のように反映した。
  - 誤り: 既定の値の数（6 か所 → 5 か所と `ffmpeg_job.zig:75`）、PowerShell に進む条件、`powershell.exe` の場所、候補が 0 件のときの扱い、失敗の文が今と変わること、PATH の `.cmd`・`.bat` などが拾われなくなること。
  - あいまいな所と直し方は、利用者が決めた（spec の Clarifications）。
  - US2・US3 の成功の基準（SC-004・SC-008）と、FR-009 の直す文書を足した。
- SC-008 は Windows の実機が要り、利用者が確かめる。手元で確かめられるのは SC-001〜SC-007。
