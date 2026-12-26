#!/usr/bin/env bash
# Builds upstream's formatter, rattle-format, from the checkout's sources with one unproved `rattle build`, as
# upstream's own Bazel target is unproved. At -O3, which formats the same and faster (docs/bazel-removal.md,
# "Packages without Bazel").
#
#   tools/format.sh TOOLCHAIN OUTPUT
#
# TOOLCHAIN is a folder with bin/rattle and the library's code in lib/rattle/, as a package has them. The crates and
# what each depends on are read from the checkout's BUILD files, as upstream's bootstrap/steps.sh does, so a rebase
# needs no change here. The checkout is .toolchain/rattle-std's, or that of the module root in SPOOL_MODULE, and is never
# written to.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"

[ $# -eq 2 ] || die "usage: tools/format.sh TOOLCHAIN OUTPUT"
toolchain=$(realpath "$1") output=$(realpath -m "$2")
module=${SPOOL_MODULE:-$root/.toolchain/rattle-std/rattle}
cd "$module"

# A crate is named by its Bazel label, without the leading slashes.
name() { echo "${1##*[/:]}"; }
dependencies() { sed -En 's|^ *(deps = \[)?"//([^"]*).*|\2|p' "${1%:*}/BUILD.bazel" | sort -u; }

declare -A seen
arguments=()
for crate in "${std_crates[@]}"; do arguments+=("$crate=$toolchain/lib/rattle/$crate.rti"); done
visit() {
  local crate=$1 dependency below=core file files=()
  [ -z "${seen[$crate]:-}" ] || return 0
  seen[$crate]=yes
  [ -f "${crate%:*}/BUILD.bazel" ] || die "upstream has no crate $crate"
  for dependency in $(dependencies "$crate"); do
    case $dependency in
      library/*) ;;
      *) visit "$dependency" ;;
    esac
    below+=,$(name "$dependency")
  done
  for file in "${crate%:*}"/src/{lib,main}.rt; do [ ! -f "$file" ] || files+=("$file"); done
  [ ${#files[@]} -eq 1 ] || die "upstream's crate $crate has no root, or two"
  arguments+=("$(name "$crate")=${files[0]},$below")
}
visit tools/format/cli:rattle_format

mkdir -p "$(dirname "$output")"
env -i "$toolchain/bin/rattle" build --unproved -O3 --crate-name rattle_format --threads "$(nproc)" --output "$output.new" "${arguments[@]}"
chmod 755 "$output.new"
mv -f "$output.new" "$output"
