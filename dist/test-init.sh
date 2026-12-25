#!/usr/bin/env bash
# The installer's end-to-end test: spool-init.sh, `spool self install|update|uninstall` and the proxies, run as
# a user would, against a dist root and HOMEs in a temporary folder.
#
#   dist/test-init.sh [spool binary]    default: the one that dist/build-spool.sh wrote in out/dist/
#
# It publishes, with dist/publish-local.sh, that spool and a fake toolchain package (its bin/rattle is a
# script that answers --version, since the real rattle has none), then:
#   1. installs with `sh spool-init.sh -y` into a HOME whose profiles exist, and checks the binary, the
#      proxies, the env files, the profile lines, and `rattle --version` through the proxy from sh and fish;
#   2. installs again, and checks that each line is there once;
#   3. `spool self update`: up to date, then to a newer release, whose binary is the same with bytes added at
#      its end (it still says the old version, since VERSION is compiled in);
#   4. `spool self uninstall -y`, and checks that HOME is as it was before;
#   5. installs into an empty HOME with --no-modify-path --default-toolchain none, and without them, and
#      checks that uninstalling leaves it empty;
#   6. checks that spool-init.sh refuses another processor, and asks for -y without a terminal.
# Set SPOOL_KEEP=1 to keep the folder. SPOOL_TEST_PATH replaces the user's PATH, /usr/bin:/bin, on a machine
# that has zstd elsewhere.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

version=$(spool_version)
built=${1:-$out/spool/$version/$target/spool}
[ -f "$built" ] || die "no $built; run dist/build-spool.sh (make dist-spool), or name a spool binary"
built=$(realpath "$built")
for tool in tar zstd sha256sum; do
  command -v "$tool" > /dev/null || die "$tool is not installed"
done

tmp=$(realpath "$(mktemp -d "${TMPDIR:-/tmp}/spool-e2e.XXXXXX")")
cleanup() {
  if [ -n "${SPOOL_KEEP:-}" ]; then say "kept $tmp"; else rm -rf "$tmp"; fi
}
trap cleanup EXIT
start=$SECONDS
# The dist root's files go to a folder of this test's own, never to out/dist/.
out=$tmp/out
export SPOOL_DIST_OUT=$out
root=$tmp/root
server=file://$root
system_path=${SPOOL_TEST_PATH:-/usr/bin:/bin}
checks=0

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
# as HOME [VAR=VALUE...] COMMAND...: runs a command as a user whose environment has only that HOME, the
# system's PATH, and the dist root.
as() {
  local home=$1
  shift
  env -i HOME="$home" PATH="$system_path" SPOOL_DIST_SERVER="$server" "$@" < /dev/null
}
# A listing of the files under a HOME, with each file's hash, to compare before and after.
snapshot() { (cd "$1" && find . -mindepth 1 -printf '%y %p\n' | sort && find . -type f -exec sha256sum {} + | sort); }
lines_in() { grep -cxF -- "$2" "$1" || true; }

step "publish"
stage_spool "$built" "$version"
# A fake toolchain package, as dist/build-package.sh lays one out.
toolchain_version=$base_version+000000000
package=rattle-$toolchain_version-$target
mkdir -p "$tmp/pkg/$package/bin" "$out/rattle/$toolchain_version"
cat > "$tmp/pkg/$package/bin/rattle" << 'SCRIPT'
#!/bin/sh
if [ "${1:-}" = --version ]; then echo "rattle 0.0.0-e2e"; else echo "rattle (fake): $*"; fi
SCRIPT
chmod 755 "$tmp/pkg/$package/bin/rattle"
echo "version=$toolchain_version" > "$tmp/pkg/$package/VERSION"
archive=$out/rattle/$toolchain_version/$package.tar.zst
tar --sort=name --owner=0 --group=0 --numeric-owner -C "$tmp/pkg" -cf - "$package" | zstd -q -o "$archive"
(cd "$(dirname "$archive")" && sha256sum "$package.tar.zst" > "$package.tar.zst.sha256")
cat > "$out/channel-rattle-stable.toml" << EOF
[manifest]
schema = 1

[channel]
name = "stable"
date = "$(date -u +%F)"

[toolchain]
version = "$toolchain_version"
upstream-repo = "$upstream_repo"
upstream-commit = "0000000000000000000000000000000000000000"

[[package]]
target = "$target"
url = "rattle/$toolchain_version/$package.tar.zst"
sha256 = "$(cut -d' ' -f1 "$archive.sha256")"
size = $(stat -c %s "$archive")
EOF
"$dist/publish-local.sh" "$root"
check "spool-init.sh is published" [ -f "$root/spool-init.sh" ]

step "install"
home=$tmp/home
mkdir -p "$home/.config/fish"
printf 'export EXISTING=1\n' > "$home/.profile"
printf '# bashrc\n' > "$home/.bashrc"
printf '# zshenv\n' > "$home/.zshenv"
printf '# config.fish\n' > "$home/.config/fish/config.fish"
before=$(snapshot "$home")
as "$home" sh "$root/spool-init.sh" -y
spool=$home/.spool/bin/spool
check "bin/spool is executable" [ -x "$spool" ] && [ ! -L "$spool" ]
for tool in rattle coil rattle-format antt; do
  check "bin/$tool is a link to spool" [ "$(readlink "$home/.spool/bin/$tool")" = spool ]
done
check "env and env.fish are written" [ -f "$home/.spool/env" ] && [ -f "$home/.spool/env.fish" ]
sh_line='. "$HOME/.spool/env"'
fish_line='source "$HOME/.spool/env.fish"'
for profile in .profile .bashrc .zshenv; do
  check "$profile sources env once" [ "$(lines_in "$home/$profile" "$sh_line")" = 1 ]
done
check "config.fish sources env.fish once" [ "$(lines_in "$home/.config/fish/config.fish" "$fish_line")" = 1 ]
check "rattle runs through the proxy" [ "$(as "$home" "$home/.spool/bin/rattle" --version)" = "rattle 0.0.0-e2e" ]
check "rattle is on PATH after sourcing env (sh)" \
  [ "$(as "$home" sh -c '. "$HOME/.spool/env"; rattle --version')" = "rattle 0.0.0-e2e" ]
check "rattle is on PATH after sourcing .profile (sh)" \
  [ "$(as "$home" sh -c '. "$HOME/.profile"; command -v rattle')" = "$home/.spool/bin/rattle" ]
check "env adds the folder to PATH once" \
  [ "$(as "$home" sh -c '. "$HOME/.spool/env"; . "$HOME/.spool/env"; echo "$PATH"')" = "$home/.spool/bin:$system_path" ]
# fish keeps its own state in XDG_DATA_HOME, which mustn't count as something spool left in HOME.
if command -v fish > /dev/null; then
  check "rattle is on PATH after sourcing env.fish (fish)" \
    [ "$(as "$home" XDG_DATA_HOME="$tmp/fish-data" fish --no-config -c 'source $HOME/.spool/env.fish; rattle --version')" = "rattle 0.0.0-e2e" ]
else
  say "fish isn't installed, so its check is skipped"
fi
check "stable is the default" [ "$(as "$home" "$spool" default)" = stable ]
check "the dist server is kept in settings.toml" grep -qF "dist-server = \"$server\"" "$home/.spool/settings.toml"
check "spool --version" [ "$(as "$home" "$spool" --version)" = "spool $version" ]

step "install again"
as "$home" sh "$root/spool-init.sh" -y
for profile in .profile .bashrc .zshenv; do
  check "$profile still sources env once" [ "$(lines_in "$home/$profile" "$sh_line")" = 1 ]
done
check "config.fish still sources env.fish once" [ "$(lines_in "$home/.config/fish/config.fish" "$fish_line")" = 1 ]

step "self update"
text=$(as "$home" "$spool" self update)
check "self update finds spool up to date" contains "$text" "spool is up to date ($version)"
next_version=$version-e2e.1
cp "$built" "$tmp/next"
printf '\n# spool e2e update\n' >> "$tmp/next"
stage_spool "$tmp/next" "$next_version"
"$dist/publish-local.sh" "$root"
text=$(as "$home" "$spool" self update)
check "self update updates" contains "$text" "updated spool: $version -> $next_version"
check "bin/spool is the new binary" [ "$(sha256sum < "$spool" | cut -d' ' -f1)" = "$(sha256sum < "$tmp/next" | cut -d' ' -f1)" ]
check "the new spool runs" [ "$(as "$home" "$spool" --version)" = "spool $version" ]
check "rattle still runs through the proxy" [ "$(as "$home" "$home/.spool/bin/rattle" --version)" = "rattle 0.0.0-e2e" ]
check "downloads/ is empty" [ -z "$(ls -A "$home/.spool/downloads")" ]

step "self uninstall"
as "$home" "$spool" self uninstall -y
check "the home is removed" [ ! -e "$home/.spool" ]
check "HOME is as it was before" [ "$(snapshot "$home")" = "$before" ]

step "empty homes"
bare=$tmp/bare
mkdir "$bare"
as "$bare" sh "$root/spool-init.sh" -y --no-modify-path --default-toolchain none
check "--no-modify-path writes no profile" [ "$(ls -A "$bare")" = .spool ]
check "--default-toolchain none installs nothing" [ "$(as "$bare" "$bare/.spool/bin/spool" toolchain list)" = "no toolchains installed" ]
as "$bare" "$bare/.spool/bin/spool" self uninstall -y
check "uninstall empties that HOME" [ -z "$(ls -A "$bare")" ]
as "$bare" sh "$root/spool-init.sh" -y --default-toolchain=none
check "the profile is created" [ "$(lines_in "$bare/.profile" "$sh_line")" = 1 ]
as "$bare" "$bare/.spool/bin/spool" self uninstall -y
check "uninstall removes the profiles that install created" [ -z "$(ls -A "$bare")" ]

step "refusals"
mkdir -p "$tmp/fake" "$tmp/other"
printf '#!/bin/sh\ncase "$1" in -m) echo aarch64 ;; *) echo Linux ;; esac\n' > "$tmp/fake/uname"
chmod 755 "$tmp/fake/uname"
status=0
text=$(env -i HOME="$tmp/other" PATH="$tmp/fake:$system_path" SPOOL_DIST_SERVER="$server" sh "$root/spool-init.sh" -y 2>&1) ||
  status=$?
check "spool-init.sh refuses another processor" [ "$status" != 0 ]
check "and says why" contains "$text" "x86-64"
check "and installs nothing" [ ! -e "$tmp/other/.spool" ]
status=0
text=$(as "$tmp/other" sh "$root/spool-init.sh" --frob 2>&1) || status=$?
check "spool-init.sh refuses an unknown option" [ "$status" = 2 ] && contains "$text" "unknown option '--frob'"
if command -v setsid > /dev/null; then
  status=0
  text=$(as "$tmp/other" setsid -w sh "$root/spool-init.sh" 2>&1) || status=$?
  check "without -y and without a terminal, it asks for -y" [ "$status" = 1 ] && contains "$text" "run it again with -y"
  check "and installs nothing" [ ! -e "$tmp/other/.spool/bin" ]
fi
step

say "e2e passed: $checks checks in $(duration $((SECONDS - start)))"
