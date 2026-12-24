#!/usr/bin/env bash
# Proves and tests the fork of the library (make std-test; std/FORK.md has its timings).
#
#   tools/std-test.sh [TARGET..]    default: //library/... and the logic, //bazel:checked_logic and checked_linux_logic
#
# In out/std-test/root it makes a module root as std/fork.sh tree does: upstream's checkout at the pin, with
# std/'s library and logic in place of upstream's, and, when std/ changes the logic, the compiler that
# tools/std-compiler.sh rebuilt for it. There it runs what upstream runs for its library:
#
#   bazel test --define checked=off //library/... //bazel:checked_logic //bazel:checked_linux_logic
#
# checked=off takes no proof result from anywhere, so every proof of the library and of the logic is checked,
# and every crate's tests and its tests/ programs run. The output base stays in out/std-test/bazel, so a second
# run checks only what changed; delete it for a run from nothing. Upstream's .bazelrc applies, with
# --lockfile_mode=off, since MODULE.bazel.lock is upstream's file, which a run must not write.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"

work=$root/out/std-test
upstream=$store/upstream/$pin
[ "$(cat "$upstream.built" 2> /dev/null)" = "$pin" ] || die "the pin isn't bootstrapped in $store; run make toolchain"
"$root/std/fork.sh" check

options=()
if "$root/std/fork.sh" logic-changed || [ -n "${SPOOL_STD_REBUILD:-}" ]; then
  say "std/ changes the logic; its proofs need the compiler built for it"
  options=(--compiler-checkout "$("$root/tools/std-compiler.sh")")
fi
mkdir -p "$work"
"$root/std/fork.sh" tree "$work/root" "${options[@]}"

targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=(//library/... //bazel:checked_logic //bazel:checked_linux_logic)
say "testing ${targets[*]} with --define checked=off"
start=$SECONDS
status=0
(cd "$work/root/rattle" && bazel --output_base="$work/bazel" test --symlink_prefix=/ --lockfile_mode=off \
  --define checked=off "${targets[@]}") || status=$?
# Its server would hold gigabytes of memory until it times out.
(cd "$work/root/rattle" && bazel --output_base="$work/bazel" shutdown) 2> /dev/null || true
elapsed=$((SECONDS - start))
[ "$status" -eq 0 ] || die "the fork's tests failed (status $status) after $(duration "$elapsed")"
say "the fork's library and logic are proved and its tests pass, in $(duration "$elapsed")"
