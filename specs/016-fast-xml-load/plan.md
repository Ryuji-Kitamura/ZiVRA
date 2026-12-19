# Implementation Plan: 016 XML 形式の読み込みを速くする

**Branch**: `016-fast-xml-load` | **Date**: 2026-12-19 | **Spec**: [spec.md](spec.md)

## 変更ファイル

- `src/parse/vtu_xml.zig`
  - `XmlParseOptions` / `parseVtkXmlWithOptions` 追加
  - `VtuDocument.max_threads: u32 = 1` 追加
  - `PayloadSlice` / `decodeBinaryPayloadSlice` 追加（`appended raw` 非圧縮のゼロコピー借用）
  - `DecompRangeCtx` と `decodeCompressedBlocks` の並列展開パス追加（`zlib` / `lz4`、各スレッド独立の `window_buf`、join 後に先頭エラーを返却）
  - `scanVtkXmlTime` 追加
  - 単体テスト 2 件追加
- `src/mesh/dataset_sequence.zig`
  - `scanTimeSources` の `.vtu_xml` 分岐を `peekVtkXmlTime` → `scanVtkXmlTime` に変更
  - `parseByFormatWithOptions` で `vtu_xml.parseVtkXmlWithOptions` に `max_threads` を配線
- `src/bench/playback_bench.zig`
  - `--suite=xml` ベンチマーク追加
- `specs/backlog.md`
  - 実施済み項目に `（016 で実施、2026-12-19）` 等を追記（既存行の削除なし）

## 憲章・安全性確認

- 外部依存追加なし（Zig 標準ライブラリのみ）。
- 並列展開は `decodeCompressedBlocks` 内で完結（全 worker を `join` した後に戻るため共有状態・ダングリングポインタなし）。
- `VtuDocument.max_threads` は解析ごとのローカル構造体に保持し、グローバル可変状態を持たない。
- `-Dsanitize-thread=true` で `016` フィルタ付きテストを実行してデータ競合 0 件を確認する。
- 既存の `parseVtkXml` / `parseVtuXml` シグネチャおよび振る舞いは維持する。
