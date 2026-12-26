#!/usr/bin/env bash
# Proves and tests the fork of the library (make std-test; std/FORK.md has its timings).
#
#   tools/std-test.sh [TARGET..]    default: //library/..., the tests that open sockets, upstream's
#                                   //tests/library/net, and the logic, //bazel:checked_logic and checked_linux_logic
#
# In out/std-test/root it makes a module root as std/fork.sh tree does: upstream's checkout at the pin, with
# std/'s library and logic in place of upstream's, and, when std/ changes the logic, the compiler that
# tools/std-compiler.sh rebuilt for it. There it runs what upstream runs for its library:
#
#   bazel test --define checked=off //library/... //bazel:checked_logic //bazel:checked_linux_logic
#
# and the tests that upstream runs only when they are named, since they open sockets (the tag needs_loopback):
# those of the library, and those of std::net in upstream's //tests/library/net. Upstream's .bazelrc denies the
# sandbox the network, which gives each test a loopback of its own, so they can't meet or reach anything outside.
#
# checked=off takes no proof result from anywhere, so every proof of the library and of the logic is checked,
# and every crate's tests and its tests/ programs run. The output base stays in out/std-test/bazel, so a second
# run checks only what changed; delete it for a run from nothing. Upstream's .bazelrc applies, with
# --lockfile_mode=off, since MODULE.bazel.lock is upstream's file, which a run must not write.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"

# The pinned Bazelisk that tools/toolchain.sh links. It reads .bazelversion in the folder that it runs in.
bazel() {
  [ -x "$root/.toolchain/bin/bazel" ] || die "no $root/.toolchain/bin/bazel; run make toolchain"
  "$root/.toolchain/bin/bazel" "$@"
}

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

# Its output base keeps what it built. Its server would hold gigabytes of memory until it times out.
run_bazel() { (cd "$work/root/rattle" && bazel --output_base="$work/bazel" "$@"); }
stop_bazel() { run_bazel shutdown 2> /dev/null || true; }
trap stop_bazel EXIT

targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then
  # `...` leaves out what is tagged manual, as these are.
  sockets=$(run_bazel query --lockfile_mode=off --noshow_progress \
    'attr(tags, needs_loopback, kind(".*_test", //library/... + //tests/library/net/...))')
  # Without these, a change of the tag upstream would drop the tests in silence.
  for test in //library/std/tests/system/dns:server_test //tests/library/net:sockets_test; do
    grep -qxF "$test" <<< "$sockets" || die "$test isn't among the tests tagged needs_loopback"
  done
  mapfile -t sockets <<< "$sockets"
  targets=(//library/... //tests/library/net/... "${sockets[@]}" //bazel:checked_logic //bazel:checked_linux_logic)
fi
say "testing ${targets[*]} with --define checked=off"
start=$SECONDS
status=0
run_bazel test --symlink_prefix=/ --lockfile_mode=off --define checked=off "${targets[@]}" || status=$?
elapsed=$((SECONDS - start))
[ "$status" -eq 0 ] || die "the fork's tests failed (status $status) after $(duration "$elapsed")"
say "the fork's library and logic are proved and its tests pass, in $(duration "$elapsed")"
