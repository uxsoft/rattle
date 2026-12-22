#!/usr/bin/env bash
# Sets up the development toolchain in .toolchain/:
#
#   1. mise installs the pinned Rust nightly (with the musl target) and Bazelisk.
#   2. Bazelisk is linked as .toolchain/bin/bazel, which mise.toml puts first on PATH, so .bazelversion holds.
#   3. anthropics/rattle is cloned at the commit in tools/UPSTREAM_COMMIT into .toolchain/rattle.
#   4. Upstream's rattle/bootstrap.sh builds .toolchain/rattle/rattle/build/rattle (4-6 hours).
#
# It is idempotent: each step is skipped when its result is already there and up to date. The compiler counts
# as up to date only if .toolchain/rattle.built names the pinned commit; changing the pin rebuilds it.
#
# Parallelism (the bootstrap wants 32 GiB; lower these on smaller machines):
#   RATTLEUP_JOBS  caps `nproc` (through OMP_NUM_THREADS) and Cargo's jobs. Default 12.
#   JOBS           upstream's stage-1 job count. By default it fits MemAvailable at 4.3 GiB a job.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
commit=$(tr -d '[:space:]' < tools/UPSTREAM_COMMIT)
toolchain=$root/.toolchain
upstream=$toolchain/rattle
compiler=$upstream/rattle/build/rattle
built=$toolchain/rattle.built
log=$toolchain/bootstrap.log

say() { printf '[toolchain %(%F %T)T] %s\n' -1 "$*"; }
die() { say "error: $*" >&2; exit 1; }
mkdir -p "$toolchain/bin"

# Checks of the machine that upstream's README asks for.
[ "$(uname -sm)" = "Linux x86_64" ] || die "Rattle needs x86-64 Linux"
grep -qw avx2 /proc/cpuinfo || die "Rattle needs a processor with AVX2"
((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4))) || die "bash 4.4 or later is needed"
for tool in git gcc mise rustup; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done
memory=$(awk '/^MemTotal/ { print int($2 / 1048576) }' /proc/meminfo)
[ "$memory" -ge 30 ] || say "warning: ${memory} GiB of memory; the bootstrap wants 32 GiB. Lower RATTLEUP_JOBS or JOBS if it runs out."

say "Installing tools with mise"
mise trust --quiet "$root/mise.toml"
mise install rust bazelisk

# Always the pinned Bazelisk, which honours .bazelversion; a bazel elsewhere on PATH may not.
ln -sfn "$(mise which bazelisk)" "$toolchain/bin/bazel"
say "Linked Bazelisk as $toolchain/bin/bazel"

if [ ! -d "$upstream/.git" ]; then
  say "Cloning anthropics/rattle"
  git clone https://github.com/anthropics/rattle.git "$upstream"
fi
previous=$(git -C "$upstream" rev-parse HEAD)
if [ "$previous" != "$commit" ]; then
  [ -z "$(git -C "$upstream" status --porcelain --untracked-files=no)" ] ||
    die "$upstream has local changes; move them away before changing its commit"
  if ! git -C "$upstream" cat-file -e "$commit^{commit}" 2> /dev/null; then
    say "Fetching $commit"
    git -C "$upstream" fetch origin "$commit" ||
      die "can't fetch $commit from anthropics/rattle; check tools/UPSTREAM_COMMIT"
  fi
  git -C "$upstream" checkout --quiet --detach "$commit" || die "can't check out $commit in $upstream"
fi
say "Upstream is at $(git -C "$upstream" log -1 --format='%h %s')"

# A compiler from before the stamp existed was built at the checkout's commit. Keep it only if that was the pin.
if [ -x "$compiler" ] && [ ! -e "$built" ] && [ "$previous" = "$commit" ]; then
  echo "$commit" > "$built"
fi
if [ -x "$compiler" ] && [ "$(cat "$built" 2> /dev/null)" = "$commit" ]; then
  say "bootstrap skipped: $compiler is built at $commit"
  exit 0
fi
if [ -e "$compiler" ]; then
  say "The compiler was built at $(cat "$built" 2> /dev/null || echo 'another commit'), so it is rebuilt"
  rm -f "$compiler" "$built"
fi

export OMP_NUM_THREADS=${RATTLEUP_JOBS:-12}
export CARGO_BUILD_JOBS=$OMP_NUM_THREADS
say "Bootstrapping with RATTLEUP_JOBS=$OMP_NUM_THREADS JOBS=${JOBS:-auto}; this takes 4-6 hours and can be silent for an hour."
say "The log, with times, is $log"
start=$SECONDS
# mise exec puts the pinned nightly first; rustup still reads antt/rust-toolchain.toml, which names the same one.
set +e
mise exec -C "$root" -- bash -c 'cd "$1" && ./bootstrap.sh' _ "$upstream/rattle" 2>&1 |
  while IFS= read -r line; do printf '[%(%F %T)T] %s\n' -1 "$line"; done | tee -a "$log"
status=${PIPESTATUS[0]}
set -e
elapsed=$((SECONDS - start))
[ "$status" -eq 0 ] || die "bootstrap failed (status $status) after $((elapsed / 60)) minutes; see $log"
echo "$commit" > "$built"
say "Bootstrap finished in $((elapsed / 3600))h $((elapsed % 3600 / 60))m: $compiler"
