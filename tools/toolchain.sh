#!/usr/bin/env bash
# Sets up the development toolchain:
#
#   1. mise installs the pinned Rust nightly (with the musl target) and Bazelisk.
#   2. Bazelisk is linked as .toolchain/bin/bazel, which mise.toml puts first on PATH, so .bazelversion holds.
#   3. anthropics/rattle is cloned at the commit in tools/UPSTREAM_COMMIT into the shared store,
#      $SPOOL_STORE/upstream/<commit>, and .toolchain/rattle links to it.
#   4. Upstream's rattle/bootstrap.sh builds rattle/build/rattle there (4-6 hours).
#
# The store lies outside the repository, so every worktree and checkout of spool shares one bootstrapped
# compiler per upstream commit. It is idempotent: each step is skipped when its result is already there and up
# to date. A checkout counts as bootstrapped only if $SPOOL_STORE/upstream/<commit>.built exists. A lock
# beside it keeps two runs from cloning or bootstrapping the same commit at once.
#
# Environment:
#   SPOOL_STORE   the shared store. Default ${XDG_CACHE_HOME:-~/.cache}/spool.
#   SPOOL_COMMIT  bootstrap this upstream commit instead of the pin, and leave .toolchain/rattle alone.
#                 dist/build-package.sh nightly uses it for upstream's HEAD.
# spool used to be called rattleup: a RATTLEUP_* variable that is set stops the script, and a store left in
# ~/.cache/rattleup moves to the new default once, with a link left in its place (see move_old_store).
#
# Parallelism (the bootstrap wants 32 GiB; lower these on smaller machines):
#   SPOOL_JOBS  caps `nproc` (through OMP_NUM_THREADS) and Cargo's jobs. Default 12.
#   JOBS        upstream's stage-1 job count. By default it fits MemAvailable at 4.3 GiB a job.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
pin=$(tr -d '[:space:]' < tools/UPSTREAM_COMMIT)
commit=${SPOOL_COMMIT:-$pin}
store=${SPOOL_STORE:-${XDG_CACHE_HOME:-$HOME/.cache}/spool}
toolchain=$root/.toolchain
upstream=$store/upstream/$commit
compiler=$upstream/rattle/build/rattle
built=$upstream.built
log=$upstream.log

say() { printf '[toolchain %(%F %T)T] %s\n' -1 "$*"; }
die() { say "error: $*" >&2; exit 1; }
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "the commit has to be 40 hex digits, not '$commit'"

# spool used to be called rattleup. A RATTLEUP_* variable would now be ignored without a word, which can cost a
# bootstrap that runs out of memory or a store on the wrong disk, so one that is set stops the script.
old_names=()
for name in $(compgen -e); do
  if [[ $name == RATTLEUP_* ]]; then old_names+=("$name (now ${name/#RATTLEUP_/SPOOL_})"); fi
done
[ ${#old_names[@]} -eq 0 ] ||
  die "spool used to be called rattleup, and reads only SPOOL_* variables now; rename or unset ${old_names[*]}"

# The default store used to be ~/.cache/rattleup. Unless SPOOL_STORE is set, that store moves to the new default
# once: a folder or a link to one moves, and a link to the new place is left behind, so that checkouts still on
# the old scripts, whose .toolchain/rattle points into it, keep working. It runs in a subshell, which closes the
# descriptors of the locks it holds.
old_store=${XDG_CACHE_HOME:-$HOME/.cache}/rattleup
move_old_store() (
  [ -z "${SPOOL_STORE:-}" ] && [ -d "$old_store" ] || exit 0
  # Two runs take turns on the old store's folder; the second finds the link and does nothing.
  exec {dir_lock}< "$old_store"
  flock "$dir_lock"
  if [ -e "$store" ] || [ -L "$store" ]; then
    [ "$(realpath "$old_store")" != "$(realpath -m "$store")" ] || exit 0
    if [ -e "$old_store/upstream/$commit.built" ] && [ ! -e "$store/upstream/$commit.built" ]; then
      die "$commit is bootstrapped in $old_store, the store under spool's old name, but $store exists without it. Remove $store if it holds nothing you need and rerun, so that the old store moves there, or set SPOOL_STORE=$old_store"
    fi
    say "warning: $old_store is left over from before the rename to spool; $store is used, and $old_store can be deleted"
    exit 0
  fi
  # The locks that this script and dist/ take on each checkout, held until the move is done. Bazel builds in
  # other checkouts hold none, but the link put back below lets them find their files again at once.
  for lock in "$old_store"/upstream/*.lock; do
    [ -e "$lock" ] || continue
    exec {fd}< "$lock"
    flock --nonblock --exclusive "$fd" || die "$lock is held by another run of tools/toolchain.sh or dist/; rerun when it finishes"
  done
  # The formatter's Bazel output bases (dist/build-package.sh) record their own path, so they don't survive
  # a move. They are only a cache, which the next dist build makes again. A link moves, and its target stays.
  if [ ! -L "$old_store" ]; then
    for base in "$old_store"/upstream/*.bazel-format; do
      [ -e "$base" ] || continue
      chmod -R u+w "$base" 2> /dev/null || true
      rm -rf "$base"
    done
  fi
  mv -T "$old_store" "$store"
  ln -s "$store" "$old_store"
  say "Moved the store from $old_store to $store, and linked $old_store to it"
)
move_old_store
mkdir -p "$toolchain/bin" "$store/upstream"

# Checks of the machine that upstream's README asks for.
[ "$(uname -sm)" = "Linux x86_64" ] || die "Rattle needs x86-64 Linux"
grep -qw avx2 /proc/cpuinfo || die "Rattle needs a processor with AVX2"
((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4))) || die "bash 4.4 or later is needed"
for tool in git gcc mise rustup flock; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done
memory=$(awk '/^MemTotal/ { print int($2 / 1048576) }' /proc/meminfo)
[ "$memory" -ge 30 ] || say "warning: ${memory} GiB of memory; the bootstrap wants 32 GiB. Lower SPOOL_JOBS or JOBS if it runs out."

say "Installing tools with mise"
mise trust --quiet "$root/mise.toml"
mise install rust bazelisk

# Always the pinned Bazelisk, which honours .bazelversion; a bazel elsewhere on PATH may not.
ln -sfn "$(mise which bazelisk)" "$toolchain/bin/bazel"
say "Linked Bazelisk as $toolchain/bin/bazel"

# Points .toolchain/rattle at the store, for the pin only.
link_checkout() {
  [ "$commit" = "$pin" ] || return 0
  ln -sfn "$upstream" "$toolchain/rattle"
  say "Linked $toolchain/rattle to $upstream"
}

is_built() { [ -x "$compiler" ] && [ "$(cat "$built" 2> /dev/null)" = "$commit" ]; }
# Before the store, .toolchain/rattle was a clone of its own.
has_old_clone() { [ "$commit" = "$pin" ] && [ -d "$toolchain/rattle" ] && [ ! -L "$toolchain/rattle" ]; }

# A shared lock is enough to use a bootstrapped checkout, as dist/build-package.sh does for hours. Only cloning,
# moving a clone in and bootstrapping take it alone. The descriptor is closed for every command that might
# outlive this script, such as a Bazel server.
exec 9> "$upstream.lock"
flock --shared 9
if is_built && ! has_old_clone; then
  say "bootstrap skipped: $compiler is built at $commit"
  link_checkout
  exit 0
fi
say "Waiting for the lock on $upstream"
flock 9

if has_old_clone; then
  [ -d "$toolchain/rattle/.git" ] && [ "$(git -C "$toolchain/rattle" rev-parse HEAD)" = "$pin" ] ||
    die "$toolchain/rattle is a directory that isn't a clone at the pin; move it away"
  if [ -e "$upstream" ]; then
    die "$toolchain/rattle is a clone of its own, and the store already has $commit in $upstream; delete $toolchain/rattle (or move it away) and rerun, and this worktree will use the store's"
  fi
  say "Moving $toolchain/rattle into the store"
  mv "$toolchain/rattle" "$upstream"
  # As before the store: a compiler at the pin with no stamp is from before stamps, and was built at the pin.
  stamp=$(cat "$toolchain/rattle.built" 2> /dev/null || echo "$pin")
  if [ -x "$compiler" ] && [ "$stamp" = "$pin" ]; then
    echo "$pin" > "$built"
  fi
  if [ -e "$toolchain/bootstrap.log" ]; then mv "$toolchain/bootstrap.log" "$log"; fi
  rm -f "$toolchain/rattle.built"
fi

if [ ! -d "$upstream/.git" ]; then
  say "Cloning anthropics/rattle into $upstream"
  rm -rf "$upstream.partial"
  git clone --no-checkout https://github.com/anthropics/rattle.git "$upstream.partial"
  if ! git -C "$upstream.partial" cat-file -e "$commit^{commit}" 2> /dev/null; then
    say "Fetching $commit"
    git -C "$upstream.partial" fetch origin "$commit" ||
      die "can't fetch $commit from anthropics/rattle; check tools/UPSTREAM_COMMIT"
  fi
  git -C "$upstream.partial" checkout --quiet --detach "$commit" || die "can't check out $commit"
  mv "$upstream.partial" "$upstream"
fi
[ "$(git -C "$upstream" rev-parse HEAD)" = "$commit" ] || die "$upstream isn't at $commit; remove it to clone again"
say "Upstream is at $(git -C "$upstream" log -1 --format='%h %s')"

# Another run may have finished it while this one waited.
if is_built; then
  say "bootstrap skipped: $compiler is built at $commit"
  link_checkout
  exit 0
fi
rm -f "$compiler" "$built"

# The Rust that upstream's antt pins. mise has the pin's; another commit may want another, which rustup installs
# and its proxies pick from antt/rust-toolchain.toml.
channel=$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "$upstream/antt/rust-toolchain.toml")
ours=$(sed -n 's/^rust *= *{ *version *= *"\([^"]*\)".*/\1/p' "$root/mise.toml")
if [ "$channel" = "$ours" ]; then
  run=(mise exec -C "$root" --)
else
  say "upstream wants Rust $channel, not $ours; installing it with rustup"
  rustup toolchain install "$channel" --profile minimal --target x86_64-unknown-linux-musl
  run=(env "PATH=$(dirname "$(command -v rustup)"):$PATH")
fi

export OMP_NUM_THREADS=${SPOOL_JOBS:-12}
export CARGO_BUILD_JOBS=$OMP_NUM_THREADS
say "Bootstrapping with SPOOL_JOBS=$OMP_NUM_THREADS JOBS=${JOBS:-auto}; this takes 4-6 hours and can be silent for an hour."
say "The log, with times, is $log"
start=$SECONDS
set +e
"${run[@]}" bash -c 9>&- 'cd "$1" && ./bootstrap.sh' _ "$upstream/rattle" 2>&1 |
  while IFS= read -r line; do printf '[%(%F %T)T] %s\n' -1 "$line"; done | tee -a "$log"
status=${PIPESTATUS[0]}
set -e
elapsed=$((SECONDS - start))
[ "$status" -eq 0 ] || die "bootstrap failed (status $status) after $((elapsed / 60)) minutes; see $log"
echo "$commit" > "$built"
say "Bootstrap finished in $((elapsed / 3600))h $((elapsed % 3600 / 60))m: $compiler"
link_checkout
