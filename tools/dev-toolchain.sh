#!/usr/bin/env bash
# Makes the toolchain that coil builds this repository with, laid out as a package is (dist/README.md), and prints its
# folder: the bootstrapped compiler, the library from std/ with its proof results, the logic, musl and rattle-format.
#
#   tools/dev-toolchain.sh [--tree TREE --work DIR [--folder]]
#
# The first coil (tools/first-coil.sh) proves the logic and the library, which takes about four minutes on 24 cores, and
# later only what a change to std/ makes stale. When nothing changed, this only hashes the sources, in half a second.
# No Bazel runs, and nothing comes from a package.
#
#   $SPOOL_STORE/dev/<key>/        a toolchain, named after all that it is made from. Worktrees share it.
#   $SPOOL_STORE/dev/<key>.lock    held while something uses it, or makes it. Those that nothing holds go, but for the
#                                  three used last.
#   $SPOOL_STORE/dev/work/target/  the results of each step, which the toolchains' files are hard links to
#   .toolchain/std/                where coil proves the library: links to std/, to the logic and to work/target/
#   .toolchain/dev                 a link to the toolchain
#
# With both options it makes the toolchain of another tree that std/fork.sh tree made, such as a nightly package's, and
# proves it from nothing: all of the above is then in DIR and DIR/std/ instead, and .toolchain/dev stays. The caller has
# to give the tree the compiler that its logic needs. dist/build-package.sh uses it. With --folder it only lays out
# DIR/std, where coil can work, and prints that: tools/std-test.sh proves the library there with its tests.
#
# It needs .toolchain/rattle-std (std/fork.sh tree), and the pinned Rust of mise for its musl. If std/ has another logic
# than the compiler there was built for, it stops: make std-tree picks or builds that compiler. COIL names another coil to
# use, for when this checkout's is broken.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"
export LC_ALL=C

tree=$root/.toolchain/rattle-std
work= only_folder=
if [ "${5:-}" = --folder ]; then only_folder=1; set -- "${@:1:4}"; fi
if [ $# -gt 0 ]; then
  [ $# -eq 4 ] && [ "$1" = --tree ] && [ "$3" = --work ] || die "usage: tools/dev-toolchain.sh [--tree TREE --work DIR [--folder]]"
  tree=$(realpath "$2") work=$(realpath -m "$4")
fi
module=$tree/rattle
here=${work:-$root/.toolchain}/std
shared=${work:-$store/dev}
[ -x "$module/build/rattle" ] || die "no $module/build/rattle; run make toolchain"

# The compiler refuses any logic but its own, and only toolchain.sh picks one, since building it takes long.
recorded() { sed -n "s/^$1=//p" "$tree/.fork-tree"; }
checkout=$(recorded checkout) compiler=$(recorded compiler-checkout)
if [ -z "$work" ]; then
  [ "${checkout##*/}" = "$pin" ] || die "$root/.toolchain/rattle-std isn't of the pin, $pin; run make toolchain"
  if [ "$compiler" != none ]; then
    logic_key=$("$root/std/fork.sh" logic-key)
    [ "${compiler##*/}" = "$pin-${logic_key:0:9}" ] ||
      die "std/ has another logic than the one that $compiler was built for; run make std-tree"
  elif "$root/std/fork.sh" logic-changed --checkout "$checkout"; then
    die "std/ changes the logic, which needs a compiler of its own; run make std-tree, which builds it (about 45 minutes, once)"
  fi
fi
coil=${COIL:-}
[ -n "$coil" ] || coil=$("$root/tools/first-coil.sh")
coil=$(realpath "$coil")

# One run at a time in this worktree, as far as its own folder goes.
mkdir -p "$here" "$shared/work/target"
exec 7> "$here/lock"
flock 7

# The libraries of the logic, each with its folder in a toolchain, as upstream's bazel/BUILD.bazel lists them. The
# folders of AnTT's own are those that its bootstrap/steps.sh gives (hash_logic).
libraries_of() {
  local rule
  for rule in "$@"; do
    sed -n "/name = \"$rule\"/,/^)/ s|.*\"//\(.*\)\": \"\(.*\)\",.*|\1 \2|p; /name = \"$rule\"/,/^)/ s|.*{\"//\(.*\)\": \"\(.*\)\"}.*|\1 \2|p" \
      "$module/bazel/BUILD.bazel"
  done | while read -r folder library; do
    case $folder in
      antt:std) folder=share/rattle/antt/lib ;;
      antt:native) folder=share/rattle/antt/lib/native ;;
      antt:reals) folder=share/rattle/antt/lib/reals ;;
      antt:text) folder=share/rattle/antt/lib/native-text ;;
      antt:*) folder=share/rattle/antt/port/${folder#antt:} ;;
      logic/linux/table) folder=lib/rattle/logic/call-table ;;
      logic/*) folder=share/rattle/$folder ;;
      *) die "the logic's library $library is in an unknown folder, $folder" ;;
    esac
    printf '%s\t%s\n' "$library" "$folder/src"
  done
}
link() { [ "$(readlink "$2" 2> /dev/null)" = "$1" ] || ln -sfn "$1" "$2"; }

base=$here/base
logic=$base/lib/rattle/logic
mkdir -p "$base/bin" "$base/share/rattle" "$logic"
link "$module/build/rattle" "$base/bin/rattle"
link "$module/antt" "$base/share/rattle/antt"
link "$module/logic" "$base/share/rattle/logic"
link "$module/build/call-table" "$logic/call-table"
for name in checked checked-linux; do link "../../../../target/build/logic/$name" "$logic/$name"; done
link "$module/library" "$here/library"
link "$root/std/crates.toml" "$here/crates.toml"
link "$shared/work/target" "$here/target"
libraries_of compiler_logic stated_logic logic > "$here/logic.libraries"
{ cat "$here/logic.libraries"; libraries_of linux_logic; } > "$here/linux_logic.libraries"

# The hashes that the compiler checks the logic by, made as upstream's rule does, again only if a file changed.
hashes_key=$({
  cat "$here/linux_logic.libraries" "$module/bazel/hash_library.sh"
  cut -f2 "$here/linux_logic.libraries" | (cd "$base" && xargs -d '\n' -I{} find -L {} -name '*.antt' -print0 | sort -z | xargs -0 sha256sum)
} | sha256sum)
if [ "$(cat "$here/hashes.key" 2> /dev/null)" != "$hashes_key" ]; then
  rm -f "$here/hashes.key"
  while IFS=$'\t' read -r library folder; do
    mapfile -t files < <(find -L "$base/$folder" -name '*.antt' -printf '%P\n' | sort)
    [ ${#files[@]} -gt 0 ] || die "the logic's library $library has no files in $base/$folder"
    bash "$module/bazel/hash_library.sh" "$library" "$base/$folder" "${files[@]}"
  done < "$here/linux_logic.libraries" > "$logic/linux_logic.hashes"
  head -n "$(wc -l < "$here/logic.libraries")" "$logic/linux_logic.hashes" > "$logic/logic.hashes"
  cp "$here/logic.libraries" "$here/linux_logic.libraries" "$logic/"
  echo "$hashes_key" > "$here/hashes.key"
fi

if [ -n "$only_folder" ]; then echo "$here"; exit 0; fi

# The rest of what a package has, beside what coil's key covers.
musl=$(musl_folder)
harness=(plain.rt with_io.rt protocol.rt proofs/Lib.antt)
library_key() { (cd "$here" && "$coil" internal-std key); }
# key_with LIBRARY_KEY: the key of the whole toolchain.
key_with() {
  {
    echo "$1"
    (cd "$module/bazel/harness" && sha256sum "${harness[@]}")
    (cd "$musl" && sha256sum "${musl_files[@]}")
    (cd "$root" && sha256sum tools/dev-toolchain.sh tools/format.sh)
    # The formatter's sources, which are always the checkout's.
    echo "${checkout##*/}"
  } | sha256sum | cut -c1-16
}
library=$(library_key)
key=$(key_with "$library")
toolchain=$shared/$key

# Whoever holds the lock alone makes it, or finds that another run did.
exec 9> "$toolchain.lock"
flock --shared 9
if [ ! -f "$toolchain/lib/rattle/SHA256SUMS" ]; then
  flock 9
fi
if [ ! -f "$toolchain/lib/rattle/SHA256SUMS" ]; then
  say "making the development toolchain $toolchain; the library's proofs take minutes the first time"
  start=$SECONDS
  new=$toolchain.new
  rm -rf "$new"
  trap 'rm -rf "$new"' EXIT
  mkdir -p "$new/bin" "$new/lib/rattle/logic/call-table" "$new/lib/rattle/harness/proofs" "$new/lib/rattle/musl"
  # The locks stay ours alone: a child that outlives us mustn't hold them.
  (cd "$here" && "$coil" internal-std build "$new" "$library" 7>&- 9>&-)
  cp -L "$base/bin/rattle" "$new/bin/rattle"
  cp "$logic"/{logic,linux_logic}.{hashes,libraries} "$new/lib/rattle/logic/"
  cp -rL "$logic/call-table/." "$new/lib/rattle/logic/call-table/"
  while IFS=$'\t' read -r _ folder; do
    [[ $folder == share/* ]] || continue
    mkdir -p "$new/$folder"
    cp -rL "$base/$folder/." "$new/$folder/"
  done < "$here/linux_logic.libraries"
  for file in "${harness[@]}"; do cp "$module/bazel/harness/$file" "$new/lib/rattle/harness/$file"; done
  for file in "${musl_files[@]}"; do cp "$musl/$file" "$new/lib/rattle/musl/"; done
  SPOOL_MODULE=$module "$root/tools/format.sh" "$new" "$new/bin/rattle-format"
  # For dist/build-package.sh, which packages it. SHA256SUMS below has only what coil checks.
  sha256sum < "$new/bin/rattle-format" > "$new/rattle-format.sha256"
  (cd "$new" && { echo bin/rattle; find lib/rattle -type f; } | sort | xargs -d '\n' -P "$(nproc)" -n 64 sha256sum | sort -k2) > "$new.sums"
  mv "$new.sums" "$new/lib/rattle/SHA256SUMS"
  # Every worktree with these sources takes what has this key, so it must be made of them. coil looked after what it
  # read; this is for the files that were copied here.
  library=$(library_key)
  now=$(key_with "$library")
  [ "$now" = "$key" ] || die "a source of the toolchain changed while it was made, so it isn't kept; run it again"
  rm -rf "$toolchain"
  mv -T "$new" "$toolchain"
  trap - EXIT
  say "made $toolchain in $(duration $((SECONDS - start)))"
fi
touch "$toolchain"
flock --shared 9
if [ -n "$work" ]; then
  echo "$toolchain"
  exit 0
fi
link "$toolchain" "$root/.toolchain/dev"

# Those used last, but for this one, come first.
find "$shared" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9a-f]{16}' ! -name "$key" -printf '%T@ %p\n' |
  sort -rn | tail -n +3 | cut -d' ' -f2- | while read -r old; do
  (
    exec 8> "$old.lock"
    if flock --nonblock 8; then
      say "removing $old, an old development toolchain that nothing uses"
      rm -rf "$old"
    fi
  )
done
echo "$toolchain"
