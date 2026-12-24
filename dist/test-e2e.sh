#!/usr/bin/env bash
# The whole user flow, end to end, with a real toolchain package: spool-init.sh, then coil through spool's
# proxy, as a user on a fresh machine would run them.
#
#   dist/test-e2e.sh        or: make dist-e2e
#
# It:
#   1. builds the static spool (build_static in lib.sh) and stages it with spool-init.sh;
#   2. takes a toolchain package with bin/coil from the cache, or builds one with dist/build-package.sh
#      stable (see "The package" below), and publishes both to a file:// dist root with publish-local.sh;
#   3. runs `sh spool-init.sh -y` with a HOME of its own and nothing else in the environment, which installs
#      spool, its proxies and stable;
#   4. through the proxies on PATH: `coil new hello && cd hello && coil run`, which prints Hello, world!, and
#      `coil test`;
#   5. installs the same build a second time under its version name, pins it in hello's
#      rattle-toolchain.toml, and checks that coil, rattle and the Bazel module root are that toolchain's, and
#      that `coil +stable` goes back to stable.
#
# The package: building one takes about 6.5 minutes from a bootstrapped checkout (it never bootstraps one
# that the store has). It is cached in $SPOOL_STORE/packages/<key>/, shared by every worktree, where the key
# is the sha256 of what goes into it: the pinned commit, dist/VERSION, the packaging scripts, package.filter,
# the overlay, the record template, the static coil, and the fork of the library in std/ with the scripts that
# rebuild its compiler. So a change to coil or to the packaging builds a new
# package, and anything else reuses it. The two newest are kept. SPOOL_E2E_REBUILD=1 builds it again anyway.
#
# The work goes to out/work/e2e/, not to /tmp, since Bazel's sandbox gives every action an empty /tmp. It
# needs the network: coil downloads its Bazelisk, and Bazel the modules of the Bazel Central Registry.
# Bazelisk keeps Bazel itself in BAZELISK_HOME, by default the user's, so that it isn't downloaded each time.
# Set SPOOL_KEEP=1 to keep the folder.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

for tool in tar zstd sha256sum flock; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done
work=$root/out/work/e2e
system_path=/usr/bin:/bin
bazelisk_home=${BAZELISK_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/bazelisk}
home=$work/home
hello=$work/projects/hello
checks=0

# Stops the Bazel servers of the test's projects, and removes the folder unless SPOOL_KEEP is set. With it,
# hello's target/ stays for a look, and only its Bazel server is stopped; without it, `coil clean` stops the
# server and removes target/. Bazel's outputs are read-only, so they are made writable first.
cleanup() {
  local status=$?
  if [ -n "${SPOOL_KEEP:-}" ]; then
    # The Bazelisk that coil downloaded, which takes Bazel's version from target/bazel/.bazelversion.
    local bazelisk
    bazelisk=$(find "$home/.spool/tools" -path '*/bazelisk-*/bazelisk' -type f 2> /dev/null | head -1)
    if [ -n "$bazelisk" ] && [ -d "$hello/target/bazel-base" ] && [ -d "$hello/target/bazel" ]; then
      (cd "$hello/target/bazel" && as "$bazelisk" --output_base="$hello/target/bazel-base" shutdown > /dev/null 2>&1) ||
        say "couldn't stop the Bazel server of $hello/target/bazel-base"
    fi
  elif [ -x "$home/.spool/bin/coil" ] && [ -d "$hello/target" ]; then
    (cd "$hello" && as coil clean > /dev/null 2>&1) || true
  fi
  stop_static
  if [ -n "${SPOOL_KEEP:-}" ]; then
    say "kept $work"
  elif [ -e "$work" ]; then
    chmod -R u+w "$work" 2> /dev/null || true
    rm -rf "$work"
  fi
  exit "$status"
}

check() {
  local what=$1
  shift
  if "$@"; then
    checks=$((checks + 1))
  else
    die "failed: $what"
  fi
}
contains() { [[ $1 == *"$2"* ]]; }
# as COMMAND...: runs a command in the working directory as the test's user, whose environment has only that
# HOME, the system's PATH with spool's env sourced, the dist root and Bazelisk's cache.
as() {
  env -i HOME="$home" PATH="$system_path" SPOOL_DIST_SERVER="file://$work/root" BAZELISK_HOME="$bazelisk_home" \
    sh -c '. "$HOME/.spool/env" && exec "$@"' sh "$@" < /dev/null
}
# run_hello OUTPUT COMMAND...: runs a command as the user in hello, with its standard output in OUTPUT and both
# streams in $work/log, which is shown if it fails.
run_hello() {
  local name=$1
  shift
  local status=0
  (cd "$hello" && as "$@") > "$work/stdout" 2> "$work/stderr" || status=$?
  printf -v "$name" '%s' "$(cat "$work/stdout")"
  stderr=$(cat "$work/stderr")
  if [ "$status" != 0 ]; then
    cat "$work/stdout" "$work/stderr" >&2
    die "\`$*\` in hello exited with $status"
  fi
}

if [ -e "$work" ]; then
  chmod -R u+w "$work" 2> /dev/null || true
  rm -rf "$work"
fi
mkdir -p "$work/out" "$home" "$work/projects"
trap cleanup EXIT
start=$SECONDS
# The dist root's files go to a folder of this test's own, never to out/dist/. lib.sh read SPOOL_DIST_OUT
# when it was sourced, so `out` is set here too.
out=$work/out
export SPOOL_DIST_OUT=$out

step "spool"
spool_version=$(spool_version)
spool=$(build_static //crates/spool:spool_release)
stage_spool "$spool" "$spool_version"

step "package"
coil=$(build_static //crates/coil:coil_release)
stop_static
key=$(
  {
    echo "$pin"
    # A package with a compiler rebuilt by force (dist/build-package.sh) isn't the usual one.
    echo "std-rebuild=${SPOOL_STD_REBUILD:+yes}"
    sha256sum < "$coil"
    (cd "$dist" && find VERSION build-package.sh lib.sh package.filter overlay templates/record -type f -print0 |
      sort -z | xargs -0 sha256sum)
    # The fork of the library, links as links, and the scripts that build its compiler when it changes the logic.
    (cd "$root" && find std tools/lib.sh tools/std-compiler.sh \( -type f -o -type l \) -print0 | sort -z |
      while IFS= read -r -d '' file; do
        if [ -L "$file" ]; then printf '%s -> %s\n' "$file" "$(readlink "$file")"; else sha256sum "$file"; fi
      done)
  } | sha256sum | cut -c1-16
)
packages=$store/packages
cache=$packages/$key
mkdir -p "$packages"
(
  exec 8> "$cache.lock"
  flock 8
  if [ -n "${SPOOL_E2E_REBUILD:-}" ] && [ -d "$cache" ]; then rm -rf "$cache"; fi
  if [ -f "$cache/channel-rattle-stable.toml" ]; then
    say "reusing the package in $cache"
  else
    say "no package for $key yet; building one with dist/build-package.sh stable"
    rm -rf "$cache.tmp"
    SPOOL_DIST_OUT=$cache.tmp "$dist/build-package.sh" stable 8>&-
    mv "$cache.tmp" "$cache"
  fi
  touch "$cache"
)
# The two newest packages stay. An older one goes only if no other run holds or waits for its lock, and the
# locks stay, so that two runs never hold different locks for one key. A <key>.tmp is a build in progress, or
# one that failed, and the run that builds that key again replaces it; it is never counted or removed here.
find "$packages" -mindepth 1 -maxdepth 1 -type d -not -name '*.tmp' -printf '%T@ %p\n' | sort -rn | tail -n +3 |
  cut -d' ' -f2- | while read -r old; do
  (
    exec 8> "$old.lock"
    if flock -n 8; then rm -rf "$old"; else say "$old is in use; it stays"; fi
  )
done
# A shared hold on the key until the package is published, so that another run's pruning leaves it alone.
exec 7> "$cache.lock"
flock -s 7
[ -f "$cache/channel-rattle-stable.toml" ] || die "$cache went away before it could be used; run again"
manifest=$cache/channel-rattle-stable.toml
version=$(manifest_value "$manifest" toolchain version)
url=$(manifest_value "$manifest" package url)
(cd "$cache/$(dirname "$url")" && sha256sum --check --quiet "$(basename "$url").sha256") ||
  die "the cached $url doesn't match its .sha256; run again with SPOOL_E2E_REBUILD=1"
mkdir -p "$work/out/$(dirname "$url")"
ln -s "$cache/$url" "$work/out/$url"
cp "$cache/$url.sha256" "$work/out/$url.sha256"
cp "$manifest" "$work/out/"
"$dist/publish-local.sh" "$work/root"
check "the package is published" [ -f "$work/root/$url" ]
exec 7>&-

step "install"
env -i HOME="$home" PATH="$system_path" SPOOL_DIST_SERVER="file://$work/root" sh "$work/root/spool-init.sh" -y \
  < /dev/null
toolchains=$home/.spool/toolchains
check "stable has bin/coil" [ -x "$toolchains/stable/bin/coil" ]
check "the coil proxy is spool" [ "$(readlink "$home/.spool/bin/coil")" = spool ]
check "coil on PATH is the proxy" [ "$(as sh -c 'command -v coil')" = "$home/.spool/bin/coil" ]
check "spool which coil names stable's" [ "$(as spool which coil)" = "$toolchains/stable/bin/coil" ]
check "coil --version through the proxy" [ "$(as coil --version)" = "coil $(coil_version)" ]

step "coil new, run and test"
(cd "$work/projects" && as coil new hello) > /dev/null 2>&1 || die "coil new hello failed"
check "coil new writes Coil.toml" [ -f "$hello/Coil.toml" ]
check "coil new writes src/main.rt" [ -f "$hello/src/main.rt" ]
run_hello output coil run
check "coil run prints Hello, world!" [ "$(tail -n 1 <<< "$output")" = "Hello, world!" ]
check "coil built with stable's module" grep -qF "$toolchains/stable/share/rattle" "$hello/target/bazel/MODULE.bazel"
run_hello output coil test
check "coil test runs the template's test" contains "$output$stderr" "has_a_greeting ... ok"
check "coil test passes" contains "$output$stderr" "test result: ok"

step "a pinned toolchain"
as spool toolchain install "$version" > /dev/null 2>&1 || die "spool toolchain install $version failed"
check "the second toolchain has bin/coil" [ -x "$toolchains/$version/bin/coil" ]
printf '[toolchain]\nchannel = "%s"\n' "$version" > "$hello/rattle-toolchain.toml"
check "spool which coil follows rattle-toolchain.toml" \
  [ "$(cd "$hello" && as spool which coil)" = "$toolchains/$version/bin/coil" ]
check "spool which rattle follows it too" \
  [ "$(cd "$hello" && as spool which rattle)" = "$toolchains/$version/bin/rattle" ]
run_hello output coil -v build
check "coil builds with its own toolchain, the pinned one" contains "$stderr" "toolchain $toolchains/$version (coil's own)"
check "and says nothing of a mix" eval '! contains "$stderr" "warning: SPOOL_TOOLCHAIN_DIR"'
check "the module is the pinned toolchain's" \
  grep -qF "$toolchains/$version/share/rattle" "$hello/target/bazel/MODULE.bazel"
run_hello output coil run
check "coil run prints Hello, world! with the pinned toolchain" [ "$(tail -n 1 <<< "$output")" = "Hello, world!" ]
run_hello output coil +stable -v build
check "coil +stable takes stable again" contains "$stderr" "toolchain $toolchains/stable (coil's own)"
check "and its module" grep -qF "$toolchains/stable/share/rattle" "$hello/target/bazel/MODULE.bazel"
step

say "e2e passed: $checks checks in $(duration $((SECONDS - start))), with $version"
