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
