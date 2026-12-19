# Quickstart: 再生高速化の検証手順（`015-fast-playback`）

docker 環境は `zvr-dev`（4.5GiB 上限想定、Zig 0.17.1・lavapipe/llvmpipe・`VK_LAYER_KHRONOS_validation`・`quint`）で動かす。生成データは `.gitignore` 済みの `tmp/bench015/` にのみ出力される。

---

## 段 1 の検証（計測・安全網・解析と局所処理の高速化）

1. **ベースラインと改善後のベンチマーク計測（FR-001・SC-001・SC-002）**
   ```bash
   zig build bench -Doptimize=ReleaseFast
   zig build bench -Doptimize=ReleaseFast -- --threads=1
   zig build bench -Doptimize=ReleaseFast -- --threads=8
   ```
   - 初回実行で `tmp/bench015/base.vtk`（約 496MB、1,600 万点・1,500 万三角形の legacy BINARY `POLYDATA`）と複数ステップ小規模列が生成される。
   - ウォームアップ後の 7 回測定の中央値で、`parse` が変更前の **1/2 以下**（1 スレッド参考目標 360ms 以下、8 スレッドでさらなる短縮）になっていること、および `normals` で二重三角形化分の時間が消えていることを確かめる。
   - `git status -s` に `tmp/` が出ないことを確かめる。

2. **参照実装との乱数等価性テストとファジング（FR-002・FR-003・FR-005・SC-003）**
   ```bash
   zig build test -Dtest-filter="vtk_legacy" --summary all
   zig build test -Dtest-filter="computeVertexNormals" --summary all
   ```
   - 三角形のみ、平均 4 ワードの混在ポリゴン、一般混在、`POINT_DATA` NaN（`InvalidNumber`）、`CELL_DATA` BINARY NaN（許容）、範囲外添字、途中切れ、複数スレッド指定での結果・エラー種別一致と、法線のバイト単位一致を確かめる。

---

## 段 2 の検証（スレッド・メモリ・LRU キャッシュ・GPU 転送・先読み）

3. **Quint 形式検証（FR-007・SC-004）**
   ```bash
   quint run --invariant=allInvariants --max-samples=2000 specs/015-fast-playback/fast_playback.qnt
   quint verify --invariant=allInvariants specs/015-fast-playback/fast_playback.qnt
   # 既存の 8 モデルもそのまま通ることを確かめる
   for q in specs/001-mvp/streaming.qnt \
            specs/002-viewer-studio/playback.qnt \
            specs/003-cross-platform/ui_viewport.qnt \
            specs/005-simulation-comparison/layer_sync.qnt \
            specs/008-export-progress-ui-scale/export_progress.qnt \
            specs/011-ui-redesign/ui_shell.qnt \
            specs/012-bugfix-and-reload/reload.qnt \
            specs/013-panel-and-preferences/ui_shell.qnt; do
     quint run --invariant=allInvariants --max-samples=500 "$q"
   done
   ```
   - `fast_playback.qnt` の witness（鍵外解析中の `reload` / レイヤー削除で古い結果がキャッシュにも画面にも入らず破棄される道、LRU ヒットで再解析を飛ばす道、シークで先読みが破棄される道）が到達可能であることも確かめる。

4. **ThreadSanitizer と並行ストレステスト（FR-008・FR-009・SC-004）**
   ```bash
   zig build test -Dsanitize-thread=true -Dtest-filter="concurrent" --summary all
   ```
   - Vulkan 非ロードのヘッドレス並行負荷テスト（`StudioLoader` + `PlaybackController` + `StepLruCache` に対する再生・シーク・レイヤー追加/削除・`reload` 同時実行）でデータ競合 0 件・use-after-free 0 件を確かめる。
   - 続けて Vulkan 込みの `studio` テストでも `-Dsanitize-thread=true` の動作可否を確認し、結果を `tasks.md` に記録する。

5. **共有メッシュ・LRU キャッシュ・鍵待ち時間・GPU 転送の検証（FR-010〜FR-013・SC-006）**
   ```bash
   zig build test --summary all
   zig build bench -Doptimize=ReleaseFast -- --suite=playback
   ```
   - 全単体・統合テストが通り、`validation_errors == 0` であること。
   - 断面オフ再生で `cloneSoaMesh` 全コピーが **0 回** であること。
   - キャッシュ上限（既定 `2.0 GiB`）に収まる時系列データの 2 周目ループ再生で `parse_count` の増分が **0 回** であること。
   - 単一ステップが上限を超える設定（テストで小さい `lru_budget_bytes` を注入）でも現在ステップの表示が成功し、上限超過保持が起きないこと。
   - 500MB ステップ解析中の UI スレッド側 `StudioLoader.mutex` 最大待ち時間が **50ms 以下** であること。
   - 先読み有効/無効の比較値を測定し、既定値の根拠を `tasks.md` に記録する。

6. **5 ターゲットのクロスビルドと台帳確認（SC-005・FR-014）**
   ```bash
   for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do
     zig build -Dtarget="$t"
   done
   ```
   - 5 ターゲットすべて成功すること。
   - CLI（`zvr inspect` / `zvr export`）と MCP（`zvr mcp` スナップショット/書き出し）の既存テストがすべて緑であること。
   - `specs/current/spec.md` への影響確認と `specs/backlog.md` への `015` 実施日追記が終わっていること。
