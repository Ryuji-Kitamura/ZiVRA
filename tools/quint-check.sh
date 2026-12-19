#!/usr/bin/env bash
# Checks the Quint models under specs/ with the arguments recorded in each
# feature's quickstart.md / tasks.md.
#
#   tools/quint-check.sh [--verify] [model.qnt ...]
#
# For each model (all of them when none is given):
#   1. quint typecheck
#   2. quint run --invariant=allInvariants          -> [ok] expected
#   3. quint run --invariant=<witness...> (each)    -> [violation] expected
#      (a witness says "this state is never reached"; a violation shows the
#      model does reach it)
#   4. with --verify: quint verify --invariant=allInvariants (Apalache, needs
#      Java and a network on the first run; 011/013 take a few minutes)
#
# Run it where quint is on PATH, such as the zvr-dev image. The models are
# copied to a temporary folder, because verify writes _apalache-out next to them.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
verify=0
models=()
for a in "$@"; do
  case "$a" in
    --verify) verify=1 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) models+=("$a") ;;
  esac
done
if [ "${#models[@]}" -eq 0 ]; then
  mapfile -t models < <(cd "$root" && git ls-files 'specs/*.qnt')
fi

# run_args / verify_steps / witness_args per model, from the feature records.
args_for() {
  case "$1" in
    specs/008-*) run_args="--max-samples=100000 --max-steps=40"; verify_steps=20; witness_args="--max-samples=200000 --max-steps=40" ;;
    specs/011-*|specs/013-*) run_args="--max-samples=100000 --max-steps=40"; verify_steps=6; witness_args="--max-samples=20000 --max-steps=30" ;;
    specs/012-*) run_args="--max-samples=100000 --max-steps=30"; verify_steps=12; witness_args="--max-samples=20000 --max-steps=30" ;;
    specs/015-*) run_args="--max-samples=2000"; verify_steps=8; witness_args="--max-samples=20000 --max-steps=30" ;;
    *) run_args="--max-samples=1000"; verify_steps=10; witness_args="--max-samples=20000 --max-steps=30" ;;
  esac
}

work="$(mktemp -d)"
trap 'rm -rf -- "${work:?}"' EXIT
failed=0
note() { printf '%-60s %s\n' "$1" "$2"; }

for m in "${models[@]}"; do
  rel="${m#"$root"/}"
  src="$root/$rel"
  [ -f "$src" ] || { note "$rel" "FAIL (no such file)"; failed=1; continue; }
  args_for "$rel"
  dir="$work/$(dirname "$rel")"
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

  if [ "$verify" -eq 1 ]; then
    (cd "$dir" && quint verify --invariant=allInvariants --max-steps="$verify_steps" "$q") >"$work/out" 2>&1 || true
    if grep -q '^\[ok\]' "$work/out"; then note "$rel verify ($verify_steps steps)" ok; else note "$rel verify ($verify_steps steps)" FAIL; tail -20 "$work/out"; failed=1; fi
  fi
done

if [ "$failed" -ne 0 ]; then echo "quint-check: FAILED"; exit 1; fi
echo "quint-check: all passed"
