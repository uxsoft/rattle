#!/usr/bin/env bash
# The compiler that CI builds releases with: packs the one that this machine bootstrapped, uploads it as a
# GitHub prerelease, and fetches it into a store. dist/README.md, "The compiler artifact", explains it.
#
#   tools/compiler-artifact.sh key            the tag of the release that holds this checkout's compiler
#   tools/compiler-artifact.sh pack DIR       writes <tag>.tar.zst and its .sha256 in DIR
#   tools/compiler-artifact.sh upload         packs and publishes it, unless that release exists, and
#                                             starts the release workflow (make compiler-upload)
#   tools/compiler-artifact.sh fetch          downloads it, checks it and puts it in the store, unless the
#                                             store has a compiler for the key (make compiler-fetch)
#
# The key names what the compiler depends on: the upstream commit in tools/UPSTREAM_COMMIT, the fork's logic if
# std/ changes it (std/fork.sh logic-changed), and `recipe` below. A bootstrap ends in two equal builds, so the
# scripts that run it don't belong in the key. Raise `recipe` when the archive's layout, or how upstream's
# compiler is built, changes on purpose.
#
# The archive has only what this repository's builds read of a bootstrapped checkout (rattle, antt, the call
# table) and the notices of the work in them. Upstream's sources are cloned from upstream.
#
# Environment:
#   SPOOL_STORE           the shared store (see tools/toolchain.sh)
#   SPOOL_ARTIFACT_DIR    `fetch` takes the archive from this folder and downloads nothing
#   SPOOL_GITHUB_REPO     <owner>/<repo>, by default uxsoft/rattle
#   SPOOL_GITHUB_DRY_RUN  if set, `upload` only prints what it would publish
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"
source "$root/dist/github.sh"

recipe=r1
upstream=$store/upstream/$pin

usage() { die "usage: tools/compiler-artifact.sh key | pack DIR | upload | fetch"; }
[ $# -ge 1 ] || usage
for tool in git tar zstd sha256sum curl flock; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done

# This clones upstream at the pin into the store, without bootstrapping it, if the store doesn't have it.
"$root/std/fork.sh" check
"$root/std/fork.sh" rev > /dev/null

tag=compiler-${pin:0:9}
logic_key=
if "$root/std/fork.sh" logic-changed; then
  logic_key=$("$root/std/fork.sh" logic-key)
  tag+=-${logic_key:0:9}
fi
tag+=-$recipe
archive=$tag.tar.zst
# Where tools/std-compiler.sh keeps the compiler that it rebuilt for the fork's logic.
rebuilt=$store/std/$pin-${logic_key:0:9}

have_compiler() {
  [ "$(cat "$upstream.built" 2> /dev/null)" = "$pin" ] && [ -x "$upstream/rattle/build/rattle" ] &&
    [ -x "$upstream/rattle/build/cargo/release/antt" ] || return 1
  [ -z "$logic_key" ] || { [ "$(cat "$rebuilt.built" 2> /dev/null)" = "$logic_key" ] && [ -x "$rebuilt/rattle/build/rattle" ]; }
}

cleanup=()
trap 'if [ ${#cleanup[@]} -gt 0 ]; then rm -rf "${cleanup[@]}"; fi' EXIT

cmd_pack() {
  local dest=$1 work file
  have_compiler || die "the store has no compiler for $tag; run make toolchain"
  # Nothing may bootstrap the checkout again meanwhile.
  exec 9> "$upstream.lock"
  flock --shared 9
  ensure_notices "$upstream"
  mkdir -p "$dest"
  dest=$(realpath "$dest")
  work=$(mktemp -d "$dest/pack.XXXXXX")
  cleanup+=("$work")
  mkdir -p "$work/$tag/upstream/build/cargo/release"
  cp "$upstream/rattle/build/rattle" "$work/$tag/upstream/build/"
  cp "$upstream/rattle/build/cargo/release/antt" "$work/$tag/upstream/build/cargo/release/"
  cp -r "$upstream/rattle/build/notices" "$work/$tag/upstream/build/"
  # The logic's call table, which the bootstrap generates.
  [ -d "$upstream/rattle/build/call-table" ] || die "$upstream/rattle/build has no call-table"
  cp -r "$upstream/rattle/build/call-table" "$work/$tag/upstream/build/"
  if [ -n "$logic_key" ]; then
    mkdir -p "$work/$tag/rebuilt/build"
    cp "$rebuilt/rattle/build/rattle" "$work/$tag/rebuilt/build/"
    cp -r "$rebuilt/rattle/build/call-table" "$work/$tag/rebuilt/build/"
  fi
  cp "$upstream/LICENSE" "$upstream/NOTICE" "$work/$tag/"
  {
    echo "key=$tag"
    echo "upstream-repo=$upstream_repo"
    echo "upstream-commit=$pin"
    echo "logic-key=${logic_key:-none}"
    echo "recipe=$recipe"
    (cd "$work/$tag" && find . -type f \( -name rattle -o -name antt \) -path '*/build/*' -not -path '*/notices/*' |
      sort | while read -r file; do echo "sha256 $(sha256sum "$file")"; done)
  } > "$work/$tag/BUILD-INFO"
  tar --sort=name --mtime="@$(git -C "$upstream" log -1 --format=%ct)" --owner=0 --group=0 --numeric-owner \
    --mode=u+w,go-w -C "$work" -cf - "$tag" | zstd -q -19 -T0 -f -o "$dest/$archive"
  (cd "$dest" && sha256sum "$archive" > "$archive.sha256")
  cp "$work/$tag/BUILD-INFO" "$dest/$tag.BUILD-INFO"
  say "packed $dest/$archive ($(stat -c %s "$dest/$archive") bytes)"
}

# Starts the release workflow on main, which stopped there if this compiler was missing.
start_release() {
  if gh api "repos/$github_repo/contents/.github/workflows/release.yml?ref=main" > /dev/null 2>&1; then
    gh_do workflow run release.yml --repo "$github_repo" --ref main
    say "started the release workflow on main; see https://github.com/$github_repo/actions"
  else
    say "main has no release workflow yet, so none was started"
  fi
}

cmd_upload() {
  local dir state
  command -v gh > /dev/null || die "gh, GitHub's command line tool, is not installed"
  [ -z "$(git -C "$root" status --porcelain -- tools std)" ] ||
    die "tools/ or std/ has changes that aren't committed, so the key would name something else"
  state=$(release_state "$tag")
  if [ "$state" = published ]; then
    say "$tag is published already: $github_releases/tag/$tag"
    # The run that published it may have failed to start the release. If nothing waits, the workflow finds that
    # main's release is published and does nothing.
    start_release
    return
  fi
  have_compiler || "$root/tools/toolchain.sh"
  dir=$root/out/compiler
  rm -rf "$dir"
  cmd_pack "$dir"
  drop_drafts "$tag"
  {
    echo "The Rattle compiler that this repository's CI builds releases with. It isn't meant for users: install spool instead, as the README says."
    echo
    echo "We built it from source at [$upstream_repo](${upstream_repo}/commit/$pin) with \`tools/toolchain.sh\`. It is an unofficial build of a research preview, not affiliated with Anthropic. The licenses and notices are in the archive."
    echo
    echo '```'
    cat "$dir/$tag.BUILD-INFO"
    echo '```'
  } > "$dir/notes.md"
  # A draft first, so that the release is there only once it is whole. A prerelease is never "latest".
  gh_do release create "$tag" --repo "$github_repo" --draft --prerelease --title "Compiler ${tag#compiler-}" \
    --notes-file "$dir/notes.md" "$dir/$archive" "$dir/$archive.sha256"
  gh_do release edit "$tag" --repo "$github_repo" --draft=false --prerelease
  say "published $github_releases/tag/$tag"
  start_release
}

# check_info DIR: the files in the unpacked archive are the ones that its BUILD-INFO names, for this key.
check_info() {
  grep -qxF "key=$tag" "$1/BUILD-INFO" || die "the archive's BUILD-INFO isn't for $tag"
  (cd "$1" && sed -n 's/^sha256 //p' BUILD-INFO | sha256sum --check --quiet --strict) ||
    die "the archive's files aren't the ones that its BUILD-INFO names"
}

# place BUILD CHECKOUT: puts the archive's build/ folder in CHECKOUT/rattle.
place() {
  rm -rf "$2/rattle/build"
  mkdir -p "$2/rattle"
  mv "$1" "$2/rattle/build"
}

cmd_fetch() {
  if have_compiler; then
    say "the store has the compiler for $tag"
    return
  fi
  local work from file
  mkdir -p "$store/upstream" "$store/std"
  work=$(mktemp -d "$store/fetch.XXXXXX")
  cleanup+=("$work")
  if [ -n "${SPOOL_ARTIFACT_DIR:-}" ]; then
    for file in "$archive" "$archive.sha256"; do
      [ -f "$SPOOL_ARTIFACT_DIR/$file" ] || die "no $SPOOL_ARTIFACT_DIR/$file"
      cp "$SPOOL_ARTIFACT_DIR/$file" "$work/"
    done
  else
    from=$github_releases/download/$tag
    say "downloading $from/$archive"
    for file in "$archive.sha256" "$archive"; do
      fetch_url "$from/$file" "$work/$file" ||
        die "there is no compiler for $tag in $github_releases. On the machine that bootstraps it, run \`make compiler-upload\`, which builds it if needed, publishes it and starts the release"
    done
  fi
  [ "$(cut -d' ' -f3- "$work/$archive.sha256")" = "$archive" ] || die "$archive.sha256 is for another file"
  (cd "$work" && sha256sum --check --quiet --strict "$archive.sha256") || die "$archive doesn't match its .sha256"
  zstd -q -dc "$work/$archive" | tar -xf - -C "$work" --no-same-owner
  check_info "$work/$tag"

  exec 9> "$upstream.lock"
  flock 9
  [ "$(git -C "$upstream" rev-parse HEAD)" = "$pin" ] || die "$upstream isn't at $pin"
  place "$work/$tag/upstream/build" "$upstream"
  echo "$pin" > "$upstream.built"
  if [ -n "$logic_key" ]; then
    place "$work/$tag/rebuilt/build" "$rebuilt"
    echo "$logic_key" > "$rebuilt.built"
  fi
  say "put the compiler for $tag in $store"
}

command=$1
shift
case $command in
  key) echo "$tag" ;;
  pack) [ $# -eq 1 ] || usage; cmd_pack "$1" ;;
  upload) cmd_upload ;;
  fetch) cmd_fetch ;;
  *) usage ;;
esac
