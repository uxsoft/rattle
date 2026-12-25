#!/bin/sh
# spool-init.sh: installs spool, the Rattle toolchain manager, on x86-64 Linux.
#
#   curl --proto '=https' --tlsv1.2 -sSfL https://github.com/uxsoft/rattle/releases/latest/download/spool-init.sh | sh
#   sh spool-init.sh [-y] [--default-toolchain <name|none>] [--no-modify-path]
#
# It checks the machine, reads spool-release.toml from the dist server, downloads spool, checks its size and
# SHA-256, and runs `spool self install` with the options given. That copies spool to $SPOOL_HOME/bin and
# sets up PATH. dist/SCHEMA.md describes what the dist server serves.
#
# Environment:
#   SPOOL_DIST_SERVER  the dist root, https:// or file:// (default: this project's GitHub releases)
#   SPOOL_HOME         where spool goes (default: ~/.spool)
set -eu

default_server=https://github.com/uxsoft/rattle/releases
target=x86_64-unknown-linux-musl

say() { printf 'spool-init: %s\n' "$*" >&2; }
die() {
  say "error: $*"
  exit 1
}

usage() {
  cat << 'USAGE'
spool-init.sh: install spool, the Rattle toolchain manager

Usage: spool-init.sh [-y] [--default-toolchain <name|none>] [--no-modify-path]

Options:
    -y, --yes                        Don't ask before installing
    --default-toolchain <name|none>  The toolchain to install and make the default (default: stable)
    --no-modify-path                 Don't source spool's PATH setup from the shell profiles
    -h, --help                       Show this help

Environment:
    SPOOL_DIST_SERVER    the dist root, https:// or file://
                         (default: https://github.com/uxsoft/rattle/releases)
    SPOOL_HOME           where spool goes (default: ~/.spool)
USAGE
}

# The options, checked here so that a mistake stops before any download. They are passed on to
# `spool self install` as they were given.
yes=
expect_name=
for arg in "$@"; do
  if [ -n "$expect_name" ]; then
    expect_name=
    continue
  fi
  case $arg in
    -y | --yes) yes=1 ;;
    --no-modify-path) ;;
    --default-toolchain) expect_name=1 ;;
    --default-toolchain=*) ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      say "error: unknown option '$arg'"
      usage >&2
      exit 2
      ;;
  esac
done
if [ -n "$expect_name" ]; then
  say "error: --default-toolchain needs a name, or 'none'"
  exit 2
fi

# The machine: spool and Rattle's toolchains are x86-64 Linux programs, and Rattle's code needs AVX2.
os=$(uname -s)
[ "$os" = Linux ] || die "spool runs only on Linux, and this is $os"
arch=$(uname -m)
case $arch in
  x86_64 | amd64) ;;
  *) die "spool runs only on x86-64 (x86_64) processors, and this is $arch" ;;
esac
if [ -r /proc/cpuinfo ] && ! grep -qw avx2 /proc/cpuinfo; then
  die "spool and Rattle need a processor with AVX2, and this one doesn't have it"
fi
command -v sha256sum > /dev/null 2>&1 || die "sha256sum is needed to check the download; install coreutils"

server=${SPOOL_DIST_SERVER:-$default_server}
while :; do
  case $server in
    */) server=${server%/} ;;
    *) break ;;
  esac
done
case $server in
  file://localhost/*) folder=${server#file://localhost} ;;
  file:///*) folder=${server#file://} ;;
  https://?*) folder= ;;
  *) die "the dist server '$server' is neither an https:// nor a file:/// URL" ;;
esac
# Under https://github.com/<owner>/<repo>/releases, the release manifest is in the release marked latest, as
# in spool's own release_path (crates/spool_core/src/dist.rt).
release_path=spool-release.toml
case $server in
  https://github.com/*/*/*/*) ;;
  https://github.com/?*/?*/releases) release_path=latest/download/spool-release.toml ;;
esac
if [ -z "$folder" ]; then
  if command -v curl > /dev/null 2>&1; then
    downloader=curl
  elif command -v wget > /dev/null 2>&1; then
    downloader=wget
  else
    die "curl or wget is needed to download spool"
  fi
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/spool-init.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# fetch RELATIVE FILE: copies RELATIVE, under the dist root, to FILE.
fetch() {
  if [ -n "$folder" ]; then
    [ -f "$folder/$1" ] || die "$folder/$1 isn't there; is SPOOL_DIST_SERVER right?"
    cp "$folder/$1" "$2"
    return
  fi
  # Some servers read a bare + as a space.
  url="$server/$(printf '%s' "$1" | sed 's/+/%2B/g')"
  case $downloader in
    curl) curl --proto '=https' --tlsv1.2 -fsSL -o "$2" -- "$url" || die "can't download $url" ;;
    wget) wget --https-only -q -O "$2" -- "$url" || die "can't download $url" ;;
  esac
}

fetch "$release_path" "$tmp/spool-release.toml"
# The release's version, and the url, sha256 and size of the package for this target.
fields=$(awk -v target="$target" '
  function value(line) { sub(/^[^=]*=[ \t]*/, "", line); sub(/[ \t]*(#.*)?$/, "", line); gsub(/"/, "", line); return line }
  /^[ \t]*\[/ { table = $0; gsub(/[ \t]/, "", table); if (table == "[[package]]") { pkg_target = ""; pkg_url = ""; pkg_sha = ""; pkg_size = "" } next }
  /^[ \t]*version[ \t]*=/ && table == "[release]" { version = value($0) }
  table == "[[package]]" && /^[ \t]*target[ \t]*=/ { pkg_target = value($0) }
  table == "[[package]]" && /^[ \t]*url[ \t]*=/ { pkg_url = value($0) }
  table == "[[package]]" && /^[ \t]*sha256[ \t]*=/ { pkg_sha = value($0) }
  table == "[[package]]" && /^[ \t]*size[ \t]*=/ { pkg_size = value($0) }
  table == "[[package]]" && pkg_target == target && pkg_url != "" && pkg_sha != "" && pkg_size != "" { url = pkg_url; sha = pkg_sha; size = pkg_size }
  END { print version; print url; print sha; print size }
' "$tmp/spool-release.toml")
version=$(printf '%s\n' "$fields" | sed -n 1p)
url=$(printf '%s\n' "$fields" | sed -n 2p)
sha256=$(printf '%s\n' "$fields" | sed -n 3p)
size=$(printf '%s\n' "$fields" | sed -n 4p)
case $version in
  [0-9]*) ;;
  *) die "spool-release.toml has no valid [release] version" ;;
esac
[ -n "$url" ] || die "spool-release.toml has no spool for $target"
case $url in
  /* | *[!A-Za-z0-9._+/-]* | . | .. | ./* | ../* | */. | */.. | */./* | */../* | *//*)
    die "spool-release.toml names an invalid url: $url"
    ;;
esac
case $sha256 in
  *[!0-9a-f]*) die "spool-release.toml has an invalid sha256: $sha256" ;;
esac
[ ${#sha256} -eq 64 ] || die "spool-release.toml has an invalid sha256: $sha256"
case $size in
  '' | *[!0-9]*) die "spool-release.toml has an invalid size: $size" ;;
esac

say "downloading spool $version"
fetch "$url" "$tmp/spool"
got=$(wc -c < "$tmp/spool" | tr -d ' ')
[ "$got" = "$size" ] || die "the download is $got bytes, but spool-release.toml says $size"
printf '%s  %s\n' "$sha256" "$tmp/spool" | sha256sum -c --quiet - > /dev/null 2>&1 ||
  die "the download's SHA-256 isn't the one that spool-release.toml gives"
chmod 755 "$tmp/spool"

# `curl ... | sh` gives spool a pipe for its standard input, so it asks on the terminal instead.
status=0
if [ -z "$yes" ] && [ ! -t 0 ] && (: < /dev/tty) 2> /dev/null; then
  "$tmp/spool" self install "$@" < /dev/tty || status=$?
else
  "$tmp/spool" self install "$@" || status=$?
fi
exit "$status"
