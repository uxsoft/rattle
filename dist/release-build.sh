#!/usr/bin/env bash
# Builds and tests all that a release publishes, and publishes nothing (make release-build). The release
# workflow (.github/workflows/release.yml) runs it, and dist/publish-github.sh publishes what it leaves in
# out/dist/. It runs locally too, given a compiler (make toolchain or make compiler-fetch).
#
#   1. works out the package's key (package_key in lib.sh), before the version is stamped, and compares it with
#      the key in the manifest of the latest release: if they are equal, that toolchain is still the current one;
#   2. stamps the release's version into the sources (stamp-version.sh), and takes it out again at the end;
#   3. make test, with the proofs checked;
#   4. make e2e, which builds the static spool and runs the installer's test;
#   5. if the toolchain changed, make dist and make dist-test; else downloads the published package;
#   6. make dist-e2e with exactly that package.
#
# In out/dist/, channel-rattle-stable.toml is the new package's, with the archive beside it, or the published
# one, whose url starts with download/. The notices go to out/dist/spool-licenses.tar.gz.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"
source "$dist/github.sh"

upstream=$store/upstream/$pin
[ "$(cat "$upstream.built" 2> /dev/null)" = "$pin" ] || die "the store has no compiler for $pin; run make compiler-fetch"
mkdir -p "$root/out"
reused=$root/out/reused
rm -rf "$out" "$reused"
mkdir -p "$out"
published=$root/out/published.toml
stamped=
finish() {
  local status=$?
  stop_static
  [ -z "$stamped" ] || "$dist/stamp-version.sh" restore
  exit "$status"
}
trap finish EXIT
start=$SECONDS

step "is the toolchain new?"
coil=$(build_static //crates/coil:coil_release)
stop_static
key=$(package_key "$coil")
published_key=none
status=0
fetch_url "$github_releases/latest/download/channel-rattle-stable.toml" "$published" || status=$?
case $status in
  0) published_key=$(manifest_value "$published" build key) ;;
  44) say "$github_releases has no latest release" ;;
  *) die "can't read the latest release's manifest" ;;
esac
if [ "$key" = "$published_key" ]; then
  say "the toolchain is still $(manifest_value "$published" toolchain version), so it is reused (key $key)"
else
  say "the toolchain is new: its key is $key, and the latest release's is ${published_key:-none}"
fi

step "stamp the version"
version=$("$dist/stamp-version.sh" stamp)
stamped=yes
say "this is release $version"

step "make test"
make -C "$root" test
# The proofs of make test and the servers of later steps would share the machine's memory.
(cd "$root" && bazel shutdown)

step "make e2e"
make -C "$root" e2e

if [ "$key" = "$published_key" ]; then
  step "download the published toolchain"
  # Laid out as a dist root's files, for the test below. out/dist/ gets only the manifest, as it was published.
  url=$(manifest_value "$published" package url)
  toolchain=$(manifest_value "$published" toolchain version)
  file=${url##*/}
  [ "$url" = "download/toolchain-${toolchain%%+*}/$file" ] || die "the published manifest has an odd url: $url"
  mkdir -p "$reused/rattle/$toolchain"
  fetch_url "$github_releases/${url//+/%2B}" "$reused/rattle/$toolchain/$file" || die "$github_releases has no $url"
  echo "$(manifest_value "$published" package sha256)  $file" > "$reused/rattle/$toolchain/$file.sha256"
  (cd "$reused/rattle/$toolchain" && sha256sum --check --quiet "$file.sha256") || die "$url doesn't match its manifest"
  sed "s|^url = \".*\"\$|url = \"rattle/$toolchain/$file\"|" "$published" > "$reused/channel-rattle-stable.toml"
  cp "$published" "$out/channel-rattle-stable.toml"
  package=$reused
else
  step "make dist"
  SPOOL_PACKAGE_KEY=$key make -C "$root" dist
  step "make dist-test"
  make -C "$root" dist-test
  package=$out
  # Its work, over 3 GB unpacked with Bazel's outputs besides, is in the archive by now, and a hosted runner's
  # disk is small. The report with the times and sizes stays.
  for work in "$root"/out/work/rattle-*; do
    find "$work" -name report.txt -maxdepth 1 -exec cp {} "$root/out/package-report.txt" \;
    chmod -R u+w "$work"
    rm -rf "$work"
  done
fi

step "make dist-e2e"
SPOOL_E2E_PACKAGE=$package make -C "$root" dist-e2e

step "notices"
# spool is linked against the same musl and Rust library as the compiler, and against our fork of the library.
ensure_notices "$upstream"
tmp=$(mktemp -d)
mkdir -p "$tmp/spool-licenses/std-fork"
cp "$root/LICENSE" "$tmp/spool-licenses/"
cp "$root/std/LICENSE" "$root/std/NOTICE" "$tmp/spool-licenses/std-fork/"
cp -r "$upstream/rattle/build/notices" "$tmp/spool-licenses/linked"
tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C "$tmp" -cf - spool-licenses |
  gzip -n > "$out/spool-licenses.tar.gz"
rm -rf "$tmp"
step
say "release $version is built and tested in $(duration $((SECONDS - start))); $out has its files"
