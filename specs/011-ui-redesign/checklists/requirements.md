# Specification Quality Checklist: 画面の配置の作り替えと「?」の説明（011-ui-redesign）

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-14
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

- [NEEDS CLARIFICATION] は 0 個。specify で残した 3 つ（パネルの並べ方・メニューの帯・グリッド床と境界ボックス）と、そこから出た 2 つ（グリッド床と境界ボックスの既定・GUI の書き出しでの決め方）を、2026-12-14 の clarify で利用者が答えた。既定値で置いていた 5 つ（「?」の出し方・macOS のキー・3D 表示の下限・書き出しの大きさの名前・パネルを別々に閉じるか）も、同じ日に利用者が答えた。答えは spec.md の Clarifications にある。
- 「実装の詳細を書かない」について: 要件（FR・SC）には、言語・部品の名前を書いていない。「調べたこと」と「現行仕様との差分」の節には、今のコードの場所と行番号を書いている。これは 010 と同じく、今の振る舞いの根拠と、main から変わる試験の場所を示すためで、作り方の指定ではない。状態の帯の「Vulkan」と GPU の名前、MCP のツール名（FR-014 の指定の場所）は、利用者に見える文字と入口としての要件。
- 「?」の文面そのもの、CLI の引数の名前、MCP のどの引数でオン・オフを指定するかは、plan で決める（Assumptions と FR-014）。
- 2026-12-14 の clarify の後の検証で、16 項目すべてが通った。
- 2026-12-14 の plan の問いへの利用者の答え（Clarifications の後ろの 8 つ）を入れた後の検証: 15 項目が通り、「No [NEEDS CLARIFICATION] markers remain」だけが通らない（上の「0 個」は clarify の時点のこと）。[NEEDS CLARIFICATION] を 2 つ置いた。FR-001（右のパネルの下になる 3D の扱い。plan の問いの Q7）と FR-031（タブと UI-024 の食い違い。Q10）。答えが出たら外す。CLI の引数の名前と MCP の指定は plan で決めて、FR-014 に書いた。「?」の文面は plan の `contracts/help-texts.md`。
- 2026-12-14 の Q7・Q9・Q10 の答えを入れた後の検証: FR-001（Q7）と FR-031（Q10）の [NEEDS CLARIFICATION] を外した。FR-001 に、並べて比較の 2 ペインの縦長の扱い（plan の問いの Q8。利用者が今の p3 で様子を見てから決める）の [NEEDS CLARIFICATION] が 1 つ残るので、「No [NEEDS CLARIFICATION] markers remain」は通らないまま（15/16）。
- 2026-12-14 の Q8 の答え（案 C）を入れた後の検証: FR-001 の [NEEDS CLARIFICATION] を外し、FR-032・SC-011-12 を足した。[NEEDS CLARIFICATION] は 0 個で、16 項目すべてが通る（16/16）。
- 2026-12-14 の続けての答え（GUI の書き出しの距離は案 A、今のタブを押し直したときは形式を変えない）を入れた後の検証: [NEEDS CLARIFICATION] は 0 個で、16 項目すべてが通る（16/16）。
- 2026-12-14 の MCP の zoom の答え（011 の中で直す）を入れた後の検証: FR-033・SC-011-13 を足した。[NEEDS CLARIFICATION] は 0 個で、16 項目すべてが通る（16/16）。
- 2026-12-14 の analyze の後の答え（終了のキー・書き出しの最中の終了・`p3 view --headless`）を入れた後の検証: [NEEDS CLARIFICATION] は 0 個で、16 項目すべてが通る（16/16）。
- 2026-12-14（Quint の報告・M3）: data-model 6.2 に、文字を打っている間の Esc・モーダルの中で説明書きの外を押す・説明書きを出したモーダルでスクリムを押す（利用者の答え: 説明書きだけを消し、書き出しの画面は閉じない）・`picker_over` の行を足した（全 11 行）。5.2 に `hover` を消す 3 つの時を足した。spec は Clarifications 1 つと FR-028 の下の 3 項目、FR-013 の 1 文。説明書きは 011 で新しく入るので、main から変わる振る舞いは無い（差分は足さない）。Quint の手数（W5 は 6 手、モデルを変えたら 10 手）と witness 15 本を plan・quickstart 3 節に書いた。16/16 のまま。
