#!/usr/bin/env bash
# Builds a Rattle toolchain package for a channel from a bootstrapped upstream checkout in the shared store.
#
#   dist/build-package.sh stable    the commit in tools/UPSTREAM_COMMIT
#   dist/build-package.sh nightly   upstream's HEAD, bootstrapped first if it isn't yet (4-6 hours)
#
# It writes, in out/dist/ (laid out as a dist root, see dist/SCHEMA.md):
#   channel-rattle-<channel>.toml
#   rattle/<version>/rattle-<version>-x86_64-unknown-linux-musl.tar.zst and .sha256
# The package has the compiler, AnTT, the formatter, and the module root from the checkout, with our fork of the
# library from std/ in place of upstream's (std/FORK.md), the fork's prebuilt library and its proof results, as
# plain files in lib/rattle/ and as the entries of share/rattle/build/checked/ that Bazel's rules take, musl's libc
# (lib/rattle/musl/, for coil's static programs that call C), and coil (bin/coil), which it builds from this
# repository with build_static (lib.sh). nightly applies the
# fork's patch to HEAD's library (std/fork.sh apply). When the fork changes the logic, the compiler and AnTT
# are rebuilt for it by tools/std-compiler.sh (about 45 minutes, kept in the store); otherwise they are the
# checkout's.
# and keeps its work, with the times of each step and the sizes, in out/work/<package>/.
#
# Environment:
#   SPOOL_STORE    the shared store of checkouts (see tools/toolchain.sh)
#   SPOOL_DRY_RUN  if set, only print the commit and the version that would be built. It needs no checkout:
#                  without one at std/BASE in the store, the version ends in .std.unknown.
#   SPOOL_STD_REBUILD  if set, rebuild the compiler for the fork's logic even when it is upstream's (a test of
#                  that path). The version then ends in .rebuilt, so that such a package never takes the name
#                  of the one with upstream's compiler.
#   SPOOL_PACKAGE_KEY  if set, the manifest gets a [build] table with this key (package_key in lib.sh) and the
#                  repository's commit. dist/release-build.sh sets it, and compares it at the next release.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"
# Upstream's rattle/bazel/checked.sh that dist/overlay/checked.sh was made from.
checked_sh_sha256=e46bf10db8464490718d04ca2e1c70b4a6033c6f3613199e30e0d373cabf7f6b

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
module=$stage/share/rattle
# A run that failed may have left its Bazel server running in the output base.
remove_with_bazel "$work" "$work/bazel" "$work/record"
mkdir -p "$stage" "$out"
# Only this run's servers: the formatter's output base is shut down while its lock is held, below.
trap 'remove_with_bazel /nonexistent "$work/bazel" "$work/record"; stop_static' EXIT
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

step "build rattle-format"
# In the checkout, which has the compiler's crates that the formatter links, with an output base of its own in
# the store, so that its cache lasts across runs and no other build shares its server. A lock makes runs for
# the same commit take turns, and the server is shut down before the lock is let go: it would hold gigabytes
# of memory while the proofs are recorded. --symlink_prefix=/ adds no bazel-* links to upstream's tree.
(
  exec 8> "$upstream.format.lock"
  flock 8
  format_base=$upstream.bazel-format
  trap '(cd "$upstream/rattle" && bazel --output_base="$format_base" shutdown 8>&-) 2> /dev/null || true' EXIT
  cd "$upstream/rattle"
  bazel --output_base="$format_base" build --symlink_prefix=/ //tools/format/cli:rattle_format 8>&-
  format=$(bazel --output_base="$format_base" cquery --output=files //tools/format/cli:rattle_format 2> /dev/null 8>&- | head -1)
  format_root=$(bazel --output_base="$format_base" info execution_root 2> /dev/null 8>&-)
  install -D -m 755 "$format_root/$format" "$work/rattle-format"
)

step "build coil"
# From this repository, with the pinned compiler, whatever the channel: coil is a static program of its own,
# and the compiler that built it doesn't matter to the toolchain it ships in. It runs that toolchain's rattle.
coil_version=$(coil_version)
[ -n "$coil_version" ] || die "can't read VERSION from crates/coil/src/main.rt"
coil=$(build_static //crates/coil:coil_release)
[ "$("$coil" --version)" = "coil $coil_version" ] || die "$coil --version doesn't print 'coil $coil_version'"
install -m 755 "$coil" "$work/coil"
stop_static

step "stage files"
ensure_notices "$upstream"
install -D -m 755 "$compiler_checkout/rattle/build/rattle" "$stage/bin/rattle"
# AnTT is always the checkout's: AnTT has no logic built in, and a bootstrap given a compiler builds its own
# without LTO and with 16 codegen units ("antt has little to do"), which would slow every user's proofs.
install -D -m 755 "$upstream/rattle/build/cargo/release/antt" "$stage/bin/antt"
install -m 755 "$work/rattle-format" "$stage/bin/rattle-format"
install -m 755 "$work/coil" "$stage/bin/coil"
# From the tree that fork.sh made: upstream's checkout with the fork's library and logic in it.
rsync -a --copy-links --prune-empty-dirs --filter="merge $dist/package.filter" "$work/tree/" "$stage/share/"
install -m 644 "$dist/overlay/antt_src.bzl" "$module/bazel/antt_src.bzl"
# Our checked.sh is upstream's with shared entries, so it only replaces the version that it was made from.
shares_results=
if [ "$(sha256sum < "$module/bazel/checked.sh")" = "$checked_sh_sha256  -" ]; then
  install -m 644 "$dist/overlay/checked.sh" "$module/bazel/checked.sh"
  shares_results=yes
elif [ "$channel" = nightly ]; then
  say "upstream's bazel/checked.sh has changed, so this package holds its proof results twice; see dist/overlay/checked.sh"
else
  die "upstream's bazel/checked.sh isn't the one that dist/overlay/checked.sh was made from; make the overlay again"
fi
mkdir -p "$module/build/checked" "$stage/share/x86-model" "$stage/share/licenses"
ln -s ../../../bin/rattle "$module/build/rattle"
# Only the files of the model that @call_table locks; x86_model.bzl's lock is the compiler's alone.
while read -r _ path; do
  (cd "$upstream/x86-model" && cp -L --parents "$path" "$stage/share/x86-model/")
done < "$upstream/rattle/logic/linux/table/model.lock"
# The notices of what ships: upstream's, the compiler's (musl, libunwind), antt's and its third parties' (in
# antt/lib and port, and linked into antt), and the model's.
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

step "record proofs and build library code"
# Against the staged module, through another root, as a user's build sees it: the same files, the prebuilt
# antt, and the repository names that checked.sh puts out of the keys.
record=$work/record
cp -r "$dist/templates/record" "$record"
cp "$module/.bazelversion" "$record/"
sed -i "s|@MODULE_ROOT@|$module|" "$record/MODULE.bazel"
flags=(--define checked=record --output_groups=+code,+hashes)
targets=(@rattle//bazel:checked_logic @rattle//bazel:checked_linux_logic @rattle//bazel:logic @rattle//bazel:linux_logic
  @rattle//library/...)
(cd "$record" && bazel --output_base="$work/bazel" build "${flags[@]}" "${targets[@]}")
bin=$(cd "$record" && bazel --output_base="$work/bazel" info "${flags[@]}" bazel-bin 2> /dev/null)
execroot=$(cd "$record" && bazel --output_base="$work/bazel" info "${flags[@]}" execution_root 2> /dev/null)
find "$bin/external" -path '*.record/*' -name '*.tar' -type f -exec cp -t "$module/build/checked/" {} +
[ -n "$(ls -A "$module/build/checked")" ] || die "recording gave no proof results"
mkdir -p "$stage/lib/rattle"
for crate in "${std_crates[@]}"; do
  (cd "$record" && bazel --output_base="$work/bazel" cquery "${flags[@]}" --output_groups=code --output=files \
    "@rattle//library/$crate" 2> /dev/null) | while read -r file; do
    # A crate's code group also lists the code of the crates below it, which Bazel made read-only; install
    # replaces a copy that is already there, and leaves plain modes.
    install -m 644 "$execroot/$file" "$stage/lib/rattle/"
  done
  [ -f "$stage/lib/rattle/$crate.rti" ] || die "no $crate.rti among the library's code"
done

step "plain proof results"
# The same results as plain files, for a build that runs rattle's steps without Bazel. They are unpacked from the
# recorded entries, so both are the same bytes.
lib=$stage/lib/rattle
entries=$module/build/checked
plain=$work/plain
mkdir -p "$plain" "$lib/logic"
crates_pattern=$(IFS='|'; echo "${std_crates[*]}")
for entry in "$entries"/*.tar; do
  first=$(tar -tf "$entry" | sed -n 1p)
  if [[ $first =~ ^bazel/checked_(linux_)?logic/$ ]]; then
    tar -xf "$entry" -C "$plain" --exclude=key
    continue
  fi
  # Not the results of NAME.tests, nor of arena and bump, which only Bazel's rules ask for.
  [[ $first =~ ^library/($crates_pattern)/($crates_pattern)\.(contracts|theorem|typing)$ ]] || continue
  tar -xf "$entry" -C "$plain" --exclude=key
  mapfile -t results < <(tar -tf "$entry" | grep -vx key)
  shared=
  for result in "${results[@]}"; do
    file=${result##*/}
    mv "$plain/$result" "$lib/$file"
    shared+="$(sha256sum < "$lib/$file" | cut -d' ' -f1) $file.tar $result"$'\n'
  done
  # The entry of a typing step is as small as the one that would take its place.
  [ -n "$shares_results" ] && [ "${BASH_REMATCH[3]}" != typing ] || continue
  rm -rf "$work/entry"
  mkdir "$work/entry"
  tar -xOf "$entry" key > "$work/entry/key"
  printf %s "$shared" > "$work/entry/shared"
  tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=u=rwX,go=rX,a-st \
    -cf "$work/entry.tar" -C "$work/entry" shared key
  mv -f "$work/entry.tar" "$entry"
  for result in "${results[@]}"; do ln -s "../../../../lib/rattle/${result##*/}" "$entries/${result##*/}.tar"; done
done
mv "$plain/bazel/checked_logic" "$lib/logic/checked"
mv "$plain/bazel/checked_linux_logic" "$lib/logic/checked-linux"
for crate in "${std_crates[@]}"; do
  for kind in contracts contracts.below contracts.layouts contracts.records theorem typing; do
    [ -s "$lib/$crate.$kind" ] || die "recording gave no $crate.$kind"
  done
done

# Each logic's hashes file, and its libraries in order with their folders, which only Bazel's rules know. The
# call table's sources are in a repository that Bazel generates, so they are copied; the others ship as they are.
record_query() { (cd "$record" && bazel --output_base="$work/bazel" cquery "${flags[@]}" "$@" 2> /dev/null); }
roots='"\n".join([name + " " + root.dirname for name, root in [p for k, p in providers(target).items() if k.endswith("//bazel:logic.bzl%LogicInfo")][0].roots.items()])'
for logic in logic linux_logic; do
  install -m 644 "$execroot/$(record_query --output_groups=hashes --output=files "@rattle//bazel:$logic")" "$lib/logic/$logic.hashes"
  record_query --output=starlark --starlark:expr="$roots" "@rattle//bazel:$logic" > "$work/$logic.roots"
  while read -r library folder; do
    case $library:$folder in
      RattleCallTable:*)
        if [ ! -e "$lib/logic/call-table" ]; then
          mkdir "$lib/logic/call-table"
          cp -rL "$execroot/$folder" "$lib/logic/call-table/src"
          # The generated files leave out the license headers of the model's; the bootstrap keeps them.
          cp "$upstream/rattle/build/call-table/HEADERS" "$lib/logic/call-table/"
        fi
        folder=lib/rattle/logic/call-table/src
        ;;
      *:external/rattle+/*) folder=share/rattle/${folder#external/rattle+/} ;;
      *) die "the logic's library $library is in an unknown repository: $folder" ;;
    esac
    printf '%s\t%s\n' "$library" "$folder"
  done < "$work/$logic.roots" > "$lib/logic/$logic.libraries"
  # The hashes, made again from what ships: they cover the libraries' names, order, folders and contents.
  while IFS=$'\t' read -r library folder; do
    files=$(awk -v name="$library" '$1 == name { $1 = $2 = ""; print }' "$lib/logic/$logic.hashes")
    # shellcheck disable=SC2086  # upstream's rule allows only plain names
    bash "$module/bazel/hash_library.sh" "$library" "$stage/$folder" $files
  done < "$lib/logic/$logic.libraries" | cmp - "$lib/logic/$logic.hashes" ||
    die "the shipped libraries of $logic don't have the hashes that its proofs were made with"
done
mkdir -p "$lib/harness/proofs"
for file in plain.rt with_io.rt protocol.rt proofs/Lib.antt; do
  install -m 644 "$module/bazel/harness/$file" "$lib/harness/$file"
done
# musl, which coil links static programs that call C with. bin/rattle has the same one in it, so its license ships.
musl=$(musl_folder)
mkdir "$lib/musl"
for file in "${musl_files[@]}"; do install -m 644 "$musl/$file" "$lib/musl/$file"; done
[ -f "$stage/share/licenses/compiler/rattle/bootstrap/LICENSE-MUSL" ] || die "share/licenses/ has no license for musl"
chmod -R u=rwX,go=rX "$lib"
# What the results were made with, and all that lies beside them. `sha256sum --check` reads it in the package's folder.
(cd "$stage" && { echo bin/rattle; find lib/rattle -type f; } | LC_ALL=C sort | xargs -d '\n' sha256sum) > "$work/SHA256SUMS"
install -m 644 "$work/SHA256SUMS" "$lib/SHA256SUMS"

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
  for part in bin/rattle bin/antt bin/rattle-format bin/coil lib lib/rattle/logic share/rattle share/rattle/build/checked share/rattle/library \
    share/rattle/logic share/rattle/antt share/rattle/bazel share/x86-model share/licenses .; do
    printf '%-30s %6d MB\n' "$part" "$(du -s --apparent-size --block-size=1M "$stage/$part" | cut -f1)"
  done
  echo "## Archive"
  echo "$size bytes, $(find "$stage" -type f | wc -l) files"
} | tee "$work/report.txt"
say "wrote $dir/$archive and $manifest in $(duration $((SECONDS - start)))"
