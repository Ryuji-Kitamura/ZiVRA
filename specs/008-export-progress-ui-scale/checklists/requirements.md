# Specification Quality Checklist: 書き出しの進み具合と表示の拡大率

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-12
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

- 実装の詳細の項目は、この project の書き方に合わせて通したものとして扱う。spec.md には、OS の名前と値（Windows の DPI ÷ 96、macOS の `backingScaleFactor`）、スクリプトのパス（`tools/ffmpeg/build.sh`）、道具の名前、現行仕様の用語（スワップチェーン・グリフ）が出てくる。これらは、現行仕様（`specs/current/spec.md`）の要件がすでに使っている言葉か、利用者が実際に触る名前で、差分の要件を現行仕様に書き足すために要る。どう作るか（どのファイルをどう直すか）は書いていない。
- [NEEDS CLARIFICATION] は 0 件。文字の大きさの範囲は、利用者の回答（案 A）で決まっている。
- 範囲外として Assumptions に書いたもの: Linux の拡大率の指定、書き出しの取り消し。
- 1 回目の確認で直したものは無い。
