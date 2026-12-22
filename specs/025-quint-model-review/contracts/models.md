# Contract: 新しいモデルと quint-check の決まり

新しい 2 つのモデルを `tools/quint-check.sh` で確かめるための形。台本の動きは 024 の `specs/024-spec-fixes-quint-check/contracts/quint-check.md` のとおりで、変えない。

## モデルのファイル

- `specs/025-quint-model-review/playback_reload.qnt`（module は `playback_reload`）
- `specs/025-quint-model-review/export_fallback.qnt`（module は `export_fallback`）

## モデルの中の名前（台本が探す形）

- `val allInvariants`: data-model.md の 1.4 と 2.3 の不変条件を、すべて `and` でつないだもの。
- `val witness…`: 行の頭（空白のあと）に `val witness` で始まる名前で書く。どれも「その状態には届かない」と書き、`quint run` で違反（届いた）になることを確かめる。
- `val knownViolation…`: 今のコードで破れると分かった不変条件（data-model.md 1.4 の注）。`allInvariants` に入れない。台本はこの名前を流さないので、実装で `quint run --invariant=<名前>` を流して違反の流れを記録する。
- 不変条件と witness の名前は、data-model.md の名前を使う。変えたら tasks.md の記録に書く。

## 台本の確かめの数（`args_for`）

- `specs/025-*` の行を足す。2 つのモデルで数が違うときは、ファイルごとの行にする（例: `specs/025-*/playback_reload.qnt`）。
- `run_args`・`witness_args`・`verify_steps` は、実装で、すべての witness に届く数と、手元で流せる時間から決め、tasks.md の記録に書く。
- ほかのモデルの行は変えない。

## 冒頭のコメント

- 新しいモデル: 何を表すか、対応するコードの場所と行（`993da9a` の時点）、大きさを小さい数に置き換えたこと（research.md R3）と、それで確かめられないこと、もとにしたモデル（015・008）と変えた所。
- 既存のモデル: data-model.md の 3 節の表のとおり、今の基準か、後継のモデルと違う点を、冒頭の説明の後ろに足す。
