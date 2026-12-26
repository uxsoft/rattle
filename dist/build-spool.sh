#!/usr/bin/env bash
# Builds the spool that spool-init.sh installs, at O3 and with musl linked statically, so that it runs on any x86-64
# Linux (build_static in lib.sh).
#
#   dist/build-spool.sh
#
# It writes, in out/dist/ (laid out as a dist root, see dist/SCHEMA.md):
#   spool/<version>/x86_64-unknown-linux-musl/spool and spool.sha256
#   spool-release.toml
#   spool-init.sh
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

command -v sha256sum > /dev/null || die "sha256sum is not installed"
version=$(spool_version)
[ -n "$version" ] || die "can't read VERSION from crates/spool/src/main.rt"
start=$SECONDS

say "building spool $version (O3, static musl)"
binary=$(build_static spool)
[ "$("$binary" --version)" = "spool $version" ] || die "$binary --version doesn't print 'spool $version'"

stage_spool "$binary" "$version"
say "wrote $out/spool/$version/$target/spool ($(stat -c %s "$binary") bytes), spool-release.toml and spool-init.sh in $(duration $((SECONDS - start)))"
