#!/usr/bin/env bash
# Builds the spool that spool-init.sh installs: //crates/spool:spool_release, at O3, for //dist:linux_musl,
# so that it links musl statically and runs on any x86-64 Linux.
#
#   dist/build-spool.sh
#
# It writes, in out/dist/ (laid out as a dist root, see dist/SCHEMA.md):
#   spool/<version>/x86_64-unknown-linux-musl/spool and spool.sha256
#   spool-release.toml
#   spool-init.sh
# Its Bazel output base is out/work/spool/bazel, apart from the one that `make build` uses, since the musl
# platform builds antt and the crates again. It is kept between runs, and its server is shut down after each.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

for tool in readelf sha256sum; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done
version=$(spool_version)
[ -n "$version" ] || die "can't read VERSION from crates/spool/src/main.rt"
base=$root/out/work/spool/bazel
mkdir -p "$base"
trap '(cd "$root" && bazel --output_base="$base" shutdown) 2> /dev/null || true' EXIT
# No bazel-* links: those in the checkout belong to `make build`.
flags=(--platforms=//dist:linux_musl --symlink_prefix=/)
start=$SECONDS

say "building spool $version (O3, static musl)"
(cd "$root" && bazel --output_base="$base" build "${flags[@]}" //crates/spool:spool_release)
file=$(cd "$root" && bazel --output_base="$base" cquery "${flags[@]}" --output=files //crates/spool:spool_release 2> /dev/null)
execroot=$(cd "$root" && bazel --output_base="$base" info "${flags[@]}" execution_root 2> /dev/null)
binary=$execroot/$file
[ -f "$binary" ] || die "no $binary"

# Static, or it won't run on a machine without this one's libc.
if readelf -lW "$binary" | grep -q 'INTERP'; then die "$binary asks for a dynamic loader"; fi
if readelf -dW "$binary" | grep -q '(NEEDED)'; then die "$binary needs shared libraries"; fi
[ "$("$binary" --version)" = "spool $version" ] || die "$binary --version doesn't print 'spool $version'"

stage_spool "$binary" "$version"
say "wrote $out/spool/$version/$target/spool ($(stat -c %s "$binary") bytes), spool-release.toml and spool-init.sh in $(duration $((SECONDS - start)))"
