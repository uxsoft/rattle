#!/usr/bin/env bash
# Tests publishing to GitHub's releases and installing from them, without GitHub: dist/publish-github.sh runs with
# a fake gh that keeps releases in a folder, and spool-init.sh and spool run with a fake curl that serves that
# folder at the URLs that GitHub would.
#
#   dist/test-github.sh [spool binary]    default: the one that dist/build-spool.sh wrote in out/dist/
#
# The toolchain is a fake package, as in test-init.sh. Every spool here is the same binary, with bytes added at
# its end, so it always says the version that was compiled in. Set SPOOL_KEEP=1 to keep the folder.
# SPOOL_TEST_PATH is as in test-init.sh.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

built_version=$(spool_version)
built=$(realpath "${1:-$out/spool/$built_version/$target/spool}")
[ -f "$built" ] || die "no $built; run dist/build-spool.sh (make dist-spool), or name a spool binary"
for tool in tar zstd sha256sum; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done

tmp=$(realpath "$(mktemp -d "${TMPDIR:-/tmp}/spool-github.XXXXXX")")
trap 'if [ -n "${SPOOL_KEEP:-}" ]; then say "kept $tmp"; else rm -rf "$tmp"; fi' EXIT
start=$SECONDS
checks=0
check() {
  local what=$1
  shift
  if "$@"; then checks=$((checks + 1)); else die "failed: $what"; fi
}
contains() { [[ $1 == *"$2"* ]]; }

# The fake GitHub: releases/<tag>/ has a release's files and .draft and .prerelease, and `latest` names a tag.
hub=$tmp/hub
bin=$tmp/bin
mkdir -p "$hub/releases" "$bin"
touch "$hub/latest"
cat > "$bin/gh" << EOF
#!/usr/bin/env bash
set -euo pipefail
hub=$hub
EOF
cat >> "$bin/gh" << 'EOF'
echo "$*" >> "$hub/log"
if [ -e "$hub/fail" ] && [[ "$*" == $(cat "$hub/fail") ]]; then echo "HTTP 500" >&2; exit 1; fi
case "$1 $2" in
  "api --paginate")
    for dir in "$hub"/releases/*/; do
      [ -d "$dir" ] || continue
      tag=$(basename "$dir")
      if [[ $5 == *.draft\ and* ]]; then
        if [ "$(cat "$dir/.draft")" = true ] && [[ $5 == *"\"$tag\""* ]]; then echo "$tag"; fi
      else
        echo "$tag $(cat "$dir/.draft") $(cat "$dir/.prerelease")"
      fi
    done ;;
  "api --method") rm -r "$hub/releases/${4##*/}" ;;
  "api repos/"*"/releases/latest")
    [ -s "$hub/latest" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$hub/latest" ;;
  "release create" | "release edit" | "release upload" | "release delete")
    verb=$2 tag=$3 dir=$hub/releases/$3
    shift 3
    files=() draft= prerelease= latest=
    while [ $# -gt 0 ]; do
      case $1 in
        --repo | --target | --title | --notes-file) shift ;;
        --draft) draft=true ;;
        --draft=false) draft=false ;;
        --prerelease) prerelease=true ;;
        --latest) latest=true ;;
        --latest=false | --clobber | --yes | --cleanup-tag) ;;
        -*) echo "fake gh: unknown option $1" >&2; exit 2 ;;
        *) files+=("$1") ;;
      esac
      shift
    done
    if [ "$verb" = create ]; then
      mkdir "$dir"
      echo "${draft:-false}" > "$dir/.draft"
      echo "${prerelease:-false}" > "$dir/.prerelease"
    fi
    if [ "$verb" = delete ]; then rm -r "$dir"; exit; fi
    if [ ${#files[@]} -gt 0 ]; then cp "${files[@]}" "$dir/"; fi
    if [ "$verb" = edit ]; then
      [ -z "$draft" ] || echo "$draft" > "$dir/.draft"
      [ -z "$prerelease" ] || echo "$prerelease" > "$dir/.prerelease"
      [ -z "$latest" ] || echo "$tag" > "$hub/latest"
    fi ;;
  *) echo "fake gh: $*" >&2; exit 2 ;;
esac
EOF
cat > "$bin/curl" << EOF
#!/usr/bin/env bash
set -euo pipefail
hub=$hub
EOF
cat >> "$bin/curl" << 'EOF'
output=/dev/stdout format= fail=
while [ $# -gt 1 ]; do
  case $1 in
    -o) output=$2; shift ;;
    -w) format=$2; shift ;;
    --proto | --proto-redir | --max-filesize | --retry) shift ;;
    -f*) fail=yes ;;
  esac
  shift
done
echo "$1" >> "$hub/urls"
path=${1#https://github.com/uxsoft/rattle/releases/}
[ "$path" != "$1" ] || { echo "curl: (6) Could not resolve host: $1" >&2; exit 6; }
path=${path//%2B/+}
case $path in
  latest/download/*) file=$hub/releases/$(cat "$hub/latest")/${path##*/} ;;
  download/*) file=$hub/releases/${path#download/} ;;
  *) file= ;;
esac
code=404
if [ -f "$file" ] && [ "$(cat "$(dirname "$file")/.draft")" = false ]; then code=200; fi
if [ "$code" = 404 ] && [ -n "$fail" ]; then echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; fi
if [ "$code" = 200 ]; then cat "$file" > "$output"; fi
[ -z "$format" ] || printf '%s' "$code"
# Something that happens once, right after a manifest was served.
if [[ $path == latest/download/channel-* ]] && [ -e "$hub/after-manifest" ]; then
  mv "$hub/after-manifest" "$hub/ran"
  bash "$hub/ran" > /dev/null 2>&1
fi
EOF
chmod +x "$bin/gh" "$bin/curl"

out=$tmp/out
export SPOOL_DIST_OUT=$out SPOOL_GITHUB_REPO=uxsoft/rattle
unset SPOOL_DIST_SERVER

# release N [TOOLCHAIN]: fills out/dist as release-build.sh does for release 0.2.N: with a new fake toolchain whose
# rattle says TOOLCHAIN, or with the published toolchain's manifest.
release() {
  local number=$1 toolchain=${2:-} version package dir
  rm -rf "$out"
  mkdir -p "$out"
  cp "$built" "$tmp/spool-$number"
  printf '\n# %s\n' "$number" >> "$tmp/spool-$number"
  stage_spool "$tmp/spool-$number" "0.2.$number"
  echo "notices" > "$out/spool-licenses.tar.gz"
  if [ -z "$toolchain" ]; then
    cp "$hub/releases/$(cat "$hub/latest")/channel-rattle-stable.toml" "$out/"
    return
  fi
  version=0.2.$number+000000000.std.111111111
  package=rattle-$version-$target
  dir=$out/rattle/$version
  mkdir -p "$tmp/pkg-$number/$package/bin" "$dir"
  printf '#!/bin/sh\necho "rattle %s"\n' "$toolchain" > "$tmp/pkg-$number/$package/bin/rattle"
  chmod 755 "$tmp/pkg-$number/$package/bin/rattle"
  tar --owner=0 --group=0 -C "$tmp/pkg-$number" -cf - "$package" | zstd -q -o "$dir/$package.tar.zst"
  (cd "$dir" && sha256sum "$package.tar.zst" > "$package.tar.zst.sha256")
  cat > "$out/channel-rattle-stable.toml" << EOF
[manifest]
schema = 1

[channel]
name = "stable"
date = "${3:-2026-12-25}"

[toolchain]
version = "$version"
upstream-repo = "$upstream_repo"
upstream-commit = "0000000000000000000000000000000000000000"

[build]
key = "$toolchain"
commit = "0000000000000000000000000000000000000000"

[[package]]
target = "$target"
url = "rattle/$version/$package.tar.zst"
sha256 = "$(cut -d' ' -f1 "$dir/$package.tar.zst.sha256")"
size = $(stat -c %s "$dir/$package.tar.zst")
EOF
}
publish() { PATH=$bin:$PATH "$dist/publish-github.sh" "$@"; }
releases() { (cd "$hub/releases" && ls); }
latest() { cat "$hub/latest"; }

home=$tmp/home
mkdir "$home"
as() { env -i HOME="$home" PATH="$bin:${SPOOL_TEST_PATH:-/usr/bin:/bin}" "$@" < /dev/null; }
spool=$home/.spool/bin/spool
rattle_says() { as "$home/.spool/bin/rattle"; }

step "drafts and dry runs"
release 20 one
publish --dry-run
check "a dry run makes nothing" [ -z "$(releases)" ]
publish --draft
check "--draft leaves drafts only" [ "$(cat "$hub"/releases/*/.draft | sort -u)" = true ]
check "of the toolchain and spool" [ "$(releases | xargs)" = "toolchain-0.2.20 v0.2.20" ]
check "and no latest release" [ -z "$(latest)" ]

step "a failed upload"
echo 'release create v0.2.20 *' > "$hub/fail"
if publish; then die "publishing went on after a failure"; fi
rm "$hub/fail"
check "a failed run leaves the latest release alone" [ -z "$(latest)" ]
check "the toolchain is out already" [ "$(cat "$hub/releases/toolchain-0.2.20/.draft")" = false ]
archive_before=$(cat "$hub"/releases/toolchain-0.2.20/*.zst | sha256sum)
release 20 one-rebuilt
publish
check "a second run finishes the release" [ "$(latest)" = v0.2.20 ]
check "with the archive that was published first" [ "$(cat "$hub"/releases/toolchain-0.2.20/*.zst | sha256sum)" = "$archive_before" ]
check "only v releases aren't prereleases" [ "$(cd "$hub/releases" && grep -l false ./*/.prerelease)" = ./v0.2.20/.prerelease ]
calls=$(grep -c '^release' "$hub/log")
publish
check "a third run changes nothing" [ "$(grep -c '^release' "$hub/log")" = "$calls" ]

step "install"
as sh -c 'curl -sSfL https://github.com/uxsoft/rattle/releases/latest/download/spool-init.sh | sh -s -- -y'
check "rattle runs through the proxy" [ "$(rattle_says)" = "rattle one" ]
check "bin/spool is the release's" cmp -s "$spool" "$tmp/spool-20"
check "the default server isn't written to settings.toml" [ -z "$(grep dist-server "$home/.spool/settings.toml")" ]
check "spool show names the default server" contains "$(as "$spool" show)" "https://github.com/uxsoft/rattle/releases (from built-in default)"

step "a release with the same toolchain"
release 21
publish
check "it is the latest" [ "$(latest)" = v0.2.21 ]
check "it has no toolchain of its own" [ ! -e "$hub/releases/toolchain-0.2.21" ]
: > "$hub/urls"
check "spool update finds stable up to date" contains "$(as "$spool" update 2>&1)" "up to date"
check "and downloads no archive" [ "$(grep -c 'tar.zst' "$hub/urls")" = 0 ]
check "spool self update updates" contains "$(as "$spool" self update 2>&1)" "updated spool: $built_version -> 0.2.21"
check "to the new binary" cmp -s "$spool" "$tmp/spool-21"

step "a release with a new toolchain, and pins"
release 22 two 2027-01-02
publish
check "spool update updates" contains "$(as "$spool" update 2>&1)" "0.2.22+"
check "to the new toolchain" [ "$(rattle_says)" = "rattle two" ]
as "$spool" toolchain install stable-2026-12-25
check "a date of last year is installed" [ "$(as "$spool" run stable-2026-12-25 rattle)" = "rattle one" ]
as "$spool" toolchain install stable-2027-01-02
check "a date of this year is installed" [ "$(as "$spool" run stable-2027-01-02 rattle)" = "rattle two" ]
as "$spool" toolchain install 0.2.20+000000000.std.111111111
check "a version is installed" [ "$(as "$spool" run 0.2.20+000000000.std.111111111 rattle)" = "rattle one" ]
status=0
text=$(as "$spool" toolchain install stable-2026-12-24 2>&1) || status=$?
check "a date without a build is refused" [ "$status" = 1 ]
check "and says so" contains "$text" "the dist server has no toolchain \`stable-2026-12-24\`"
status=0
text=$(as "$spool" toolchain install nightly 2>&1) || status=$?
check "nightly, which isn't published, is refused" contains "$text" "the dist server has no toolchain \`nightly\`"

step "a release between a manifest and its archive"
release 23 three
publish
release 24 four
{
  echo "export PATH=$bin:\$PATH SPOOL_DIST_OUT=$out SPOOL_GITHUB_REPO=uxsoft/rattle"
  echo "$dist/publish-github.sh"
} > "$hub/after-manifest"
as "$spool" update
check "the next release came out meanwhile" [ "$(latest)" = v0.2.24 ]
check "the toolchain is the one that the manifest named" [ "$(rattle_says)" = "rattle three" ]
as "$spool" update
check "and the next update gets the next" [ "$(rattle_says)" = "rattle four" ]

step "an older commit after a newer one"
release 19 zero
publish
check "it is published" [ "$(cat "$hub/releases/v0.2.19/.draft")" = false ]
check "but isn't the latest" [ "$(latest)" = v0.2.24 ]

step "pruning"
for number in $(seq 25 52); do
  release "$number"
  publish 2> /dev/null
done
check "30 v releases stay" [ "$(releases | grep -c '^v')" = 30 ]
check "the newest ones" [ "$(releases | grep '^v' | sort -V | head -1)" = v0.2.23 ]
check "and every toolchain" [ "$(releases | grep -c '^toolchain-')" = 5 ]
check "a pin of a pruned release still installs" as "$spool" toolchain install 0.2.19+000000000.std.111111111
step

say "GitHub test passed: $checks checks in $(duration $((SECONDS - start)))"
