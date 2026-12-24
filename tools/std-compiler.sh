#!/usr/bin/env bash
# Builds a compiler for the fork's logic, and prints the checkout that has it (std/FORK.md, "The compiler").
#
#   tools/std-compiler.sh [--commit SHA] [--source DIR]
#
# The compiler holds the hash of every library of the logic that it proves with (upstream's bootstrap/steps.sh,
# hash_logic), and refuses any other. So when std/ changes a vendored path of the logic, such as
# logic/linux/signatures, the toolchain needs a compiler built with that logic. This makes one: a clone of the
# bootstrapped upstream checkout at the commit (the pin by default), with the vendored logic of --source (std/
# by default) over it, where upstream's `./bootstrap.sh <compiler>` runs with upstream's own compiler as the
# given one. That takes about 45 minutes, not the 4-6 hours of a full bootstrap. The library stays upstream's
# there, so the compiler itself is built as upstream builds it.
#
# The result is kept in the shared store, $SPOOL_STORE/std/<commit>-<key>/, where key is the start of the
# sha256 of the vendored logic (std/fork.sh logic-key). <dir>.built holds the full key once it is complete,
# and a lock beside it keeps two runs from building it at once. The checkout's path is the only line on
# standard output; its compiler is rattle/build/rattle. Its AnTT is built with less optimization (upstream's
# bootstrap.sh does that when given a compiler), so packages keep the upstream checkout's.
#
# Callers run it only when `std/fork.sh logic-changed`, or when SPOOL_STD_REBUILD=1, which the docs use to
# test this path with the unchanged fork.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"
source "$root/tools/lib.sh"

commit=$pin source_dir=$root/std
while [ $# -gt 0 ]; do
  case $1 in
    --commit) commit=$2 ;;
    --source) source_dir=$(realpath "$2") ;;
    *) die "usage: tools/std-compiler.sh [--commit SHA] [--source DIR]" ;;
  esac
  shift 2 || die "$1 needs a value"
done
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "the commit has to be 40 hex digits, not '$commit'"
upstream=$store/upstream/$commit
[ "$(cat "$upstream.built" 2> /dev/null)" = "$commit" ] && [ -x "$upstream/rattle/build/rattle" ] ||
  die "$commit isn't bootstrapped in $store; run tools/toolchain.sh (with SPOOL_COMMIT=$commit for another commit) first"

key=$("$root/std/fork.sh" logic-key --source "$source_dir")
dir=$store/std/$commit-${key:0:9}
mkdir -p "$store/std"
is_built() { [ "$(cat "$dir.built" 2> /dev/null)" = "$key" ] && [ -x "$dir/rattle/build/rattle" ]; }

exec 8> "$dir.lock"
flock 8
if is_built; then
  say "the compiler for this logic is built: $dir/rattle/build/rattle"
  echo "$dir"
  exit 0
fi
# The given compiler and its checkout are only read; a shared lock keeps tools/toolchain.sh from bootstrapping
# that checkout again meanwhile.
exec 9> "$upstream.lock"
flock --shared 9

rm -rf "$dir" "$dir.partial" "$dir.built"
say "cloning upstream at $commit into $dir"
git clone --quiet --shared --no-checkout "$upstream" "$dir.partial"
git -C "$dir.partial" checkout --quiet --detach "$commit"
mapfile -t logic < <(grep -v -e '^#' -e '^[[:space:]]*$' "$root/std/PATHS" | grep '^logic/' || true)
for path in "${logic[@]}"; do
  [ -d "$source_dir/$path" ] || die "$source_dir has no $path"
  mkdir -p "$dir.partial/rattle/$path"
  rsync -a --delete "$source_dir/$path/" "$dir.partial/rattle/$path/"
  say "the fork's $path replaces upstream's"
done
mv "$dir.partial" "$dir"

log=$dir.log
say "Rebuilding the compiler with SPOOL_JOBS=${SPOOL_JOBS:-12} JOBS=${JOBS:-auto}, given $upstream/rattle/build/rattle; about 45 minutes."
say "The log, with times, is $log"
start=$SECONDS
status=0
run_bootstrap "$root" "$dir" "$log" "$upstream/rattle/build/rattle" || status=$?
elapsed=$((SECONDS - start))
[ "$status" -eq 0 ] || die "the rebuild failed (status $status) after $((elapsed / 60)) minutes; see $log"
echo "$key" > "$dir.built"
say "Rebuilt the compiler in $(duration "$elapsed"): $dir/rattle/build/rattle ($(sha256sum < "$dir/rattle/build/rattle" | cut -c1-16)…)"
echo "$dir"
