#!/usr/bin/env bash
# The tool of our fork of upstream's library (std/FORK.md explains the workflow).
#
#   std/fork.sh check [--source DIR] [--checkout DIR]
#                                        BASE is the pin, every vendored path is there, and std/crates.toml says
#                                        what the vendored BUILD files do, those in --source if it is given. With
#                                        the checkout of another commit, also that its Bazel rules are still BASE's
#   std/fork.sh diff [--source DIR]      our changes against upstream at BASE, as one patch, on stdout
#   std/fork.sh rev [--source DIR] [--no-clone]
#                                        the first 9 hex digits of the sha256 of that patch; with --no-clone,
#                                        "unknown" if the store has no checkout at BASE yet
#   std/fork.sh series DIR               our commits to std/ since the last import, as a patch series in DIR
#   std/fork.sh rebase COMMIT            apply that series onto upstream at COMMIT and import the result
#   std/fork.sh rebase --continue        after resolving a conflict in out/std-rebase/repo
#   std/fork.sh apply CHECKOUT OUT       the vendored paths of an upstream checkout, with our patch applied, in OUT
#   std/fork.sh tree OUT [--source DIR] [--checkout DIR] [--compiler-checkout DIR]
#                                        a module root: upstream's checkout, with the vendored paths from std/
#   std/fork.sh logic-changed [--source DIR] [--checkout DIR]
#                                        exits 0 if a vendored path of the logic differs from upstream's
#   std/fork.sh logic-key [--source DIR] the sha256 of the vendored logic, which keys a rebuilt compiler
#
# A vendored path is one of std/PATHS, relative to upstream's rattle/. A checkout is an upstream clone in the
# store, $SPOOL_STORE/upstream/<commit>, BASE's by default. --source is a folder laid out like std/, std/ by
# default; dist/build-package.sh nightly passes the one that `apply` wrote.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"
export LC_ALL=C

std=$root/std
base=$(tr -d '[:space:]' < "$std/BASE")
mapfile -t paths < <(grep -v -e '^#' -e '^[[:space:]]*$' "$std/PATHS")
[ ${#paths[@]} -gt 0 ] || die "std/PATHS lists no path"
logic_paths=()
for path in "${paths[@]}"; do
  if [[ $path == logic/* ]]; then logic_paths+=("$path"); fi
done
# What of upstream's rattle/bazel coil's steps follow (crates/coil_core): the rules, the options and the environment that
# they give to rattle, and how a test is run. A file that is added to harness/ counts too.
rule_files=(rules.bzl proofs.bzl logic.bzl checked.bzl limits.bzl malloc.bzl foreign.bzl run_tests.sh harness)
rebase_dir=$root/out/std-rebase

# Temporary files and folders to remove when the script ends.
cleanup=()
on_exit() { if [ ${#cleanup[@]} -gt 0 ]; then rm -rf "${cleanup[@]}"; fi; }
trap on_exit EXIT

checkout_of() { echo "$store/upstream/$1"; }
need_checkout() {
  [ -d "$1/rattle" ] || die "no upstream checkout in $1; run make toolchain (or tools/toolchain.sh with SPOOL_COMMIT)"
}

# The checkout at BASE, which every patch is against. When the store doesn't have it, it is cloned there, as
# tools/toolchain.sh clones (same folder, .partial and lock), but not bootstrapped: a patch needs only the files.
# tools/toolchain.sh then finds the clone and bootstraps it when it is asked to.
base_checkout() {
  local dir
  dir=$(checkout_of "$base")
  if [ ! -d "$dir/rattle" ]; then
    mkdir -p "$store/upstream"
    local lock
    exec {lock}> "$dir.lock"
    flock "$lock"
    if [ ! -d "$dir/.git" ]; then
      say "cloning upstream at $base into $dir (not bootstrapped)"
      rm -rf "$dir.partial"
      git clone --quiet --no-checkout "$upstream_repo" "$dir.partial" >&2
      if ! git -C "$dir.partial" cat-file -e "$base^{commit}" 2> /dev/null; then
        git -C "$dir.partial" fetch --quiet origin "$base" >&2 || die "can't fetch $base from $upstream_repo"
      fi
      git -C "$dir.partial" checkout --quiet --detach "$base" >&2
      mv "$dir.partial" "$dir"
    fi
    exec {lock}>&-
  fi
  need_checkout "$dir"
  echo "$dir"
}

# need_vendored DIR WHAT: every vendored path is in DIR, which WHAT names in the error.
need_vendored() {
  local path
  for path in "${paths[@]}"; do
    [ -e "$1/$path" ] || die "$2 has no $path, which std/PATHS lists; the fork needs a rebase or std/PATHS a change (std/FORK.md)"
  done
}

# Options shared by the subcommands: --source, --checkout and --compiler-checkout.
source_dir=$std checkout=$(checkout_of "$base") compiler_checkout=
parse_options() {
  while [ $# -gt 0 ]; do
    case $1 in
      --source) source_dir=$(realpath "$2") ;;
      --checkout) checkout=$(realpath "$2") ;;
      --compiler-checkout) compiler_checkout=$(realpath "$2") ;;
      *) die "unknown option '$1'" ;;
    esac
    shift 2 || die "$1 needs a value"
  done
}

# The patch from upstream at BASE to SOURCE. git diff --no-index compares links as links, writes no times and
# names each blob, so the patch is the same on every machine and git apply -3 can merge it. Each side is a
# copy of the vendored paths only, under a/ and b/, so the patch applies in upstream's rattle/ with -p1.
#
# diff_to FILE writes it. It runs in this shell, never in a pipeline's subshell, so that its temporary folder
# (two copies of the library) is in `cleanup` when the script ends.
diff_to() {
  local file=$1 base_checkout status
  base_checkout=$(base_checkout)
  local tmp
  tmp=$(mktemp -d)
  cleanup+=("$tmp")
  mkdir "$tmp/a" "$tmp/b"
  local path
  for path in "${paths[@]}"; do
    if [ -e "$base_checkout/rattle/$path" ]; then
      (cd "$base_checkout/rattle" && cp -a --parents "$path" "$tmp/a/")
    fi
    [ -e "$source_dir/$path" ] || die "$source_dir has no $path, which std/PATHS lists"
    (cd "$source_dir" && cp -a --parents "$path" "$tmp/b/")
  done
  status=0
  (cd "$tmp" && git -c core.quotePath=false diff --no-index --no-prefix --no-renames --binary --full-index --no-color \
    --no-ext-diff --no-textconv a b) > "$file" || status=$?
  # 1 means that they differ.
  [ "$status" -le 1 ] || die "git diff failed"
  rm -rf "$tmp"
}

cmd_diff() {
  parse_options "$@"
  local patch
  patch=$(mktemp)
  cleanup+=("$patch")
  diff_to "$patch"
  cat "$patch"
}

cmd_rev() {
  if [ "${1:-}" = --no-clone ]; then
    shift
    [ -d "$(checkout_of "$base")/rattle" ] || { echo unknown; return; }
  fi
  parse_options "$@"
  local patch sum
  patch=$(mktemp)
  cleanup+=("$patch")
  diff_to "$patch"
  sum=$(sha256sum < "$patch")
  echo "${sum:0:9}"
}

# What the library's crates are built and proved with, as "CRATE KEY VALUE.." lines, sorted: from upstream's
# library/*/BUILD.bazel, whose attributes are named here as std/crates.toml names them. An attribute that this doesn't
# know gives a line too, so that a new one is noticed.
settings_of_rules() {
  local file
  for file in "$source_dir"/library/*/BUILD.bazel; do
    awk '
      /^rattle_library\(/ { inside = 1; next }
      !inside { next }
      /^\)/ { inside = 0; next }
      { sub(/^ +/, ""); text = text $0 }
      /,$/ && (text !~ /\[/ || text ~ /\]/) {
        key = value = text
        sub(/ *=.*/, "", key)
        sub(/^[^=]*= */, "", value)
        text = ""
        gsub(/[]["]|,$/, "", value); gsub(/,/, " ", value); gsub(/ +/, " ", value); sub(/ $/, "", value)
        if (key == "name") { name = value; next }
        if (key == "uses_core") { if (name != "core" || value != "False") print name, key, value; next }
        if (key == "deps") gsub(/\/\/library\//, "", value)
        if (key == "needs_type_depth") key = "type-depth"
        if (key == "unproved") key = "unproved-modules"
        if (key == "const_eval") key = "const-eval"
        print name, key, tolower(value)
      }' "$file"
  done | sort
}

# The same from std/crates.toml, but for `shipped`, which no rule says.
settings_of_crates() {
  awk '
    /^ *(#|$)/ { next }
    /^\[\[crate\]\]/ { next }
    { sub(/^ +/, ""); text = text $0 " " }
    text !~ /\[/ || text ~ /\]/ {
      key = value = text
      sub(/ *=.*/, "", key)
      sub(/^[^=]*= */, "", value)
      text = ""
      gsub(/[]["]/, "", value); gsub(/,/, " ", value); gsub(/ +/, " ", value); sub(/^ /, "", value); sub(/ $/, "", value)
      if (key == "name") { name = value; next }
      if (key != "shipped") print name, key, value
    }' "$std/crates.toml" | sort
}

# coil's steps are those of upstream's rules at BASE, so for a checkout with other rules they could be the wrong ones.
check_rules() {
  local base_checkout file changed=()
  need_checkout "$checkout"
  base_checkout=$(base_checkout)
  for file in "${rule_files[@]}"; do
    [ -e "$base_checkout/rattle/bazel/$file" ] || die "upstream at $base has no rattle/bazel/$file; rule_files in std/fork.sh needs a change"
    diff -r -q "$base_checkout/rattle/bazel/$file" "$checkout/rattle/bazel/$file" > /dev/null 2>&1 || changed+=("rattle/bazel/$file")
  done
  [ ${#changed[@]} -eq 0 ] ||
    die "the Bazel rules in $checkout aren't those of $base, which coil's steps follow, so the fork needs a rebase (std/FORK.md): ${changed[*]}"
}

cmd_check() {
  parse_options "$@"
  [ "$base" = "$pin" ] || die "std/BASE is $base, but tools/UPSTREAM_COMMIT is $pin; they move together (std/FORK.md)"
  local path
  for path in "${paths[@]}"; do
    [ -e "$std/$path" ] || die "std/ has no $path, which std/PATHS lists"
  done
  for file in LICENSE NOTICE FORK.md; do
    [ -f "$std/$file" ] || die "std/$file is missing"
  done
  local stray
  stray=$(find "$std" -name 'bazel-*' -print -quit)
  [ -z "$stray" ] || die "$stray is Bazel's output; remove it"
  need_vendored "$source_dir" "$source_dir"
  local differs
  differs=$(diff <(settings_of_rules) <(settings_of_crates)) ||
    die "std/crates.toml (>) doesn't say what the BUILD.bazel files in $source_dir/library (<) do, so the fork needs a rebase or crates.toml a change (std/FORK.md):"$'\n'"$differs"
  if [ "$(realpath -m "$checkout")" != "$(realpath -m "$(checkout_of "$base")")" ]; then check_rules; fi
  say "std/ is a fork of upstream at $base, with ${#paths[@]} vendored paths"
}

# The commit that last changed std/BASE: the import, or the last rebase.
import_commit() {
  local commit
  commit=$(git -C "$root" log -1 --format=%H -- std/BASE)
  [ -n "$commit" ] || die "no commit has std/BASE yet; commit the import first"
  echo "$commit"
}

cmd_series() {
  [ $# -eq 1 ] || die "usage: std/fork.sh series DIR"
  local out=$1 import
  import=$(import_commit)
  mkdir -p "$out"
  local specs=()
  for path in "${paths[@]}"; do specs+=("std/$path"); done
  git -C "$root" format-patch --quiet --relative=std --no-renames --binary -o "$(realpath "$out")" \
    "$import..HEAD" -- "${specs[@]}"
  say "wrote $(find "$out" -name '*.patch' | wc -l) patches since $(git -C "$root" log -1 --format='%h %s' "$import") to $out"
}

# Replaces each vendored path in std/ with the rebased repository's, and moves BASE and the pin.
import_rebase() {
  local repo=$rebase_dir/repo commit
  commit=$(cat "$rebase_dir/commit")
  [ ! -d "$(git -C "$repo" rev-parse --git-path rebase-apply)" ] || die "git am hasn't finished in $repo"
  local path
  for path in "${paths[@]}"; do
    if [ -e "$repo/rattle/$path" ]; then
      mkdir -p "$std/$path"
      rsync -a --delete "$repo/rattle/$path/" "$std/$path/"
    else
      say "warning: upstream at $commit has no $path; std/ keeps ours"
    fi
  done
  cp "$repo/rattle/LICENSE" "$repo/rattle/NOTICE" "$std/"
  echo "$commit" > "$std/BASE"
  echo "$commit" > "$root/tools/UPSTREAM_COMMIT"
  rm -rf "$rebase_dir"
  say "std/ is rebased onto $commit, and tools/UPSTREAM_COMMIT moved with it."
  say "Next: make toolchain (it bootstraps the new pin), make std-test, make test, then commit std/ and tools/."
}

cmd_rebase() {
  [ $# -eq 1 ] || die "usage: std/fork.sh rebase COMMIT | --continue"
  if [ "$1" = --continue ]; then
    [ -f "$rebase_dir/commit" ] || die "no rebase in progress in $rebase_dir"
    import_rebase
    return
  fi
  local commit=$1
  [ ! -e "$rebase_dir" ] || die "$rebase_dir exists: finish that rebase (--continue) or remove it"
  [ -z "$(git -C "$root" status --porcelain -- std)" ] || die "std/ has changes that aren't committed; the series is made of commits"
  local base_checkout repo=$rebase_dir/repo
  base_checkout=$(base_checkout)
  mkdir -p "$rebase_dir"
  cmd_series "$rebase_dir/series"
  # A clone of our own that borrows the store's objects, so that nothing is written to the shared checkout.
  git clone --quiet --shared --no-checkout "$base_checkout" "$repo"
  if ! git -C "$repo" cat-file -e "$commit^{commit}" 2> /dev/null; then
    say "fetching $commit from $upstream_repo"
    git -C "$repo" fetch --quiet "$upstream_repo" "$commit" || die "can't fetch $commit"
  fi
  commit=$(git -C "$repo" rev-parse "$commit^{commit}")
  echo "$commit" > "$rebase_dir/commit"
  git -C "$repo" sparse-checkout set --no-cone /rattle/LICENSE /rattle/NOTICE "${paths[@]/#//rattle/}"
  git -C "$repo" checkout --quiet -b fork "$commit"
  local patches=("$rebase_dir"/series/*.patch)
  if [ ! -e "${patches[0]}" ]; then
    say "the fork has no commits since its import; importing upstream at $commit as it is"
  elif ! git -C "$repo" -c user.name=fork.sh -c user.email=fork.sh@localhost am --quiet -3 --directory=rattle \
    "${patches[@]}"; then
    say "a patch doesn't apply. Resolve it in $repo (git status shows where), then:"
    say "  git -C $repo add <files> && git -C $repo am --continue   (or am --skip)"
    say "  std/fork.sh rebase --continue"
    say "To give up: rm -rf $rebase_dir"
    exit 1
  fi
  import_rebase
}

# Writes into OUT the vendored paths of CHECKOUT with our patch applied, merging with three ways where the two
# differ. It works in a sparse clone that borrows the objects of CHECKOUT's repository, which has BASE's blobs
# (upstream's history holds BASE), so nothing is written to the shared checkout.
cmd_apply() {
  [ $# -ge 2 ] || die "usage: std/fork.sh apply CHECKOUT OUT [--source DIR]"
  local target out
  out=$(realpath -m "$2")
  target=$(realpath "$1")
  shift 2
  parse_options "$@"
  need_checkout "$target"
  local patch work commit
  commit=$(git -C "$target" rev-parse HEAD)
  patch=$(mktemp)
  work=$(mktemp -d)
  cleanup+=("$patch" "$work")
  need_vendored "$target/rattle" "upstream at $commit"
  diff_to "$patch"
  git clone --quiet --shared --no-checkout "$target" "$work/tree"
  git -C "$work/tree" sparse-checkout set --no-cone "${paths[@]/#//rattle/}"
  git -C "$work/tree" checkout --quiet --detach "$commit"
  if [ -s "$patch" ] && ! git -C "$work/tree" apply --quiet -3 --directory=rattle "$patch"; then
    die "our patch doesn't apply to upstream at $(git -C "$target" rev-parse --short HEAD); rebase the fork (std/FORK.md)"
  fi
  rm -rf "$out"
  mkdir -p "$out"
  local path
  for path in "${paths[@]}"; do
    if [ -e "$work/tree/rattle/$path" ]; then (cd "$work/tree/rattle" && cp -a --parents "$path" "$out/"); fi
  done
  say "wrote upstream $(git -C "$target" rev-parse --short HEAD) with the fork's patch ($(wc -l < "$patch") lines) to $out"
}

# is_vendored REL: REL is a vendored path. holds_vendored REL: a vendored path is below REL.
is_vendored() {
  local path
  for path in "${paths[@]}"; do [ "$path" = "$1" ] && return 0; done
  return 1
}
holds_vendored() {
  local path
  for path in "${paths[@]}"; do [[ $path == "$1"/* ]] && return 0; done
  return 1
}

# farm FROM TO REL: links each entry of FROM in TO, except that a vendored path links to the source and a
# folder above one is made of links again. A vendored path that upstream doesn't have is linked too.
farm() {
  local from=$1 to=$2 rel=$3 name entry
  mkdir -p "$to"
  local names=()
  if [ -d "$from" ]; then
    while IFS= read -r -d '' entry; do names+=("${entry##*/}"); done < <(find "$from" -mindepth 1 -maxdepth 1 -print0)
  fi
  for entry in "${paths[@]}"; do
    if [[ $entry == "$rel"* ]]; then
      name=${entry#"$rel"}
      name=${name%%/*}
      names+=("$name")
    fi
  done
  mapfile -t names < <(printf '%s\n' "${names[@]}" | sort -u)
  for name in "${names[@]}"; do
    [ -e "$to/$name" ] || [ -L "$to/$name" ] && continue
    # Bazel's links from a build in the checkout name its output base, not ours.
    [[ $name == bazel-* ]] && continue
    if is_vendored "$rel$name"; then
      ln -s "$source_dir/$rel$name" "$to/$name"
    elif holds_vendored "$rel$name"; then
      farm "$from/$name" "$to/$name" "$rel$name/"
    elif [ "$rel$name" = build ] && [ -n "$compiler_checkout" ]; then
      ln -s "$compiler_checkout/rattle/build" "$to/$name"
    else
      ln -s "$from/$name" "$to/$name"
    fi
  done
}

cmd_tree() {
  [ $# -ge 1 ] || die "usage: std/fork.sh tree OUT [--source DIR] [--checkout DIR] [--compiler-checkout DIR]"
  local out=$1
  shift
  parse_options "$@"
  need_checkout "$checkout"
  need_vendored "$source_dir" "$source_dir"
  [ -z "$compiler_checkout" ] || [ -d "$compiler_checkout/rattle/build" ] || die "$compiler_checkout has no rattle/build"
  # Made in OUT.partial, which has its marker from the start, and renamed when complete, so that an interrupted
  # run leaves nothing that the next refuses to replace.
  local final=$out partial=$out.partial
  for dir in "$final" "$partial"; do
    if [ -e "$dir" ] || [ -L "$dir" ]; then
      [ -f "$dir/.fork-tree" ] || die "$dir exists and isn't a tree that fork.sh made; move it away"
      rm -rf "$dir"
    fi
  done
  mkdir -p "$partial"
  echo "partial" > "$partial/.fork-tree"
  out=$(realpath "$partial")
  local entry name
  while IFS= read -r -d '' entry; do
    name=${entry##*/}
    [ "$name" = rattle ] || [ "$name" = .git ] || ln -s "$entry" "$out/$name"
  done < <(find "$checkout" -mindepth 1 -maxdepth 1 -print0)
  farm "$checkout/rattle" "$out/rattle" ""
  {
    echo "checkout=$checkout"
    echo "source=$source_dir"
    echo "compiler-checkout=${compiler_checkout:-none}"
  } > "$out/.fork-tree"
  mv -T "$out" "$final"
}

cmd_logic_changed() {
  parse_options "$@"
  need_checkout "$checkout"
  need_vendored "$source_dir" "$source_dir"
  local path status
  for path in "${logic_paths[@]}"; do
    [ -e "$checkout/rattle/$path" ] ||
      die "upstream in $checkout has no $path, which std/PATHS lists; the fork needs a rebase (std/FORK.md)"
    status=0
    diff -r --no-dereference -q "$checkout/rattle/$path" "$source_dir/$path" > /dev/null || status=$?
    # 1: they differ; anything else is a failure, not a difference.
    case $status in
      0) ;;
      1) return 0 ;;
      *) die "can't compare $checkout/rattle/$path with $source_dir/$path" ;;
    esac
  done
  return 1
}

cmd_logic_key() {
  parse_options "$@"
  local sum
  # The modes are git's, whatever the umask of the checkout: CI has to find the key that another machine made.
  sum=$( (cd "$source_dir" && tar --mode=u=rwX,go=rX --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - "${logic_paths[@]}") | sha256sum)
  echo "${sum%% *}"
}

[ $# -ge 1 ] || die "usage: std/fork.sh check|diff|rev|series|rebase|apply|tree|logic-changed|logic-key ... (see the top of this file)"
command=$1
shift
case $command in
  check) cmd_check "$@" ;;
  diff) cmd_diff "$@" ;;
  rev) cmd_rev "$@" ;;
  series) cmd_series "$@" ;;
  rebase) cmd_rebase "$@" ;;
  apply) cmd_apply "$@" ;;
  tree) cmd_tree "$@" ;;
  logic-changed) cmd_logic_changed "$@" ;;
  logic-key) cmd_logic_key "$@" ;;
  *) die "unknown command '$command'" ;;
esac
