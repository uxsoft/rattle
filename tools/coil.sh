#!/usr/bin/env bash
# Runs coil in this repository, with the development toolchain, which it first brings up to date with std/.
#
#   tools/coil.sh build | test | fmt | ... (coil's own arguments)
#
# The coil is the first one (tools/first-coil.sh), built from this checkout's crates/ with no Bazel and no package, or
# the one that COIL names. The toolchain is tools/dev-toolchain.sh's.
#
# `test` gets no variable of yours but PATH, where coil's tests look for git, and those that `make coil-e2e` sets. HOME
# and TEST_TMPDIR are empty folders, removed at the end. They lie outside the repository, whose own Coil.toml coil's
# tests would find otherwise. Nothing else keeps a test from your files or the network: there is no sandbox. A session's
# variables can change a result: with DBUS_SESSION_BUS_ADDRESS, Ubuntu's crash reporter delays a program that a signal
# ends by more than a second.
set -euo pipefail
shopt -s inherit_errexit
if [ -n "${COIL:-}" ]; then COIL=$(realpath "$COIL"); export COIL; fi
cd "$(dirname "$0")/.."

toolchain=$(tools/dev-toolchain.sh)
# Kept until coil ends, so that no other worktree's run removes the toolchain meanwhile.
exec 9> "$toolchain.lock"
flock --shared 9
[ -f "$toolchain/lib/rattle/SHA256SUMS" ] || { echo "error: $toolchain was removed just now; run it again" >&2; exit 1; }
coil=${COIL:-.toolchain/first-coil/coil}

command=
for word in "$@"; do
  case $word in -*) ;; *) command=$word; break ;; esac
done
if [ "$command" != test ]; then SPOOL_TOOLCHAIN_DIR=$toolchain exec "$coil" "$@"; fi

scratch=$(mktemp -d)
trap 'chmod -R u+w "$scratch"; rm -rf "$scratch"' EXIT
mkdir "$scratch/home" "$scratch/tmp"
passed=()
# What make coil-e2e tells its tests (crates/coil_e2e), some of which run upstream's Bazel rules.
for name in $(compgen -e COIL_E2E_); do passed+=("$name=${!name}"); done
[ ${#passed[@]} -eq 0 ] || passed+=("BAZELISK_HOME=${BAZELISK_HOME:-$HOME/.cache/bazelisk}")
env -i "${passed[@]}" PATH="$PATH" HOME="$scratch/home" TEST_TMPDIR="$scratch/tmp" TMPDIR="$scratch/tmp" \
  SPOOL_TOOLCHAIN_DIR="$toolchain" "$coil" "$@"
