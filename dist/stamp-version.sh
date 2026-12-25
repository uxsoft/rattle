#!/usr/bin/env bash
# Gives this checkout the version of a release: MAJOR.MINOR.N, where MAJOR.MINOR is dist/VERSION's and N is the
# number of commits on main's first-parent line up to HEAD. dist/README.md, "Versions of releases", explains it.
#
#   dist/stamp-version.sh number    prints N for HEAD
#   dist/stamp-version.sh stamp     writes MAJOR.MINOR.N into dist/VERSION and the VERSION constants of spool
#                                   and coil, and prints it. The three must have no changes. Never commit it.
#   dist/stamp-version.sh restore   puts the three back as HEAD has them
#
# In git the three say MAJOR.MINOR.0, which is what local builds call themselves.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

files=(dist/VERSION crates/spool/src/main.rt crates/coil/src/main.rt)

number() {
  [ "$(git -C "$root" rev-parse --is-shallow-repository)" = false ] ||
    die "this is a shallow clone, so its commits can't be counted; fetch the whole history"
  git -C "$root" rev-list --count --first-parent HEAD
}

[ $# -eq 1 ] || die "usage: dist/stamp-version.sh number|stamp|restore"
case $1 in
  number) number ;;
  stamp)
    git -C "$root" diff --quiet HEAD -- "${files[@]}" || die "${files[*]} have changes that aren't committed"
    [[ $base_version =~ ^([0-9]+\.[0-9]+)\.0$ ]] || die "dist/VERSION is $base_version, not MAJOR.MINOR.0"
    version=${BASH_REMATCH[1]}.$(number)
    [ "$(spool_version)" = "$base_version" ] && [ "$(coil_version)" = "$base_version" ] ||
      die "dist/VERSION ($base_version), spool's VERSION ($(spool_version)) and coil's ($(coil_version)) differ"
    echo "$version" > "$dist/VERSION"
    sed -i "s/^pub const VERSION: &str = \".*\";\$/pub const VERSION: \&str = \"$version\";/" \
      "$root/crates/spool/src/main.rt" "$root/crates/coil/src/main.rt"
    [ "$(spool_version)" = "$version" ] && [ "$(coil_version)" = "$version" ] || die "stamping $version failed"
    echo "$version"
    ;;
  restore) git -C "$root" checkout --quiet HEAD -- "${files[@]}" ;;
  *) die "usage: dist/stamp-version.sh number|stamp|restore" ;;
esac
