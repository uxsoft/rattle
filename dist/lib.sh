# Shared by the scripts in dist/. Sourced, not run.
# shellcheck shell=bash

# Physical paths throughout, so that comparing them with realpath holds when a parent folder is a link.
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
dist=$root/dist
# Where the build scripts write a dist root's files, and where publish-local.sh reads them. The e2e test
# points it at a folder of its own.
out=${SPOOL_DIST_OUT:-$root/out/dist}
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

# Prints a toolchain's version: VERSION+SHORT.std.REV for stable, VERSION-nightly.YYYYMMDD+SHORT.std.REV for
# nightly. REV is `std/fork.sh rev`, which names the fork's changes to the library (std/FORK.md).
version_of() {
  local channel=$1 commit=$2 date=$3 rev=$4
  case $channel in
    stable) echo "$base_version+${commit:0:9}.std.$rev" ;;
    nightly) echo "$base_version-nightly.${date//-/}+${commit:0:9}.std.$rev" ;;
    *) die "unknown channel '$channel'; it is stable or nightly" ;;
  esac
}

package_name() { echo "rattle-$1-$target"; }

# spool's own version: VERSION in crates/spool/src/main.rt, as `spool --version` prints it.
spool_version() {
  sed -n 's/^pub const VERSION: &str = "\(.*\)";$/\1/p' "$root/crates/spool/src/main.rt"
}

# coil's own version: VERSION in crates/coil/src/main.rt, as `coil --version` prints it.
coil_version() {
  sed -n 's/^pub const VERSION: &str = "\(.*\)";$/\1/p' "$root/crates/coil/src/main.rt"
}

# The Bazel output base of the static release builds (spool, and the coil that packages ship), apart from the
# one that `make build` uses, since the musl platform builds antt and the crates again. It is kept between
# runs; a caller shuts its server down with stop_static.
static_base=$root/out/work/release/bazel
static_flags=(--platforms=//dist:linux_musl --symlink_prefix=/)

# build_static LABEL: builds a rattle_binary for //dist:linux_musl at the root of this repository, and prints
# the binary's path. It refuses one that wants a dynamic loader or shared libraries, since it must run on any
# x86-64 Linux whatever its libc, and one with no verdict or with other axioms than crates/sys/axioms.txt lists.
# No bazel-* links: those in the checkout belong to `make build`.
build_static() {
  local label=$1 file execroot binary axioms
  command -v readelf > /dev/null || die "readelf is not installed"
  # The output base that build-spool.sh used before this one, which nothing reads any more: gigabytes of a
  # musl build of antt and the crates. It goes once, its server stopped first.
  remove_with_bazel "$root/out/work/spool" "$root/out/work/spool/bazel" "$root" >&2
  mkdir -p "$static_base"
  (cd "$root" && bazel --output_base="$static_base" build "${static_flags[@]}" "$label" >&2)
  file=$(cd "$root" && bazel --output_base="$static_base" cquery "${static_flags[@]}" --output=files "$label" 2> /dev/null)
  # A proved binary comes with the list of the axioms that its verdict takes.
  axioms=$(grep '\.verdict\.axioms$' <<< "$file" || true)
  file=$(grep -v '\.verdict\.axioms$' <<< "$file")
  execroot=$(cd "$root" && bazel --output_base="$static_base" info "${static_flags[@]}" execution_root 2> /dev/null)
  binary=$execroot/$file
  [ -f "$binary" ] || die "no $binary"
  [ -n "$axioms" ] || die "$label has no verdict"
  "$root/tools/test-axioms.sh" "$root/crates/sys/axioms.txt" "$binary" "$execroot/$axioms" >&2 \
    || die "$label trusts something else than crates/sys/axioms.txt"
  if readelf -lW "$binary" | grep -q 'INTERP'; then die "$binary asks for a dynamic loader"; fi
  if readelf -dW "$binary" | grep -q '(NEEDED)'; then die "$binary needs shared libraries"; fi
  echo "$binary"
}

# Shuts down the server of the static builds' output base, if one runs.
stop_static() {
  if [ -d "$static_base" ]; then (cd "$root" && bazel --output_base="$static_base" shutdown) 2> /dev/null || true; fi
}

# ensure_notices CHECKOUT: upstream's bootstrap/notices.sh collects the notices of everything that is linked into
# rattle and antt, musl and the Rust crates among them, in CHECKOUT/rattle/build/notices. They have to go
# wherever those go. It needs the network the first time.
ensure_notices() {
  local checkout=$1 script
  [ ! -f "$checkout/rattle/build/notices/README.md" ] || return 0
  say "collecting the notices of what is linked into the compiler"
  # The script asks crates.io for each crate anew, which fails once a locked version is yanked. The locked ones
  # are unpacked in Cargo's registry by then, so it looks there first. The checkout itself is never edited.
  script=$(sed -e "s|^cd \"\$(dirname \"\$0\")/..\"\$|cd '$checkout/rattle'|" \
    -e 's|^  local manifest license files$|&\n  manifest=$(find "${CARGO_HOME:-$HOME/.cargo}/registry/src" -mindepth 3 -maxdepth 3 -path "*/$1-$2/Cargo.toml" -print -quit)|' \
    -e 's/^  manifest=$(cargo metadata/  [ -n "$manifest" ] || manifest=$(cargo metadata/' \
    "$checkout/rattle/bootstrap/notices.sh")
  [[ $script == *"cd '$checkout/rattle'"* && $script == *'-print -quit)'* && $script == *'[ -n "$manifest" ] ||'* ]] ||
    die "upstream's bootstrap/notices.sh has changed; look at ensure_notices in dist/lib.sh"
  # Nothing is compiled, so a compiler wrapper in the user's Cargo settings, such as sccache, stays out of it.
  (cd "$root" && RUSTC_WRAPPER='' RUSTC_WORKSPACE_WRAPPER='' mise exec -- bash -c "$script" notices.sh >&2 9>&-) || die "bootstrap/notices.sh failed"
}

# What coil links a static program that calls C with (`[profile.release] static`), from the target of musl in the
# Rust that mise.toml pins: musl's libc and its start files, which are the same bytes on every machine.
musl_files=(crt1.o crti.o crtn.o libc.a)
# Prints the folder that has them.
musl_folder() {
  local sysroot folder file
  sysroot=$(mise exec -C "$root" -- rustc --print sysroot 9>&-) || die "the pinned Rust doesn't run; run make toolchain"
  folder=$sysroot/lib/rustlib/$target/lib/self-contained
  for file in "${musl_files[@]}"; do
    [ -s "$folder/$file" ] || die "the pinned Rust has no $folder/$file; run make toolchain"
  done
  echo "$folder"
}

# package_key COIL: prints the sha256 of all that goes into the stable package: the pin, dist/VERSION, the
# packaging scripts, package.filter, the overlay, the record template, the static coil in the file COIL, the
# compiler and AnTT, musl's files, and the fork of the library in std/ with the scripts that rebuild its compiler.
# test-e2e.sh caches packages by it, and release-build.sh finds with it whether the published toolchain is
# still the current one. It needs the compiler in the store.
package_key() {
  local coil=$1 upstream=$store/upstream/$pin compiler musl
  compiler=$upstream/rattle/build/rattle
  if "$root/std/fork.sh" logic-changed; then
    compiler=$("$root/tools/std-compiler.sh")/rattle/build/rattle
  fi
  musl=$(musl_folder)
  {
    echo "$pin"
    # A package with a compiler rebuilt by force (dist/build-package.sh) isn't the usual one.
    echo "std-rebuild=${SPOOL_STD_REBUILD:+yes}"
    sha256sum < "$coil"
    sha256sum < "$compiler"
    sha256sum < "$upstream/rattle/build/cargo/release/antt"
    (cd "$dist" && find VERSION build-package.sh lib.sh package.filter overlay templates/record -type f -print0 |
      LC_ALL=C sort -z | xargs -0 sha256sum)
    (cd "$musl" && sha256sum "${musl_files[@]}")
    # The fork, links as links, and the scripts that build its compiler when it changes the logic.
    (cd "$root" && find std tools/lib.sh tools/std-compiler.sh \( -type f -o -type l \) -print0 | LC_ALL=C sort -z |
      while IFS= read -r -d '' file; do
        if [ -L "$file" ]; then printf '%s -> %s\n' "$file" "$(readlink "$file")"; else sha256sum "$file"; fi
      done)
  } | sha256sum | cut -d' ' -f1
}

# stage_spool BINARY VERSION: puts spool's binary in $out as SCHEMA.md lays it out, with its .sha256, the
# release manifest that names it, and spool-init.sh beside them.
stage_spool() {
  local binary=$1 version=$2
  [[ $version =~ ^[0-9][0-9A-Za-z.+-]*$ ]] || die "'$version' isn't a version"
  local url=spool/$version/$target/spool sha256 size
  mkdir -p "$out/${url%/*}"
  install -m 755 "$binary" "$out/$url.tmp"
  mv "$out/$url.tmp" "$out/$url"
  (cd "$out/${url%/*}" && sha256sum spool > spool.sha256)
  sha256=$(cut -d' ' -f1 "$out/$url.sha256")
  size=$(stat -c %s "$out/$url")
  printf '%s\n' "# spool release manifest. dist/SCHEMA.md describes it." "[manifest]" "schema = 1" "" "[release]" \
    "version = \"$version\"" "" "[[package]]" "target = \"$target\"" "url = \"$url\"" "sha256 = \"$sha256\"" \
    "size = $size" > "$out/spool-release.toml.tmp"
  mv "$out/spool-release.toml.tmp" "$out/spool-release.toml"
  install -m 755 "$dist/spool-init.sh" "$out/spool-init.sh"
}

# Prints the value of KEY in TABLE of a channel manifest, for the files that build-package.sh writes.
manifest_value() {
  local file=$1 table=$2 key=$3
  awk -v table="[$table]" -v key="$key" '
    /^\[/ { inside = ($0 == table || $0 == "[" table "]") }
    inside && $1 == key && $2 == "=" { value = $3; gsub(/"/, "", value); print value; exit }
  ' "$file"
}
