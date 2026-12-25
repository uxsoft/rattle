#!/usr/bin/env bash
# Smoke-tests a toolchain package with nothing but the package: no .toolchain, no checkout in the store.
#
#   dist/test-package.sh [archive]    default: the stable channel's archive in out/dist/
#
# In a new temporary folder it checks the archive's sha256, unpacks it, and then:
#   1. builds and runs hello with `bin/rattle build --unproved` and the package's lib/rattle/*.rti;
#   2. builds hello as a proved crate with Bazel, in a project whose MODULE.bazel overrides @rattle to the
#      package's share/rattle and whose .bazelrc takes the package's proof results, and runs it and its tests;
#   3. runs bin/rattle-format and bin/antt, and checks that bin/coil runs and says its version.
# Before that, it checks that VERSION says the package ships our fork of the library (std=fork), with the rev
# that the version ends in, and that share/licenses/std-fork/ has the fork's notices and its patch.
# Set SPOOL_KEEP=1 to keep the folder.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

if [ $# -ge 1 ]; then
  archive=$(realpath "$1")
else
  manifest=$out/channel-rattle-stable.toml
  [ -f "$manifest" ] || die "no $manifest; run dist/build-package.sh stable, or name an archive"
  archive=$out/$(manifest_value "$manifest" package url)
fi
[ -f "$archive" ] || die "no $archive"
expected="hello from rattle"

# Physical, so that comparing with realpath holds when TMPDIR is under a link.
tmp=$(realpath "$(mktemp -d "${TMPDIR:-/tmp}/rattle-smoke.XXXXXX")")
cleanup() {
  if [ -n "${SPOOL_KEEP:-}" ]; then
    remove_with_bazel /nonexistent "$tmp/bazel" "$tmp/consumer"
    say "kept $tmp"
  else
    remove_with_bazel "$tmp" "$tmp/bazel" "$tmp/consumer"
  fi
}
trap cleanup EXIT
timings=$tmp/timings.tsv
# Nothing below may find a checkout: the store is empty and .toolchain is out of reach of the package.
export SPOOL_STORE=$tmp/empty-store
mkdir -p "$SPOOL_STORE"
start=$SECONDS

step "verify and unpack"
(cd "$(dirname "$archive")" && sha256sum --check --quiet "$(basename "$archive").sha256")
mkdir "$tmp/pkg"
zstd -q -d --long=27 -c "$archive" | tar -xf - -C "$tmp/pkg"
pkg=$(find "$tmp/pkg" -mindepth 1 -maxdepth 1 -type d)
[ "$(basename "$pkg").tar.zst" = "$(basename "$archive")" ] || die "the archive's folder isn't named after it"
while IFS= read -r -d '' link; do
  [[ $(realpath -m "$link") == "$pkg"/* ]] || die "$link points outside the package"
done < <(find "$pkg" -type l -print0)
for file in bin/rattle bin/antt bin/rattle-format bin/coil VERSION LICENSE NOTICE share/rattle/MODULE.bazel; do
  [ -e "$pkg/$file" ] || die "the package has no $file"
done
cat "$pkg/VERSION" >&2
# The package says that it ships our fork of the library (std/FORK.md), and its version names the fork's rev.
version_field() { sed -n "s/^$1=//p" "$pkg/VERSION"; }
[ "$(version_field std)" = fork ] || die "the package's VERSION doesn't say std=fork"
std_rev=$(version_field std-rev)
[[ $std_rev =~ ^[0-9a-f]{9}$ ]] || die "the package's VERSION has no std-rev"
for file in FORK.md LICENSE NOTICE changes.patch; do
  [ -f "$pkg/share/licenses/std-fork/$file" ] || die "the package has no share/licenses/std-fork/$file"
done
[ "$(sha256sum < "$pkg/share/licenses/std-fork/changes.patch" | cut -c1-9)" = "$std_rev" ] ||
  die "share/licenses/std-fork/changes.patch isn't the patch that std-rev names"
# A fork that changes the logic needs a compiler of its own (std/FORK.md, "The compiler"). The version says
# .rebuilt only when the compiler was rebuilt without that need (SPOOL_STD_REBUILD).
compiler=upstream
if grep -q '^diff --git [ab]/logic/' "$pkg/share/licenses/std-fork/changes.patch"; then compiler=rebuilt; fi
case $(version_field version) in
  *+*.std.$std_rev)
    # A nightly's upstream may have the fork's change of the logic already.
    [ "$(version_field compiler)" = "$compiler" ] || [ "$(version_field channel) $(version_field compiler)" = "nightly upstream" ] ||
      die "VERSION says compiler=$(version_field compiler), but the fork's changes and the version want $compiler"
    ;;
  *+*.std.$std_rev.rebuilt) [ "$(version_field compiler)" = rebuilt ] || die "the version says .rebuilt, but VERSION says compiler=$(version_field compiler)" ;;
  *) die "the version $(version_field version) doesn't end in .std.$std_rev (or .std.$std_rev.rebuilt)" ;;
esac

step "unproved build (rattle build --unproved)"
mkdir "$tmp/unproved"
cp "$dist/templates/consumer/src/main.rt" "$tmp/unproved/main.rt"
libraries=()
for crate in "${std_crates[@]}"; do libraries+=("$crate=$pkg/lib/rattle/$crate.rti"); done
(IFS=,; cd "$tmp/unproved" && "$pkg/bin/rattle" build --unproved --crate-name hello --output "$tmp/unproved/hello" \
  --library-crates "${std_crates[*]}" "${libraries[@]}" hello=main.rt,core,std)
[ "$("$tmp/unproved/hello")" = "$expected" ] || die "the unproved hello printed something else"

step "proved Bazel build"
consumer=$tmp/consumer
bazel_base=$tmp/bazel
cp -r "$dist/templates/consumer" "$consumer"
cp "$pkg/share/rattle/.bazelversion" "$consumer/"
sed -i "s|@MODULE_ROOT@|$pkg/share/rattle|" "$consumer/MODULE.bazel"
(cd "$consumer" && bazel --output_base="$bazel_base" build //:hello)
hello=$(cd "$consumer" && bazel --output_base="$bazel_base" cquery --output=files //:hello 2> /dev/null | grep '/hello$')
[ "$("$bazel_base/execroot/_main/$hello")" = "$expected" ] || die "the proved hello printed something else"
# @rattle is the package's module and nothing else.
[ "$(realpath "$bazel_base/external/rattle+")" = "$pkg/share/rattle" ] || die "@rattle isn't the package's module"

step "proved Bazel tests"
(cd "$consumer" && bazel --output_base="$bazel_base" test //:hello_test)

step "rattle-format, antt and coil"
printf 'fn main(){let x=1;}\n' > "$tmp/format.rt"
"$pkg/bin/rattle-format" "$tmp/format.rt"
grep -q 'let x = 1;' "$tmp/format.rt" || die "rattle-format didn't format: $(cat "$tmp/format.rt")"
"$pkg/bin/antt" --help > /dev/null || die "antt doesn't run"
# The version that the package's VERSION file records, which build-package.sh took from coil itself.
coil_expected=$(sed -n 's/^coil-version=//p' "$pkg/VERSION")
[ -n "$coil_expected" ] || die "the package's VERSION has no coil-version"
[ -x "$pkg/bin/coil" ] || die "bin/coil isn't executable"
[ "$("$pkg/bin/coil" --version)" = "coil $coil_expected" ] || die "bin/coil --version doesn't print 'coil $coil_expected'"
step

{
  echo "Smoke test of $(basename "$archive"): passed"
  awk -F'\t' '{ printf "  %-40s %dm %02ds\n", $1, $2 / 60, $2 % 60 }' "$timings"
  printf '  %-40s %dm %02ds\n' total $(((SECONDS - start) / 60)) $(((SECONDS - start) % 60))
} >&2
