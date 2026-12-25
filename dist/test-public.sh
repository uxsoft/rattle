#!/usr/bin/env bash
# Installs spool from the public releases with the command that the README gives, as a user would, and tries it.
# The release workflow runs it on a clean machine after it published.
#
#   dist/test-public.sh VERSION    VERSION is the release that has to be the latest, such as 0.2.21
#
# It installs into a temporary HOME, in the folder from which it is run (not /tmp, which Bazel's sandbox hides).
# It needs curl, zstd and the network, and nothing of this repository's toolchain.
set -euo pipefail
shopt -s inherit_errexit

say() { printf '[test-public %(%F %T)T] %s\n' -1 "$*" >&2; }
die() { say "error: $*"; exit 1; }
[ $# -eq 1 ] || die "usage: dist/test-public.sh VERSION"
version=$1
releases=https://github.com/${SPOOL_GITHUB_REPO:-${GITHUB_REPOSITORY:-uxsoft/rattle}}/releases

# GitHub may take a moment to move the latest release.
for try in $(seq 30); do
  manifest=$(curl --proto '=https' -sSfL "$releases/latest/download/spool-release.toml") || manifest=
  if grep -qxF "version = \"$version\"" <<< "$manifest"; then break; fi
  [ "$try" -lt 30 ] || die "$releases/latest isn't $version"
  sleep 10
done

work=$(mktemp -d "$PWD/spool-public.XXXXXX")
home=$work/home
mkdir "$home"
as() { env -i HOME="$home" PATH=/usr/bin:/bin sh -c 'if [ -f "$HOME/.spool/env" ]; then . "$HOME/.spool/env"; fi; exec "$@"' sh "$@" < /dev/null; }
finish() {
  local status=$?
  (cd "$work/hello" 2> /dev/null && as coil clean > /dev/null 2>&1) || true
  chmod -R u+w "$work" 2> /dev/null || true
  rm -rf "$work"
  exit "$status"
}
trap finish EXIT

say "installing with the public command"
as sh -c "curl --proto '=https' --tlsv1.2 -sSfL $releases/latest/download/spool-init.sh | sh -s -- -y"
[ "$(as spool --version)" = "spool $version" ] || die "spool --version says $(as spool --version), not spool $version"
as spool show
say "coil new hello, and coil run"
(cd "$work" && as coil new hello)
output=$(cd "$work/hello" && as coil run)
[ "$(tail -n 1 <<< "$output")" = "Hello, world!" ] || die "coil run printed: $output"
say "spool update and spool self update"
output=$(as spool update 2>&1)
[[ $output == *"up to date"* ]] || die "spool update said: $output"
output=$(as spool self update 2>&1)
[[ $output == *"spool is up to date ($version)"* ]] || die "spool self update said: $output"
say "passed, with spool $version"
