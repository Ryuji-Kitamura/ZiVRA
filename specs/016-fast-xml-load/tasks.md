# Tasks: 016 XML 形式の読み込みを速くする

## タスク一覧

- [x] T001 ブランチ `016-fast-xml-load` を作成し、既存コード（`vtkLZ4DataCompressor` / `appended_raw` / `.pvd` `pvd_timestep`）の対応状況を確認する（FR-001）
- [x] T002 `src/bench/playback_bench.zig` に `--suite=xml` を追加し、ベースライン（`threads=1`）を計測する（FR-001）
- [x] T003 `src/parse/vtu_xml.zig` に `scanVtkXmlTime` を追加し、`src/mesh/dataset_sequence.zig` の `scanTimeSources` を `peekVtkXmlTime` → `scanVtkXmlTime` に切り替える（FR-004）
- [x] T004 `src/parse/vtu_xml.zig` に `PayloadSlice` / `decodeBinaryPayloadSlice` を追加し、`appended raw` 非圧縮ペイロードをゼロコピー借用にする（FR-002）
- [x] T005 `src/parse/vtu_xml.zig` に `XmlParseOptions` / `parseVtkXmlWithOptions` と `decodeCompressedBlocks` の `zlib`/`lz4` 並列展開パスを追加し、`dataset_sequence.zig` の `parseByFormatWithOptions` から `max_threads` を配線する（FR-003、FR-005）
- [x] T006 `src/parse/vtu_xml.zig` に単体テスト 3 件（`scanVtkXmlTime` 後方 `<FieldData>`、`parseVtkXmlWithOptions` 並列 LZ4 等価性、並列 `zlib` 等価性＋破損ブロック／途中切断エラー処理）を追加して通す（SC-004）
- [x] T007 改善後ベンチマーク（`--suite=xml`、`threads=1` / `8`）、全ユニットテスト（`zig build test --summary all`）、5 ターゲットクロスビルドを実行して記録する（SC-001〜SC-004）
- [x] T008 `zig build test -Dsanitize-thread=true -Dtest-filter="016" --summary all` で並列展開のデータ競合 0 件を確認し、結果を「実測記録」に追記する（SC-003）
- [x] T009 `specs/backlog.md` および `specs/016-fast-xml-load/`（`spec.md` / `plan.md` / `tasks.md` / `checklists/requirements.md`）を整備する

## 実測記録

- **環境**: ホスト実行（Zig `0.17.1`、`ReleaseFast`）
- **ベースライン**（`grid=1000x1000` / 1,000,000 点、`raw_bytes=49,932,929`、`lz4_bytes=39,218,456`、`iters=5`、`--threads=1`）
  - `xml_raw`: median **145.08 ms** (min=139.28, max=155.12)
  - `xml_lz4`: median **208.54 ms** (min=203.09, max=223.31)
  - `scan_4steps`: **133.73 ms**
- **改善後**（`xml_zlib` 追加後の同一条件計測、`zlib_bytes=16,652,425`）
  - `--threads=1`:
    - `xml_raw`: median **130.62 ms** (min=106.34, max=143.97)
    - `xml_zlib`: median **478.99 ms** (min=431.99, max=604.12)
    - `xml_lz4`: median **168.29 ms** (min=163.08, max=207.29)
    - `scan_4steps`: **0.17 ms**（ベースライン 133.73 ms 比 **約 787 倍**、SC-001 の 1/10 以下を大幅達成）
  - `--threads=8`:
    - `xml_raw`: median **154.50 ms** (min=149.74, max=159.94)
    - `xml_zlib`: median **316.93 ms** (min=307.72, max=323.96)（1 スレッド比 **-162.06 ms / 1.51 倍**）
    - `xml_lz4`: median **195.27 ms** (min=188.13, max=198.71)（初回計測では 171.50 ms。LZ4 単体展開が高速なため、50MB 級ではスレッド起動・ページフォールトの揺らぎと拮抗する一方、`zlib` では大幅短縮）
    - `scan_4steps`: **0.25 ms**
- **テスト・クロスビルド**
  - `zig build test -Dsanitize-thread=true -Dtest-filter="016:" --summary all`: **`46/46 steps succeeded; 6/6 tests passed`**（`parse` 3/3 pass, `MaxRSS: 52M`、データ競合 0・リーク 0）
  - `zig build test --summary all`: 全件通過（`parse` 61/61、`mesh` 71/71、`render` 41/41、`ui` 241/241、`mcp` 88/88、`media` 40/40、`studio` 123/123、`cli` 34/34）
  - 5 ターゲットクロスビルド（`x86_64-linux` / `aarch64-linux` / `x86_64-windows` / `aarch64-macos` / `x86_64-macos`）: **全 5 ターゲット成功**
