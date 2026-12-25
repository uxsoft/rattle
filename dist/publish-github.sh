#!/usr/bin/env bash
# Publishes what dist/release-build.sh left in out/dist/ (or $SPOOL_DIST_OUT) to this repository's GitHub
# releases, which spool and spool-init.sh read by default. dist/SCHEMA.md has their layout.
#
#   dist/publish-github.sh [--draft | --dry-run]
#
#   1. toolchain-<x.y.N>: the archive and its manifest, if this toolchain isn't published yet;
#   2. pins-<YYYY>: that manifest again, under its channel and date;
#   3. v<x.y.N>: spool, spool-init.sh and the two manifests. It becomes the latest release, unless a release with
#      a higher number is that already;
#   4. of the v releases, only the newest 30 stay. Toolchains and pins are never deleted.
#
# Each release is a draft until all its files are uploaded, so nobody sees half of one. Until the last edit
# of step 3, everyone still gets the release before. After a failure it can be run again: it deletes the drafts
# that were left, and keeps what is published. Only one run may be at work at a time.
#
#   --draft    stops with the drafts of steps 1 and 3 made, which only the repository's writers can see
#   --dry-run  prints the commands that would change something
#
# It needs gh, with a token that may write the repository's contents.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

keep=30
draft_only=
while [ $# -gt 0 ]; do
  case $1 in
    --draft) draft_only=yes ;;
    --dry-run) SPOOL_GITHUB_DRY_RUN=yes ;;
    *) die "usage: dist/publish-github.sh [--draft | --dry-run]" ;;
  esac
  shift
done
source "$dist/github.sh"
command -v gh > /dev/null || die "gh, GitHub's command line tool, is not installed"

# The number of a release, 0 for none: 57 for v0.2.57.
number_of() { [[ $1 =~ ^v[0-9]+\.[0-9]+\.([0-9]+)$ ]] && echo "${BASH_REMATCH[1]}" || echo 0; }

release=$out/spool-release.toml
manifest=$out/channel-rattle-stable.toml
for file in "$release" "$manifest" "$out/spool-init.sh" "$out/spool-licenses.tar.gz"; do
  [ -f "$file" ] || die "no $file; run dist/release-build.sh first"
done
commit=$(git -C "$root" rev-parse HEAD)
version=$(manifest_value "$release" release version)
[[ $version =~ ^[0-9]+\.[0-9]+\.[1-9][0-9]*$ ]] || die "spool's version is $version, which isn't a release's"
spool=$out/$(manifest_value "$release" package url)
[ "$(sha256sum < "$spool" | cut -d' ' -f1)" = "$(manifest_value "$release" package sha256)" ] ||
  die "$spool isn't the file that spool-release.toml names"
tag=v$version

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/toolchain" "$work/pins" "$work/release"

# Assigned first, here and below: in `[ "$(...)" = ... ]`, a failure would pass for "not published".
state=$(release_state "$tag")
if [ "$state" = published ]; then
  say "$tag is published already"
  exit 0
fi

# make_draft TAG TITLE NOTES [OPTION...] FILES...: makes a draft with the files, in place of any left before.
make_draft() {
  local tag=$1 title=$2 notes=$3
  shift 3
  drop_drafts "$tag"
  gh_do release create "$tag" --repo "$github_repo" --draft --target "$commit" --title "$title" --notes-file "$notes" "$@"
}

disclaimer="This is an unofficial build of a research preview. It isn't affiliated with or endorsed by Anthropic."

# with_url FILE URL: a manifest with another url.
with_url() { sed "s|^url = \".*\"\$|url = \"$2\"|" "$1"; }

toolchain=$(manifest_value "$manifest" toolchain version)
toolchain_tag=toolchain-${toolchain%%+*}
url=$(manifest_value "$manifest" package url)
upstream_commit=$(manifest_value "$manifest" toolchain upstream-commit)
case $url in
  download/*)
    say "the toolchain is still $toolchain"
    cp "$manifest" "$work/release/channel-rattle-stable.toml"
    ;;
  *)
    archive=$out/$url
    [ "$(sha256sum < "$archive" | cut -d' ' -f1)" = "$(manifest_value "$manifest" package sha256)" ] ||
      die "$archive isn't the file that channel-rattle-stable.toml names"
    with_url "$manifest" "download/$toolchain_tag/${archive##*/}" > "$work/toolchain/channel-rattle.toml"
    state=$(release_state "$toolchain_tag")
    if [ "$state" = published ]; then
      # A run that failed after this step. A version names one archive for good, so the published one counts.
      say "$toolchain_tag is published already, so its archive is used"
      fetch_url "$github_releases/download/$toolchain_tag/channel-rattle.toml" "$work/toolchain/channel-rattle.toml" ||
        die "$toolchain_tag has no channel-rattle.toml"
      [ "$(manifest_value "$work/toolchain/channel-rattle.toml" toolchain version)" = "$toolchain" ] ||
        die "$toolchain_tag is another toolchain, not $toolchain"
    else
      cat > "$work/notes.md" << EOF
$disclaimer

The Rattle toolchain $toolchain: the compiler built from [anthropics/rattle]($upstream_repo) at [${upstream_commit:0:9}]($upstream_repo/commit/$upstream_commit), our fork of its library, and coil, from [${commit:0:9}](https://github.com/$github_repo/commit/$commit). spool installs it:

\`\`\`sh
spool toolchain install $toolchain
\`\`\`

The licenses and notices are in the archive, in \`share/licenses/\`.
EOF
      make_draft "$toolchain_tag" "Toolchain $toolchain" "$work/notes.md" --prerelease \
        "$archive" "$archive.sha256" "$work/toolchain/channel-rattle.toml"
      [ -n "$draft_only" ] || gh_do release edit "$toolchain_tag" --repo "$github_repo" --draft=false --prerelease
    fi
    cp "$work/toolchain/channel-rattle.toml" "$work/release/channel-rattle-stable.toml"

    if [ -z "$draft_only" ]; then
      date=$(manifest_value "$work/toolchain/channel-rattle.toml" channel date)
      [[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "the manifest has no valid channel.date"
      pins=pins-${date%%-*}
      pin_file=$work/pins/channel-rattle-stable-$date.toml
      cp "$work/toolchain/channel-rattle.toml" "$pin_file"
      state=$(release_state "$pins")
      if [ "$state" != published ]; then
        echo "The manifests that names such as \`stable-$date\` read, for each date of ${date%%-*} with a new toolchain. spool reads them; there is nothing here to download by hand." > "$work/notes.md"
        make_draft "$pins" "Dated toolchains of ${date%%-*}" "$work/notes.md" --prerelease "$pin_file"
        gh_do release edit "$pins" --repo "$github_repo" --draft=false --prerelease
      else
        # A newer toolchain of the same date replaces the older one (SCHEMA.md), never the other way round.
        pinned=0 status=0
        fetch_url "$github_releases/download/$pins/${pin_file##*/}" "$work/pinned.toml" || status=$?
        case $status in
          0)
            pinned=$(manifest_value "$work/pinned.toml" toolchain version)
            pinned=$(number_of "v${pinned%%+*}")
            ;;
          44) ;; # the first of its date
          *) die "can't read the toolchain of $date" ;;
        esac
        if [ "$(number_of "v${toolchain%%+*}")" -gt "$pinned" ]; then
          gh_do release upload "$pins" --repo "$github_repo" --clobber "$pin_file"
        else
          say "stable-$date names this toolchain or a newer one already"
        fi
      fi
    fi
    ;;
esac

cp "$spool" "$work/release/spool-$target"
(cd "$work/release" && sha256sum "spool-$target" > "spool-$target.sha256")
with_url "$release" "download/$tag/spool-$target" > "$work/release/spool-release.toml"
cp "$out/spool-init.sh" "$out/spool-licenses.tar.gz" "$root/LICENSE" "$work/release/"
cat > "$work/notes.md" << EOF
$disclaimer

Install spool and the latest Rattle toolchain, on x86-64 Linux with AVX2:

\`\`\`sh
curl --proto '=https' --tlsv1.2 -sSfL $github_releases/latest/download/spool-init.sh | sh
\`\`\`

With spool installed, run \`spool self update\` and \`spool update\`.

| | |
|---|---|
| spool | $version |
| Toolchain | [$toolchain]($github_releases/tag/$toolchain_tag) |
| Commit | [${commit:0:9}](https://github.com/$github_repo/commit/$commit) |
| Upstream Rattle | [${upstream_commit:0:9}]($upstream_repo/commit/$upstream_commit) |
EOF
make_draft "$tag" "spool $version" "$work/notes.md" "$work/release"/*
if [ -n "$draft_only" ]; then
  say "left $tag as a draft"
  exit 0
fi

# Prints the tag of the latest release, or nothing if there is none: gh prints the body of a 404 then.
latest_release() {
  local tag
  if tag=$(gh api "repos/$github_repo/releases/latest" --jq .tag_name 2> "$work/error"); then
    echo "$tag"
  elif ! grep -q 'HTTP 404' "$work/error"; then
    die "can't read the latest release: $(cat "$work/error")"
  fi
}

# Only a higher number becomes the latest, whatever the order in which the runs came to be here.
latest=$(latest_release)
if [ "$(number_of "$tag")" -gt "$(number_of "$latest")" ]; then
  gh_do release edit "$tag" --repo "$github_repo" --draft=false --latest
  [ -n "${SPOOL_GITHUB_DRY_RUN:-}" ] || say "published $tag as the latest release (before: ${latest:-none})"
else
  gh_do release edit "$tag" --repo "$github_repo" --draft=false --latest=false
  [ -n "${SPOOL_GITHUB_DRY_RUN:-}" ] || say "published $tag, but $latest is newer and stays the latest"
fi

list=$(release_list) || die "can't list the releases of $github_repo"
latest=$(latest_release)
awk '$2 == "false" && $1 ~ /^v[0-9]+\.[0-9]+\.[0-9]+$/ { print $1 }' <<< "$list" | sort -rV | tail -n +$((keep + 1)) |
  while read -r old; do
    [ "$old" != "$latest" ] || continue
    say "deleting $old, which is older than the $keep releases that are kept"
    gh_do release delete "$old" --repo "$github_repo" --yes --cleanup-tag < /dev/null
  done
