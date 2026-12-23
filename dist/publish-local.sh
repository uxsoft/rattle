#!/usr/bin/env bash
# Copies what dist/build-package.sh wrote in out/dist/ into a local dist root, which spool reads with
# SPOOL_DIST_SERVER=file://<dir>.
#
#   dist/publish-local.sh <dir | file:///dir>
#
# Archives go first and manifests last, each manifest by an atomic rename, so a manifest never names an archive
# that isn't there yet. An archive that is already published with another sha256 is refused, never replaced:
# a version names one archive for good. Running it again changes nothing.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

[ $# -eq 1 ] || die "usage: dist/publish-local.sh <dir | file:///dir>"
dest=${1#file://}
# fish and zsh leave a ~ after DIR= alone, and make passes it on, so expand it here.
dest=${dest/#\~/$HOME}
[[ $dest == /* ]] || dest=$PWD/$dest
[ -d "$out/rattle" ] || die "nothing to publish in $out; run dist/build-package.sh first"
mkdir -p "$dest"

shopt -s nullglob
for sum in "$out"/rattle/*/*.tar.zst.sha256; do
  (cd "$(dirname "$sum")" && sha256sum --check --quiet "$(basename "$sum")") || die "$sum doesn't match its archive"
  relative=${sum#"$out"/}
  archive=${relative%.sha256}
  expected=$(cut -d' ' -f1 "$sum")
  mkdir -p "$dest/$(dirname "$archive")"
  if [ -e "$dest/$archive" ]; then
    # Judged by the archive's own bytes, so a run cut off before its .sha256 was in place can be rerun.
    [ "$(sha256sum < "$dest/$archive" | cut -d' ' -f1)" = "$expected" ] ||
      die "$dest/$archive is published with other contents, and a version names one archive for good. If the package changed, raise dist/VERSION and build again."
    if ! cmp -s "$dest/$archive.sha256" "$sum"; then
      cp "$sum" "$dest/$archive.sha256.tmp"
      mv "$dest/$archive.sha256.tmp" "$dest/$archive.sha256"
    fi
    say "already published: $archive"
    continue
  fi
  cp "$out/$archive" "$dest/$archive.tmp"
  cp "$sum" "$dest/$archive.sha256.tmp"
  mv "$dest/$archive.tmp" "$dest/$archive"
  mv "$dest/$archive.sha256.tmp" "$dest/$archive.sha256"
  say "published $archive"
done

# put FILE RELATIVE: copies FILE to $dest/RELATIVE by an atomic rename.
put() {
  local file=$1 relative=$2
  mkdir -p "$(dirname "$dest/$relative")"
  cp "$file" "$dest/$relative.tmp"
  mv "$dest/$relative.tmp" "$dest/$relative"
}

# Each manifest also goes, before the channel's latest, to the paths that pinned names read (SCHEMA.md):
# dist/<date>/channel-rattle-<channel>.toml, which a later build of that date replaces, and
# rattle/<version>/channel-rattle.toml, which is written once, since a version names one archive for good.
# Every manifest is checked before any is written, so a refusal leaves the manifests as they were.
manifests=("$out"/channel-rattle-*.toml)
for manifest in "${manifests[@]}"; do
  url=$(manifest_value "$manifest" package url)
  [ -f "$dest/$url" ] || die "$(basename "$manifest") names $url, which isn't in $dest"
  channel=$(manifest_value "$manifest" channel name)
  date=$(manifest_value "$manifest" channel date)
  version=$(manifest_value "$manifest" toolchain version)
  [[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "$(basename "$manifest") has no valid channel.date"
  [ "$(basename "$manifest")" = "channel-rattle-$channel.toml" ] ||
    die "$(basename "$manifest") says its channel is $channel"
  pinned="rattle/$version/channel-rattle.toml"
  if [ -e "$dest/$pinned" ]; then
    [ "$(manifest_value "$dest/$pinned" package sha256)" = "$(manifest_value "$manifest" package sha256)" ] ||
      die "$dest/$pinned names another archive for $version"
  fi
done

for manifest in "${manifests[@]}"; do
  channel=$(manifest_value "$manifest" channel name)
  date=$(manifest_value "$manifest" channel date)
  version=$(manifest_value "$manifest" toolchain version)
  put "$manifest" "dist/$date/channel-rattle-$channel.toml"
  pinned="rattle/$version/channel-rattle.toml"
  [ -e "$dest/$pinned" ] || put "$manifest" "$pinned"
  put "$manifest" "channel-rattle-$channel.toml"
  say "published $(basename "$manifest") ($version, $date)"
done
say "dist root: file://$dest"
