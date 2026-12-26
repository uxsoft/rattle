#!/usr/bin/env bash
# Builds the first coil, with nothing but the bootstrapped rattle and cc: std's code from std/library/, then coil's
# crates, unproved, at O3 since it hashes gigabytes. It prints the coil's path.
#
#   tools/first-coil.sh
#
# This coil proves the library (tools/dev-toolchain.sh) and then builds this repository, coil included, with proofs
# (tools/coil.sh). It has no verdict and is never packaged: dist/ ships the coil that it builds.
#
# It is kept in .toolchain/first-coil/ until one of its sources, the compiler or this script changes. It needs
# .toolchain/rattle-std (std/fork.sh tree).
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"

module=$root/.toolchain/rattle-std/rattle
rattle=$module/build/rattle
dir=$root/.toolchain/first-coil
[ -x "$rattle" ] || die "no $rattle; run make toolchain"
command -v cc > /dev/null || die "cc is not installed"
mkdir -p "$dir"

# deps CRATE: the crates that it names, `core` first. The library's are in std/crates.toml, ours in each Coil.toml.
declare -A deps_of below_of root_of
std_names=()
while IFS=$'\t' read -r name deps; do
  std_names+=("$name")
  [ "$name" = core ] || deps="core $deps"
  deps_of[$name]=$deps root_of[$name]=library/$name/src/lib.rt
done < <(awk -F' = ' '
  function put() { if (name != "" && shipped) print name "\t" deps }
  /^\[\[crate\]\]/ { put(); name = deps = ""; shipped = 0 }
  $1 == "name" { gsub(/"/, "", $2); name = $2 }
  $1 == "shipped" { shipped = ($2 == "true") }
  $1 == "deps" { gsub(/[\[\]",]/, " ", $2); deps = $2 }
  END { put() }' "$root/std/crates.toml")
[ ${#std_names[@]} -eq ${#std_crates[@]} ] || die "std/crates.toml doesn't name the ${#std_crates[@]} crates that ship"

ours=()
visit() {
  local name=$1 dep manifest=$root/crates/$1/Coil.toml
  [ -z "${root_of[$name]:-}" ] || return 0
  [ -f "$manifest" ] || die "no $manifest"
  local deps=()
  mapfile -t deps < <(sed -n '/^\[dependencies\]/,/^\[/ s/^\([a-z0-9_]*\) = .*/\1/p' "$manifest")
  for dep in "${deps[@]}"; do visit "$dep"; done
  deps_of[$name]="core ${deps[*]} std"
  root_of[$name]=crates/$name/src/lib.rt
  [ "$name" != coil ] || root_of[$name]=crates/$name/src/main.rt
  ours+=("$name")
}
visit coil

folders=()
for name in "${std_names[@]}"; do folders+=("std/library/$name/src"); done
for name in "${ours[@]}"; do folders+=("crates/$name/src" "crates/$name/Coil.toml"); done
sources_key() {
  {
    sha256sum < "$rattle"
    (cd "$root" && find -L "${folders[@]}" std/crates.toml tools/first-coil.sh -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
  } | sha256sum | cut -d' ' -f1
}

exec 8> "$dir/lock"
flock 8
key=$(sources_key)
if [ -x "$dir/coil" ] && [ "$(cat "$dir/key" 2> /dev/null)" = "$key" ]; then
  echo "$dir/coil"
  exit 0
fi
say "building the first coil from ${#std_names[@]} crates of std and ${#ours[@]} of ours, unproved"
start=$SECONDS
work=$dir/work
rm -rf "$work" "$dir/key"
mkdir "$work"

# What is below each crate, each after those below it: the order that a link wants.
for name in "${std_names[@]}" "${ours[@]}"; do
  below=
  for dep in ${deps_of[$name]}; do
    for other in ${below_of[$dep]} "$dep"; do
      [[ " $below " == *" $other "* ]] || below+=" $other"
    done
  done
  below_of[$name]=$below
done

# step CRATE STEP ARGUMENT..: run where the crate's root is, so that messages have the paths of any other build.
step_of() {
  local name=$1 step=$2 folder=$root library=()
  shift 2
  if [[ ${root_of[$name]} == library/* ]]; then folder=$module library=(--library-crates "$name"); fi
  (cd "$folder" && env -i "$rattle" "$step" --crate-name "$name" "${library[@]}" "$@") 8>&-
}
interfaces() {
  local dep
  for dep in ${deps_of[$1]}; do printf '%s\n' --interface "$work/$dep.rti" --codegen-interface "$work/$dep.rtc"; done
}
compile() {
  local name=$1 options=()
  mapfile -t options < <(interfaces "$name")
  step_of "$name" bodies --threads 1 --output "$work/$name.rtb" "${options[@]}" "${root_of[$name]}"
}
optimize() {
  local name=$1 below=() other
  for other in ${below_of[$name]}; do below+=("$work/$other.rtb"); done
  step_of "$name" object --threads 2 --output "$work/$name.rts" "$work/$name.rtb" "${below[@]}" -O3
}
# in_parallel FUNCTION CRATE..: fails if one of them does.
in_parallel() {
  local function=$1 name job jobs=() failed=0
  shift
  for name in "$@"; do
    while [ "$(jobs -rp | wc -l)" -ge "$(nproc)" ]; do wait -n || true; done
    "$function" "$name" &
    jobs+=($!)
  done
  for job in "${jobs[@]}"; do wait "$job" || failed=1; done
  [ "$failed" = 0 ] || die "the first coil doesn't compile"
}

all=("${std_names[@]}" "${ours[@]}")
for name in "${all[@]}"; do
  mapfile -t options < <(interfaces "$name")
  step_of "$name" interface --threads 1 --output "$work/$name.rti" --codegen-output "$work/$name.rtc" "${options[@]}" "${root_of[$name]}" ||
    die "the first coil doesn't compile"
done
in_parallel compile "${all[@]}"
in_parallel optimize "${all[@]}"

objects=()
for name in ${below_of[coil]} coil; do objects+=("$work/$name.rts"); done
step_of coil imports --threads 1 --output "$work/imports.o" "${objects[@]}"
cc "$work/imports.o" -o "$work/image"
step_of coil link --unproved --threads 1 --output "$work/coil" --image "$work/image" "${objects[@]}"
chmod +x "$work/coil"
[ "$("$work/coil" --version)" = "coil $(coil_version)" ] || die "the first coil doesn't run"
now=$(sources_key)
[ "$now" = "$key" ] || die "a source of the first coil changed while it was built; run it again"
mv -f "$work/coil" "$dir/coil"
echo "$key" > "$dir/key"
rm -rf "$work"
say "built $dir/coil in $((SECONDS - start)) s"
echo "$dir/coil"
