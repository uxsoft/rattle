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
# Old RATTLEUP_* names are not read. The default store used to be ~/.cache/rattleup; with SPOOL_STORE unset,
# a store left there moves to the new default once, so nothing has to be bootstrapped again.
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

# The store under spool's old name, rattleup. It moves only if nothing holds one of its locks.
old_store=${XDG_CACHE_HOME:-$HOME/.cache}/rattleup
if [ -z "${SPOOL_STORE:-}" ] && [ -d "$old_store" ] && [ ! -L "$old_store" ]; then
  if [ -e "$store" ]; then
    say "warning: $old_store is left over from before the rename to spool; $store is used, and $old_store can be deleted"
  else
    for lock in "$old_store"/upstream/*.lock; do
      [ -e "$lock" ] || continue
      flock --nonblock --exclusive "$lock" true || die "$lock is in use; rerun when that run finishes"
    done
    # The formatter's Bazel output bases (dist/build-package.sh) record their own path, so they don't survive
    # the move. They are only a cache: the next dist build makes them again.
    for base in "$old_store"/upstream/*.bazel-format; do
      [ -e "$base" ] || continue
      chmod -R u+w "$base" 2> /dev/null || true
      rm -rf "$base"
    done
    mv -T "$old_store" "$store"
    say "Moved the store from $old_store to $store"
  fi
fi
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
