# Quickstart: 018 時刻とレイヤーの扱い

**Date**: 2026-12-20 | **Spec**: [spec.md](./spec.md) | **Plan**: [plan.md](./plan.md)

## 1. Quint 形式検証（新規 `time_sync.qnt` ＋ 既存 9 モデル回帰確認）

```bash
quint run --invariant=allInvariants --max-samples=2000 specs/018-time-and-layers/time_sync.qnt
quint verify --invariant=allInvariants --max-steps=8 specs/018-time-and-layers/time_sync.qnt
```

既存の 9 モデル（`specs/001`〜`specs/015` の `.qnt`）が無変更で通ることも確認する（`git diff --name-only specs/` で既存 `.qnt` が含まれないこと）。

## 2. 単体・統合テスト（`018` フィルタおよび全体）

```bash
# 018 の新規テスト群のみ高速確認
zig build test -Dtest-filter="018" --summary all

# 全モジュールのテスト（llvmpipe + VK_LAYER_KHRONOS_validation + spirv-val）
zig build test --summary all
```

## 3. 5 ターゲットクロスビルド（憲章 VI 完了ゲート）

```bash
zig build -Dtarget=x86_64-linux
zig build -Dtarget=aarch64-linux
zig build -Dtarget=x86_64-windows
zig build -Dtarget=aarch64-macos
zig build -Dtarget=x86_64-macos
```

## 4. CLI 動作確認例

```bash
# 1. 時刻非丸め出力の確認
zig build run -- inspect path/to/dataset.vtu --all-steps --json

# 2. 複数レイヤーの時刻値同期＆全レイヤー時刻軸適用の書き出し
zig build run -- export run_fine.pvd --layer run_coarse.pvd \
  --layout side-by-side --time-var timestep --time-sync time \
  --layer-offset 1:0,1.5,0 -o /tmp/compare_time_sync.mp4
```
