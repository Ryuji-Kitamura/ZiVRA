#!/usr/bin/env bash
# Checks the Quint models under specs/ with the arguments recorded in each
# feature's quickstart.md / tasks.md.
#
#   tools/quint-check.sh [--verify] [--steps N] [model.qnt ...]
#
# For each model (all of them when none is given):
#   1. quint typecheck
#   2. quint run --invariant=allInvariants          -> [ok] expected
#   3. quint run --invariant=<witness...> (each)    -> [violation] expected
#      (a witness says "this state is never reached"; a violation shows the
#      model does reach it)
#   4. quint test, only for a model that has `run` definitions (fixed
#      sequences of actions)                         -> every test passes
#   5. with --verify: quint verify --invariant=allInvariants (Apalache, needs
#      Java and a network on the first run; 011/013 take a few minutes).
#      The steps are the ones recorded for repeated runs; after changing a
#      model, pass the larger count its feature records (011: 10, 012: 20)
#      with --steps N, which applies to every model given.
#
# Run it where quint is on PATH, such as the zvr-dev image. The models are
# copied to a temporary folder, because verify writes _apalache-out next to them.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
verify=0
steps=""
models=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --verify) verify=1 ;;
    --steps) steps="${2:?--steps needs a number}"; shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) models+=("$1") ;;
  esac
  shift
done
case "$steps" in ''|*[!0-9]*) [ -z "$steps" ] || { echo "--steps needs a number" >&2; exit 2; } ;; esac
if [ "${#models[@]}" -eq 0 ]; then
  # A failure inside < <(...) is not seen by set -e, so take the list first.
  # In a worktree mounted without its main repository, git ls-files fails.
  if ! list="$(cd "$root" && git ls-files 'specs/*.qnt')"; then
    echo "quint-check: could not list the models with git ls-files; pass the model files as arguments" >&2
    exit 2
  fi
  [ -z "$list" ] || mapfile -t models <<<"$list"
fi
# Never report "all passed" without checking a model.
if [ "${#models[@]}" -eq 0 ]; then
  echo "quint-check: no models to check" >&2
  exit 2
fi

# run_args / verify_steps / witness_args per model, from the feature records.
args_for() {
  case "$1" in
    specs/008-*) run_args="--max-samples=100000 --max-steps=40"; verify_steps=20; witness_args="--max-samples=200000 --max-steps=40" ;;
    specs/011-*|specs/013-*) run_args="--max-samples=100000 --max-steps=40"; verify_steps=6; witness_args="--max-samples=20000 --max-steps=30" ;;
    specs/012-*) run_args="--max-samples=100000 --max-steps=30"; verify_steps=12; witness_args="--max-samples=20000 --max-steps=30" ;;
    specs/015-*) run_args="--max-samples=2000"; verify_steps=8; witness_args="--max-samples=20000 --max-steps=30" ;;
    specs/025-*/playback_reload.qnt) run_args="--max-samples=20000 --max-steps=30"; verify_steps=5; witness_args="--max-samples=200000 --max-steps=30" ;;
    specs/025-*/export_fallback.qnt) run_args="--max-samples=100000 --max-steps=40"; verify_steps=10; witness_args="--max-samples=1000000 --max-steps=40" ;;
    *) run_args="--max-samples=1000"; verify_steps=10; witness_args="--max-samples=20000 --max-steps=30" ;;
  esac
}

work="$(mktemp -d)"
trap 'rm -rf -- "${work:?}"' EXIT
failed=0
note() { printf '%-60s %s\n' "$1" "$2"; }

for m in "${models[@]}"; do
  # A path that exists as given (such as a copy outside the repository) is
  # used as it is; otherwise it is taken from the repository root.
  if [ -f "$m" ]; then src="$(cd "$(dirname "$m")" && pwd)/$(basename "$m")"; else src="$root/$m"; fi
  rel="${src#"$root"/}"
  [ -f "$src" ] || { note "$rel" "FAIL (no such file)"; failed=1; continue; }
  args_for "$rel"
  [ -z "$steps" ] || verify_steps="$steps"
  dir="$work/$(dirname "${rel#/}")"
  mkdir -p -- "$dir"
  cp -- "$src" "$dir/"
  q="$dir/$(basename "$rel")"

  if quint typecheck "$q" >"$work/out" 2>&1; then note "$rel typecheck" ok; else note "$rel typecheck" FAIL; cat "$work/out"; failed=1; continue; fi

  # shellcheck disable=SC2086
  quint run --invariant=allInvariants $run_args "$q" >"$work/out" 2>&1 || true
  if grep -q '^\[ok\]' "$work/out"; then note "$rel run allInvariants" ok; else note "$rel run allInvariants" FAIL; tail -20 "$work/out"; failed=1; fi

  for w in $(grep -oE '^\s*val\s+witness[A-Za-z0-9_]+' "$src" | awk '{print $2}'); do
    # shellcheck disable=SC2086
    quint run --invariant="$w" $witness_args "$q" >"$work/out" 2>&1 || true
    if grep -q '^\[violation\]' "$work/out"; then note "$rel witness $w" "ok (reached)"; else note "$rel witness $w" "FAIL (not reached)"; tail -5 "$work/out"; failed=1; fi
  done

  if grep -qE '^[[:space:]]*run[[:space:]]' "$src"; then
    if quint test --main="$(basename "$rel" .qnt)" "$q" >"$work/out" 2>&1; then
      note "$rel test" "ok ($(grep -oE '[0-9]+ passing' "$work/out" | head -1))"
    else
      # The tail is the source of the failed run; the lines per test say which.
      note "$rel test" FAIL; grep -E 'test\(s\)$' "$work/out" || tail -20 "$work/out"; failed=1
    fi
  fi

  if [ "$verify" -eq 1 ]; then
    (cd "$dir" && quint verify --invariant=allInvariants --max-steps="$verify_steps" "$q") >"$work/out" 2>&1 || true
    if grep -q '^\[ok\]' "$work/out"; then note "$rel verify ($verify_steps steps)" ok; else note "$rel verify ($verify_steps steps)" FAIL; tail -20 "$work/out"; failed=1; fi
  fi
done

if [ "$failed" -ne 0 ]; then echo "quint-check: FAILED"; exit 1; fi
echo "quint-check: all passed"
