#!/usr/bin/env bash
# Builds a Rattle toolchain package for a channel from a bootstrapped upstream checkout in the shared store.
#
#   dist/build-package.sh stable    the commit in tools/UPSTREAM_COMMIT
#   dist/build-package.sh nightly   upstream's HEAD, bootstrapped first if it isn't yet (4-6 hours)
#
# It writes, in out/dist/ (laid out as a dist root, see dist/SCHEMA.md):
#   channel-rattle-<channel>.toml
#   rattle/<version>/rattle-<version>-x86_64-unknown-linux-musl.tar.zst and .sha256
# The package has the compiler, AnTT, the formatter, our fork of the library from std/ (std/FORK.md), compiled and with
# its proof results (lib/rattle/), the sources of the logic and the library and the language's docs (share/rattle/),
# musl's libc (lib/rattle/musl/, for coil's static programs that call C), and coil (bin/coil), which it builds from
# this repository with build_static (lib.sh). nightly applies the fork's patch to HEAD's library (std/fork.sh apply).
# When the fork changes the logic, the compiler is rebuilt for it by tools/std-compiler.sh (about 45 minutes, kept
# in the store); otherwise it is the checkout's.
#
# tools/dev-toolchain.sh makes lib/rattle/ and the formatter, with a first coil and no Bazel. stable takes them from
# the development toolchain of this checkout, whose steps are cached in the store by all that goes into them. nightly
# has a tree of its own, proved from nothing.
#
# It keeps its work, with the times of each step and the sizes, in out/work/<package>/.
#
# Environment:
#   SPOOL_STORE    the shared store of checkouts (see tools/toolchain.sh)
#   SPOOL_DRY_RUN  if set, only print the commit and the version that would be built. It needs no checkout:
#                  without one at std/BASE in the store, the version ends in .std.unknown.
#   SPOOL_STD_REBUILD  if set, rebuild the compiler for the fork's logic even when it is upstream's (a test of
#                  that path). The version then ends in .rebuilt, so that such a package never takes the name
#                  of the one with upstream's compiler.
#   SPOOL_DIST_FRESH   if set, stable takes nothing from the store's cached steps either, and proves the logic and the
#                  library from nothing (about 4 minutes). The archive is the same.
#   SPOOL_PACKAGE_KEY  if set, the manifest gets a [build] table with this key (package_key in lib.sh) and the
#                  repository's commit. dist/release-build.sh sets it, and compares it at the next release.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

[ $# -eq 1 ] || die "usage: dist/build-package.sh stable|nightly"
channel=$1
date=$(date -u +%F)
case $channel in
  stable) commit=$pin ;;
  nightly)
    commit=$(git ls-remote "$upstream_repo" HEAD | cut -f1)
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || die "can't read the HEAD of $upstream_repo"
    ;;
  *) die "unknown channel '$channel'; it is stable or nightly" ;;
esac
# The fork's changes against its base, whichever commit the channel builds. The patch needs upstream's files at
# the base: fork.sh clones them into the store if they aren't there (without bootstrapping), except in a dry run.
std_base=$(tr -d '[:space:]' < "$root/std/BASE")
if [ -n "${SPOOL_DRY_RUN:-}" ]; then
  std_rev=$("$root/std/fork.sh" rev --no-clone)
else
  [ "$std_base" = "$pin" ] || die "std/BASE ($std_base) isn't tools/UPSTREAM_COMMIT ($pin); see std/FORK.md"
  std_rev=$("$root/std/fork.sh" rev)
fi
version=$(version_of "$channel" "$commit" "$date" "$std_rev")
[ -z "${SPOOL_STD_REBUILD:-}" ] || version+=.rebuilt
name=$(package_name "$version")
say "channel $channel: upstream $commit, std fork $std_rev on $std_base, version $version"
if [ -n "${SPOOL_DRY_RUN:-}" ]; then
  [ "$std_rev" != unknown ] || say "the store has no checkout at std/BASE, so the fork's rev is unknown; a real build clones it"
  exit 0
fi
for tool in rsync zstd sha256sum tar flock git; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done

upstream=$store/upstream/$commit
work=$root/out/work/$name
stage=$work/$name
# An older version of this script left read-only folders there.
if [ -e "$work" ]; then
  chmod -R u+w "$work" 2> /dev/null || true
  rm -rf "$work"
fi
mkdir -p "$stage" "$out"
timings=$work/timings.tsv
: > "$timings"
start=$SECONDS

step "bootstrap check"
if [ "$(cat "$upstream.built" 2> /dev/null)" != "$commit" ] || [ ! -x "$upstream/rattle/build/rattle" ]; then
  say "$commit isn't bootstrapped in $store; running tools/toolchain.sh"
  if [ "$commit" = "$pin" ]; then "$root/tools/toolchain.sh"; else SPOOL_COMMIT=$commit "$root/tools/toolchain.sh"; fi
fi

# Keeps another run from rebootstrapping the checkout under us, from here on, the fork's tree included.
exec 9> "$upstream.lock"
flock --shared 9

step "fork"
# The library and logic that ship: std/ itself for the pin, or HEAD's with the fork's patch for nightly.
if [ "$commit" = "$std_base" ]; then
  fork_source=$root/std
else
  fork_source=$work/std
  "$root/std/fork.sh" apply "$upstream" "$fork_source"
fi
# Its crates are proved with the options in std/crates.toml, by coil's steps, which follow the pin's Bazel rules. HEAD's
# own may have outgrown both.
"$root/std/fork.sh" check --source "$fork_source" --checkout "$upstream"
compiler_checkout=$upstream compiler_kind=upstream
if "$root/std/fork.sh" logic-changed --checkout "$upstream" --source "$fork_source" || [ -n "${SPOOL_STD_REBUILD:-}" ]; then
  say "the fork changes the logic, so the compiler is rebuilt for it"
  # It takes its own locks, on the checkout too.
  compiler_checkout=$("$root/tools/std-compiler.sh" --commit "$commit" --source "$fork_source" 9>&-)
  compiler_kind=rebuilt
fi
tree_options=()
[ "$compiler_kind" = upstream ] || tree_options=(--compiler-checkout "$compiler_checkout")
"$root/std/fork.sh" tree "$work/tree" --checkout "$upstream" --source "$fork_source" "${tree_options[@]}"

commit_time=$(git -C "$upstream" log -1 --format=%ct)

step "library and formatter"
# Without options the toolchain is the store's, which this checkout's builds use too. Its lock is held while it is
# copied, so that no other run removes it.
if [ "$channel" = stable ] && [ -z "${SPOOL_DIST_FRESH:-}${SPOOL_STD_REBUILD:-}" ]; then
  toolchain=$("$root/tools/dev-toolchain.sh" 9>&-)
else
  toolchain=$("$root/tools/dev-toolchain.sh" --tree "$work/tree" --work "$work/dev" 9>&-)
fi
exec 8> "$toolchain.lock"
flock --shared 8
[ -f "$toolchain/lib/rattle/SHA256SUMS" ] || die "$toolchain was removed just now; run it again"
mkdir -p "$stage/bin" "$stage/lib"
# Copies, never links: the modes are changed below.
cp -r "$toolchain/lib/rattle" "$stage/lib/rattle"
install -m 755 "$toolchain/bin/rattle" "$toolchain/bin/rattle-format" "$stage/bin/"
# lib/rattle/SHA256SUMS can't list the formatter, since coil takes no list with other files than its own.
formatter_sum=$(cat "$toolchain/rattle-format.sha256")
exec 8>&-
lib=$stage/lib/rattle
chmod -R u=rwX,go=rX "$lib"
(cd "$stage" && sha256sum --check --quiet --strict lib/rattle/SHA256SUMS) || die "$toolchain isn't what its SHA256SUMS says"
[ "$(sha256sum < "$stage/bin/rattle-format")" = "$formatter_sum" ] || die "$toolchain/bin/rattle-format has changed or is damaged"
cmp "$stage/bin/rattle" "$compiler_checkout/rattle/build/rattle" || die "$toolchain has another compiler than $compiler_checkout"

step "build coil"
# From this repository, with the pinned compiler, whatever the channel: coil is a static program of its own,
# and the compiler that built it doesn't matter to the toolchain it ships in. It runs that toolchain's rattle.
coil_version=$(coil_version)
[ -n "$coil_version" ] || die "can't read VERSION from crates/coil/src/main.rt"
coil=$(build_static coil)
[ "$("$coil" --version)" = "coil $coil_version" ] || die "$coil --version doesn't print 'coil $coil_version'"
install -m 755 "$coil" "$work/coil"

step "stage files"
ensure_notices "$upstream"
# AnTT is always the checkout's: AnTT has no logic built in, and a bootstrap given a compiler builds its own
# without LTO and with 16 codegen units ("antt has little to do"), which would slow every user's proofs.
install -m 755 "$upstream/rattle/build/cargo/release/antt" "$stage/bin/antt"
install -m 755 "$work/coil" "$stage/bin/coil"
# From the tree that fork.sh made: upstream's checkout with the fork's library and logic in it.
mkdir -p "$stage/share/licenses"
rsync -a --copy-links --prune-empty-dirs --filter="merge $dist/package.filter" "$work/tree/" "$stage/share/"
# The notices of what ships: upstream's, the compiler's (musl, libunwind), antt's and its third parties' (in
# antt/lib and port, and linked into antt), and those of the model of x86, which the call table comes from.
(
  cd "$upstream"
  {
    printf '%s\n' LICENSE NOTICE rattle/LICENSE rattle/NOTICE rattle/bootstrap/notices.md antt/LICENSE antt/NOTICE.md
    find rattle/bootstrap -maxdepth 1 -name 'LICENSE-*'
    find antt/third_party x86-model -not -path '*/.git/*' \( -iname 'LICENSE*' -o -iname 'NOTICE*' -o -iname 'COPYING*' \)
  } | sort -u | while read -r file; do
    # Some may be missing at another commit, and the patterns may match a folder.
    if [ -f "$file" ]; then cp -L --parents "$file" "$stage/share/licenses/"; fi
  done
)
# The notices of what is linked into bin/rattle and bin/antt, as upstream's bootstrap/notices.sh collects them.
cp -r "$upstream/rattle/build/notices" "$stage/share/licenses/compiler"
# The fork: what it is, upstream's license and notice for it, and what it changed (Apache-2.0 4(b)).
mkdir -p "$stage/share/licenses/std-fork"
cp "$root/std/FORK.md" "$root/std/LICENSE" "$root/std/NOTICE" "$stage/share/licenses/std-fork/"
"$root/std/fork.sh" diff > "$stage/share/licenses/std-fork/changes.patch"
cp "$upstream/LICENSE" "$upstream/NOTICE" "$stage/"
# No build date: the same version always packs the same bytes. nightly's version has the date already.
cat > "$stage/VERSION" << EOF
version=$version
channel=$channel
target=$target
upstream-repo=$upstream_repo
upstream-commit=$commit
upstream-date=$(date -u -d "@$commit_time" +%F)
coil-version=$coil_version
std=fork
std-base=$std_base
std-rev=$std_rev
compiler=$compiler_kind
EOF

step "check the library"
for crate in "${std_crates[@]}"; do
  for kind in rti rtb rtc rtg rto rts contracts contracts.below contracts.layouts contracts.records theorem typing; do
    [ -s "$lib/$crate.$kind" ] || die "$toolchain has no $crate.$kind"
  done
done
# The logic's hashes, made again from what ships: they cover the libraries' names, order, folders and contents.
for logic in logic linux_logic; do
  while IFS=$'\t' read -r library folder; do
    files=$(awk -v name="$library" '$1 == name { $1 = $2 = ""; print }' "$lib/logic/$logic.hashes")
    # shellcheck disable=SC2086  # upstream's rule allows only plain names
    bash "$upstream/rattle/bazel/hash_library.sh" "$library" "$stage/$folder" $files
  done < "$lib/logic/$logic.libraries" | cmp - "$lib/logic/$logic.hashes" ||
    die "the shipped libraries of $logic don't have the hashes that its proofs were made with"
done
# bin/rattle has the same musl in it, so its license ships.
[ -f "$stage/share/licenses/compiler/rattle/bootstrap/LICENSE-MUSL" ] || die "share/licenses/ has no license for musl"
# The version names the fork's changes, and stable's proofs were made after it.
[ "$("$root/std/fork.sh" rev)" = "$std_rev" ] || die "std/ changed during the build; run it again"

step "check"
real_stage=$(realpath "$stage")
# Nothing may point outside the package or name the checkout it came from.
while IFS= read -r -d '' link; do
  [[ $(readlink "$link") != /* ]] || die "$link is an absolute link"
  [[ $(realpath -m "$link") == "$real_stage"/* ]] || die "$link points outside the package"
done < <(find "$stage" -type l -print0)
if grep -rIl -F -e "$store" -e "$root" "$stage" >&2; then die "those files name the store or this repository"; fi

step "archive"
dir=$out/rattle/$version
archive=$name.tar.zst
mkdir -p "$dir"
tar --sort=name --mtime="@$commit_time" --owner=0 --group=0 --numeric-owner --mode=u+w,go-w \
  -C "$work" -cf - "$name" | zstd -q -19 --long=27 -T0 -f -o "$dir/$archive"
(cd "$dir" && sha256sum "$archive" > "$archive.sha256")
sha256=$(cut -d' ' -f1 "$dir/$archive.sha256")
size=$(stat -c %s "$dir/$archive")
manifest=$out/channel-rattle-$channel.toml
build_table=
if [ -n "${SPOOL_PACKAGE_KEY:-}" ]; then
  build_table=$(printf '\n\n[build]\nkey = "%s"\ncommit = "%s"' "$SPOOL_PACKAGE_KEY" "$(git -C "$root" rev-parse HEAD)")
fi
cat > "$manifest.tmp" << EOF
# spool channel manifest. dist/SCHEMA.md describes it.
[manifest]
schema = 1

[channel]
name = "$channel"
date = "$date"

[toolchain]
version = "$version"
upstream-repo = "$upstream_repo"
upstream-commit = "$commit"$build_table

[[package]]
target = "$target"
url = "rattle/$version/$archive"
sha256 = "$sha256"
size = $size
EOF
mv "$manifest.tmp" "$manifest"
step

{
  echo "# $name, built $(date -u '+%F %T') UTC"
  echo "## Times"
  awk -F'\t' '{ printf "%-40s %dm %02ds\n", $1, $2 / 60, $2 % 60 }' "$timings"
  printf '%-40s %dm %02ds\n' total $(((SECONDS - start) / 60)) $(((SECONDS - start) % 60))
  echo "## Sizes (unpacked, apparent)"
  # One du for each, since one du counts a file only once among all that it is given.
  for part in bin/rattle bin/antt bin/rattle-format bin/coil lib lib/rattle/logic share/rattle share/rattle/library \
    share/rattle/logic share/rattle/antt share/licenses .; do
    printf '%-30s %6d MB\n' "$part" "$(du -s --apparent-size --block-size=1M "$stage/$part" | cut -f1)"
  done
  echo "## Archive"
  echo "$size bytes, $(find "$stage" -type f | wc -l) files"
} | tee "$work/report.txt"
say "wrote $dir/$archive and $manifest in $(duration $((SECONDS - start)))"
