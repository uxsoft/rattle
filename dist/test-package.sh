#!/usr/bin/env bash
# Smoke-tests a toolchain package with nothing but the package: no .toolchain, no checkout in the store.
#
#   dist/test-package.sh [archive]    default: the stable channel's archive in out/dist/
#
# In a new temporary folder it checks the archive's sha256, unpacks it, and then:
#   1. builds and runs hello with `bin/rattle build --unproved` and the package's lib/rattle/*.rti;
#   2. proves, links and runs hello and its test with bare rattle steps, over the plain proof results in
#      lib/rattle/, with no Bazel and nothing on PATH, and checks that a false claim is refused;
#   3. links a C program with the musl in lib/rattle/musl/, as coil links static programs that call C;
#   4. checks that share/rattle/build/checked/ shares its large results and that a damaged one isn't taken, or, in
#      a nightly that kept upstream's bazel/checked.sh, that its entries are whole;
#   5. builds hello as a proved crate with Bazel, in a project whose MODULE.bazel overrides @rattle to the
#      package's share/rattle and whose .bazelrc takes the package's proof results, and runs it and its tests;
#   6. runs bin/rattle-format and bin/antt, and checks that bin/coil runs and says its version.
# Before that, it checks that VERSION says the package ships our fork of the library (std=fork), with the rev
# that the version ends in, that share/licenses/std-fork/ has the fork's notices and its patch, and that
# lib/rattle/ has exactly the files that its SHA256SUMS lists, which bin/rattle made.
# Set SPOOL_KEEP=1 to keep the folder.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/lib.sh"

if [ $# -ge 1 ]; then
  archive=$(realpath "$1")
else
  manifest=$out/channel-rattle-stable.toml
  [ -f "$manifest" ] || die "no $manifest; run dist/build-package.sh stable, or name an archive"
  archive=$out/$(manifest_value "$manifest" package url)
fi
[ -f "$archive" ] || die "no $archive"
expected="hello from rattle"

# Physical, so that comparing with realpath holds when TMPDIR is under a link.
tmp=$(realpath "$(mktemp -d "${TMPDIR:-/tmp}/rattle-smoke.XXXXXX")")
cleanup() {
  if [ -n "${SPOOL_KEEP:-}" ]; then
    remove_with_bazel /nonexistent "$tmp/bazel" "$tmp/consumer"
    say "kept $tmp"
  else
    remove_with_bazel "$tmp" "$tmp/bazel" "$tmp/consumer"
  fi
}
trap cleanup EXIT
timings=$tmp/timings.tsv
# Nothing below may find a checkout: the store is empty and .toolchain is out of reach of the package.
export SPOOL_STORE=$tmp/empty-store
mkdir -p "$SPOOL_STORE"
start=$SECONDS

step "verify and unpack"
(cd "$(dirname "$archive")" && sha256sum --check --quiet "$(basename "$archive").sha256")
mkdir "$tmp/pkg"
zstd -q -d --long=27 -c "$archive" | tar -xf - -C "$tmp/pkg"
pkg=$(find "$tmp/pkg" -mindepth 1 -maxdepth 1 -type d)
[ "$(basename "$pkg").tar.zst" = "$(basename "$archive")" ] || die "the archive's folder isn't named after it"
while IFS= read -r -d '' link; do
  [[ $(realpath -m "$link") == "$pkg"/* ]] || die "$link points outside the package"
done < <(find "$pkg" -type l -print0)
for file in bin/rattle bin/antt bin/rattle-format bin/coil VERSION LICENSE NOTICE share/rattle/MODULE.bazel; do
  [ -e "$pkg/$file" ] || die "the package has no $file"
done
cat "$pkg/VERSION" >&2
# The package says that it ships our fork of the library (std/FORK.md), and its version names the fork's rev.
version_field() { sed -n "s/^$1=//p" "$pkg/VERSION"; }
[ "$(version_field std)" = fork ] || die "the package's VERSION doesn't say std=fork"
std_rev=$(version_field std-rev)
[[ $std_rev =~ ^[0-9a-f]{9}$ ]] || die "the package's VERSION has no std-rev"
for file in FORK.md LICENSE NOTICE changes.patch; do
  [ -f "$pkg/share/licenses/std-fork/$file" ] || die "the package has no share/licenses/std-fork/$file"
done
[ "$(sha256sum < "$pkg/share/licenses/std-fork/changes.patch" | cut -c1-9)" = "$std_rev" ] ||
  die "share/licenses/std-fork/changes.patch isn't the patch that std-rev names"
# A fork that changes the logic needs a compiler of its own (std/FORK.md, "The compiler"). The version says
# .rebuilt only when the compiler was rebuilt without that need (SPOOL_STD_REBUILD).
compiler=upstream
if grep -q '^diff --git [ab]/logic/' "$pkg/share/licenses/std-fork/changes.patch"; then compiler=rebuilt; fi
case $(version_field version) in
  *+*.std.$std_rev)
    # A nightly's upstream may have the fork's change of the logic already.
    [ "$(version_field compiler)" = "$compiler" ] || [ "$(version_field channel) $(version_field compiler)" = "nightly upstream" ] ||
      die "VERSION says compiler=$(version_field compiler), but the fork's changes and the version want $compiler"
    ;;
  *+*.std.$std_rev.rebuilt) [ "$(version_field compiler)" = rebuilt ] || die "the version says .rebuilt, but VERSION says compiler=$(version_field compiler)" ;;
  *) die "the version $(version_field version) doesn't end in .std.$std_rev (or .std.$std_rev.rebuilt)" ;;
esac

# What the plain proof results are, and which compiler made them.
(cd "$pkg" && sha256sum --check --quiet --strict lib/rattle/SHA256SUMS) || die "lib/rattle/SHA256SUMS doesn't match the package"
(cd "$pkg" && { echo bin/rattle; find lib/rattle ! -type d ! -path lib/rattle/SHA256SUMS; } | LC_ALL=C sort) |
  cmp - <(cut -c67- "$pkg/lib/rattle/SHA256SUMS") || die "lib/rattle/SHA256SUMS doesn't list exactly lib/rattle's files and bin/rattle"

step "unproved build (rattle build --unproved)"
mkdir "$tmp/unproved"
cp "$dist/templates/consumer/src/main.rt" "$tmp/unproved/main.rt"
libraries=()
for crate in "${std_crates[@]}"; do libraries+=("$crate=$pkg/lib/rattle/$crate.rti"); done
(IFS=,; cd "$tmp/unproved" && "$pkg/bin/rattle" build --unproved --crate-name hello --output "$tmp/unproved/hello" \
  --library-crates "${std_crates[*]}" "${libraries[@]}" hello=main.rt,core,std)
[ "$("$tmp/unproved/hello")" = "$expected" ] || die "the unproved hello printed something else"

step "proved build with bare rattle steps"
# As coil will run them: every option is from lib/rattle/, and the environment has nothing else.
bare=$tmp/bare
lib=$pkg/lib/rattle
mkdir -p "$bare/no-programs"
# rattle_step STEP CRATE OUTPUT ARGUMENT...: runs a step in $bare. The caches that AnTT leaves beside an output
# never outlast a step.
rattle_step() {
  local step=$1 crate=$2 output=$3
  shift 3
  (
    cd "$bare"
    rm -rf "$output.cache"
    env -i PATH="$bare/no-programs" "GLIBC_TUNABLES=glibc.malloc.top_pad=67108864:glibc.malloc.hugetlb=1:glibc.malloc.tcache_count=1000" \
      "$pkg/bin/rattle" "$step" --crate-name "$crate" --output "$output" "$@"
  )
}
# logic_options NAME CHECKED: the options of a logic, in the array NAME_options.
logic_options() {
  local -n options=$1_options
  local library folder
  options=(--threads 12 --logic-hashes "$lib/logic/$1.hashes" --checked-logic "$lib/logic/$2")
  while IFS=$'\t' read -r library folder; do
    options+=(--logic "$library=$pkg/$folder")
  done < "$lib/logic/$1.libraries"
}
logic_options logic checked
logic_options linux_logic checked-linux
direct=(--interface "$lib/core.rti" --interface "$lib/std.rti")
codegen=(--codegen-interface "$lib/core.rtc" --codegen-interface "$lib/std.rtc")
contracts=() verdict_inputs=() theorems=()
for crate in "${std_crates[@]}"; do
  contracts+=(--contracts "$lib/$crate.contracts")
  verdict_inputs+=(--bodies "$lib/$crate.rtb")
  theorems+=("$lib/$crate.theorem")
  [ "$(< "$lib/$crate.typing")" = passed ] || die "lib/rattle/$crate.typing doesn't say that its types check"
done
library_names=$(IFS=,; echo "${std_crates[*]}")

cp "$dist/templates/consumer/src/main.rt" "$bare/main.rt"
rattle_step theorem hello hello.theorem "${logic_options[@]}" "${direct[@]}" "${contracts[@]}" --untracked main.rt
rattle_step verdict hello hello "${linux_logic_options[@]}" "${verdict_inputs[@]}" "${theorems[@]}" hello.theorem
chmod +x "$bare/hello"
[ "$("$bare/hello")" = "$expected" ] || die "the hello proved with bare steps printed something else"

# hello's test, as rattle_test builds it: the crate with its tests, and the package's two harnesses over it.
rattle_step interface hello tests.rti --tests "${direct[@]}" "${codegen[@]}" --codegen-output tests.rtc main.rt
rattle_step test-list hello tests.list --tests "${direct[@]}" "${codegen[@]}" main.rt
rattle_step contracts hello tests.contracts --tests --library-crates "$library_names" "${logic_options[@]}" "${direct[@]}" "${contracts[@]}" \
  --untracked main.rt
rattle_step theorem hello tests.linked-theorem --tests "${logic_options[@]}" "${direct[@]}" "${contracts[@]}" --contracts tests.contracts \
  --untracked main.rt
for harness in plain with_io; do
  only_if=() proofs=()
  if [ "$harness" = with_io ]; then
    only_if=(--if-io-tests tests.rti)
    proofs=(--antt "Lib.antt=$lib/harness/proofs/Lib.antt")
  fi
  rattle_step theorem "$harness" "$harness.theorem" "${logic_options[@]}" "${direct[@]}" --interface tests.rti "${contracts[@]}" \
    --contracts tests.contracts "${proofs[@]}" "${only_if[@]}" --untracked "$lib/harness/$harness.rt"
  rattle_step verdict "$harness" "$harness" "${linux_logic_options[@]}" "${only_if[@]}" "${verdict_inputs[@]}" "${theorems[@]}" \
    tests.linked-theorem "$harness.theorem"
  chmod +x "$bare/$harness"
done
# hello has no test with io clauses, so that harness is empty.
[ -s "$bare/plain" ] && [ ! -s "$bare/with_io" ] || die "the harnesses of hello's test aren't one with it and an empty one"
bash "$pkg/share/rattle/bazel/run_tests.sh" "$bare/plain" "$bare/with_io" "$bare/tests.list" > "$bare/tests.log" ||
  die "hello's test failed: $(cat "$bare/tests.log")"
[ "$(tail -n 1 "$bare/tests.log")" = "1 passed, 0 failed" ] || die "hello's test didn't run: $(cat "$bare/tests.log")"

# A false claim is refused. The same crate with the right number is proved, so the claim is the reason.
printf 'from RattleGenerated.Prelude use ThisTarget\nmod proofs ⦃this_target : ThisTarget⦄ where\n\npub from Rattle.core.specs.Lemmas.Auto use auto as default_tactic\n' > "$bare/Lib.antt"
for claimed in 2 3; do
  printf 'pub fn two() -> u8\n    ensures { result ≡ %s }\n{\n    2\n}\n' "$claimed" > "$bare/lib.rt"
  status=0
  rattle_step contracts claim claim.contracts --library-crates "$library_names" "${logic_options[@]}" "${direct[@]}" "${contracts[@]}" \
    --untracked lib.rt || die "the contracts of a claim that two() is $claimed weren't made"
  rm -f "$bare/claim.theorem"
  rattle_step theorem claim claim.theorem "${logic_options[@]}" "${direct[@]}" "${contracts[@]}" --contracts claim.contracts \
    --antt Lib.antt=Lib.antt --untracked lib.rt > "$bare/claim.log" 2>&1 || status=$?
  if [ "$claimed" = 2 ]; then
    [ "$status" = 0 ] && [ -s "$bare/claim.theorem" ] || die "a true claim was refused: $(cat "$bare/claim.log")"
  else
    [ "$status" != 0 ] && [ ! -e "$bare/claim.theorem" ] || die "a false claim was proved"
    grep -qF 'result ≡ 3⟧ where result = 2' "$bare/claim.log" || die "a false claim was refused for another reason: $(cat "$bare/claim.log")"
  fi
done

step "musl"
# What coil links a static program that calls C with, as its cc step does: here a program in C.
musl=$lib/musl
printf '#include <stdio.h>\nint main(void) { puts("%s"); return 0; }\n' "$expected" > "$tmp/musl.c"
cc -c -fno-pie -fno-stack-protector -U_FORTIFY_SOURCE -o "$tmp/musl.o" "$tmp/musl.c"
cc -static -nostdlib -nostartfiles "$musl/crt1.o" "$musl/crti.o" "$tmp/musl.o" "$musl/libc.a" -lgcc "$musl/libc.a" "$musl/crtn.o" -o "$tmp/musl"
[ "$("$tmp/musl")" = "$expected" ] || die "a program linked with the package's musl printed something else"
! readelf -lW "$tmp/musl" | grep -q INTERP || die "a program linked with the package's musl isn't static"

step "shared proof results"
entries=$pkg/share/rattle/build/checked
if cmp -s "$pkg/share/rattle/bazel/checked.sh" "$dist/overlay/checked.sh"; then
  # The package's checked.sh takes a small result through an entry like the package's own: first as it was
  # recorded, then with a byte more. The Bazel build below takes the real ones.
  shared=$tmp/shared
  mkdir -p "$shared/bin" "$shared/entry" "$shared/checked"
  checked_sh() {
    (cd "$shared" && bash "$pkg/share/rattle/bazel/checked.sh" "$1" bin '' compiler inputs outputs 'echo proved > bin/a.theorem' "$2")
  }
  echo compiler > "$shared/compiler"
  echo compiler > "$shared/inputs"
  echo bin/a.theorem > "$shared/outputs"
  checked_sh record recorded
  entry=$(basename "$shared"/recorded/*.tar)
  tar -xOf "$shared/recorded/$entry" key > "$shared/entry/key"
  echo "$(sha256sum < "$shared/bin/a.theorem" | cut -d' ' -f1) a.theorem.tar a.theorem" > "$shared/entry/shared"
  tar -cf "$shared/checked/$entry" -C "$shared/entry" shared key
  mv "$shared/bin/a.theorem" "$shared/plain"
  ln -s ../plain "$shared/checked/a.theorem.tar"
  checked_sh take checked || die "checked.sh didn't take a shared result"
  [ ! -L "$shared/bin/a.theorem" ] && cmp "$shared/bin/a.theorem" "$shared/plain" || die "checked.sh took something else than the shared result"
  rm "$shared/bin/a.theorem"
  echo >> "$shared/plain"
  if checked_sh take checked 2> "$shared/log"; then die "checked.sh took a damaged result"; fi
  grep -q 'a.theorem.tar is damaged' "$shared/log" || die "checked.sh failed for another reason: $(cat "$shared/log")"
  [ ! -e "$shared/bin/a.theorem" ] || die "checked.sh left a damaged result"
  # And the package does share its large ones, whatever its channel.
  for crate in "${std_crates[@]}"; do
    for kind in contracts contracts.below contracts.layouts contracts.records theorem; do
      [ "$(readlink "$entries/$crate.$kind.tar")" = "../../../../lib/rattle/$crate.$kind" ] || die "the package holds $crate.$kind twice"
    done
  done
else
  # A nightly keeps upstream's script if that has changed (dist/build-package.sh). It only knows whole entries.
  [ "$(version_field channel)" = nightly ] || die "the package's bazel/checked.sh isn't dist/overlay/checked.sh"
  [ -z "$(find "$entries" -type l)" ] || die "the package has shared entries, but not the checked.sh that takes them"
  members=$(for entry in "$entries"/*.tar; do tar -tf "$entry"; done)
  if grep -qx shared <<< "$members"; then die "the package has shared entries, but not the checked.sh that takes them"; fi
  for crate in "${std_crates[@]}"; do
    for kind in contracts contracts.below contracts.layouts contracts.records theorem; do
      grep -qxF "library/$crate/$crate.$kind" <<< "$members" || die "share/rattle/build/checked/ has no $crate.$kind"
    done
  done
fi

step "proved Bazel build"
consumer=$tmp/consumer
bazel_base=$tmp/bazel
cp -r "$dist/templates/consumer" "$consumer"
cp "$pkg/share/rattle/.bazelversion" "$consumer/"
sed -i "s|@MODULE_ROOT@|$pkg/share/rattle|" "$consumer/MODULE.bazel"
(cd "$consumer" && bazel --output_base="$bazel_base" build //:hello)
hello=$(cd "$consumer" && bazel --output_base="$bazel_base" cquery --output=files //:hello 2> /dev/null | grep '/hello$')
[ "$("$bazel_base/execroot/_main/$hello")" = "$expected" ] || die "the proved hello printed something else"
# @rattle is the package's module and nothing else.
[ "$(realpath "$bazel_base/external/rattle+")" = "$pkg/share/rattle" ] || die "@rattle isn't the package's module"

step "proved Bazel tests"
(cd "$consumer" && bazel --output_base="$bazel_base" test //:hello_test)

step "rattle-format, antt and coil"
printf 'fn main(){let x=1;}\n' > "$tmp/format.rt"
"$pkg/bin/rattle-format" "$tmp/format.rt"
grep -q 'let x = 1;' "$tmp/format.rt" || die "rattle-format didn't format: $(cat "$tmp/format.rt")"
"$pkg/bin/antt" --help > /dev/null || die "antt doesn't run"
# The version that the package's VERSION file records, which build-package.sh took from coil itself.
coil_expected=$(sed -n 's/^coil-version=//p' "$pkg/VERSION")
[ -n "$coil_expected" ] || die "the package's VERSION has no coil-version"
[ -x "$pkg/bin/coil" ] || die "bin/coil isn't executable"
[ "$("$pkg/bin/coil" --version)" = "coil $coil_expected" ] || die "bin/coil --version doesn't print 'coil $coil_expected'"
step

{
  echo "Smoke test of $(basename "$archive"): passed"
  awk -F'\t' '{ printf "  %-40s %dm %02ds\n", $1, $2 / 60, $2 % 60 }' "$timings"
  printf '  %-40s %dm %02ds\n' total $(((SECONDS - start) / 60)) $(((SECONDS - start) % 60))
} >&2
