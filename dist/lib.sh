# Shared by the scripts in dist/. Sourced, not run.
# shellcheck shell=bash

# Physical paths throughout, so that comparing them with realpath holds when a parent folder is a link.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
dist=$root/dist
out=$root/out/dist
store=${SPOOL_STORE:-${XDG_CACHE_HOME:-$HOME/.cache}/spool}
pin=$(tr -d '[:space:]' < "$root/tools/UPSTREAM_COMMIT")
base_version=$(tr -d '[:space:]' < "$dist/VERSION")
target=x86_64-unknown-linux-musl
upstream_repo=https://github.com/anthropics/rattle
# The crates that a program without other dependencies links, in the order the compiler wants them.
std_crates=(core os access heap global alloc std)

say() { printf '[%s %(%F %T)T] %s\n' "${0##*/}" -1 "$*" >&2; }
die() {
  say "error: $*"
  exit 1
}

# spool used to be called rattleup. A RATTLEUP_* variable would now be ignored without a word, so one that is
# set stops the script, as in tools/toolchain.sh.
old_names=()
for name in $(compgen -e); do
  if [[ $name == RATTLEUP_* ]]; then old_names+=("$name (now ${name/#RATTLEUP_/SPOOL_})"); fi
done
[ ${#old_names[@]} -eq 0 ] ||
  die "spool used to be called rattleup, and reads only SPOOL_* variables now; rename or unset ${old_names[*]}"

# The pinned Bazelisk that tools/toolchain.sh links. It reads .bazelversion in the folder that it runs in.
# Descriptor 9 holds a lock on a checkout in the store; the Bazel server that this starts outlives the script,
# so it must not inherit it.
bazel() {
  [ -x "$root/.toolchain/bin/bazel" ] || die "no $root/.toolchain/bin/bazel; run make toolchain"
  "$root/.toolchain/bin/bazel" "$@" 9>&-
}

# Stops the Bazel server of an output base, if one runs, and removes FOLDER, whose output base has read-only
# files. Bazel wants a workspace for any command, so it runs from WORKSPACE.
remove_with_bazel() {
  local folder=$1 base=$2 workspace=$3
  if [ -d "$base" ] && [ -f "$workspace/MODULE.bazel" ]; then
    (cd "$workspace" && bazel --output_base="$base" shutdown) 2> /dev/null || true
  fi
  if [ -e "$folder" ]; then
    chmod -R u+w "$folder" 2> /dev/null || true
    rm -rf "$folder"
  fi
}

# Times the steps of a script: `step NAME` ends the previous step and starts NAME; `step` alone ends it.
# The times go to $timings as "NAME<TAB>SECONDS" lines.
timings=${timings:-/dev/null}
step_name='' step_start=0
step() {
  if [ -n "$step_name" ]; then
    local took=$((SECONDS - step_start))
    printf '%s\t%s\n' "$step_name" "$took" >> "$timings"
    say "done: $step_name ($(duration "$took"))"
  fi
  step_name=${1:-} step_start=$SECONDS
  [ -z "$step_name" ] || say "step: $step_name"
}
duration() { printf '%dh %02dm %02ds' $(($1 / 3600)) $(($1 % 3600 / 60)) $(($1 % 60)); }

# Prints a toolchain's version: VERSION+SHORT for stable, VERSION-nightly.YYYYMMDD+SHORT for nightly.
version_of() {
  local channel=$1 commit=$2 date=$3
  case $channel in
    stable) echo "$base_version+${commit:0:9}" ;;
    nightly) echo "$base_version-nightly.${date//-/}+${commit:0:9}" ;;
    *) die "unknown channel '$channel'; it is stable or nightly" ;;
  esac
}

package_name() { echo "rattle-$1-$target"; }

# Prints the value of KEY in TABLE of a channel manifest, for the files that build-package.sh writes.
manifest_value() {
  local file=$1 table=$2 key=$3
  awk -v table="[$table]" -v key="$key" '
    /^\[/ { inside = ($0 == table || $0 == "[" table "]") }
    inside && $1 == key && $2 == "=" { value = $3; gsub(/"/, "", value); print value; exit }
  ' "$file"
}
