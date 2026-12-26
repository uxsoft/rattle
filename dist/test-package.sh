#!/usr/bin/env bash
# Smoke-tests a toolchain package with nothing but the package: no .toolchain, no checkout in the store.
#
#   dist/test-package.sh [archive]    default: the stable channel's archive in out/dist/
#
# In a new temporary folder it checks the archive's sha256, unpacks it, and then:
#   1. builds and runs hello with `bin/rattle build --unproved` and the package's lib/rattle/*.rti;
#   2. proves, links and runs hello and its test with bare rattle steps, over the proof results in lib/rattle/, with
#      nothing on PATH, and checks that a false claim is refused;
#   3. links a C program with the musl in lib/rattle/musl/, as coil links static programs that call C;
#   4. as a user, with a HOME of its own, the PATH /usr/bin:/bin and no network: `coil new hello`, then coil's build, run,
#      test, fmt --check and fmt, and checks that coil refuses a goal that isn't proved;
#   5. runs bin/rattle-format and bin/antt, and checks that bin/coil says its version.
# Before that, it checks that VERSION says the package ships our fork of the library (std=fork), with the rev
# that the version ends in, that share/licenses/std-fork/ has the fork's notices and its patch, and that
# lib/rattle/ has exactly the files that its SHA256SUMS lists, which bin/rattle made. The package has nothing of the
# Bazel module that packages had up to 0.4.0.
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
hello_source=$dist/smoke/main.rt

# Physical, so that comparing with realpath holds when TMPDIR is under a link.
tmp=$(realpath "$(mktemp -d "${TMPDIR:-/tmp}/rattle-smoke.XXXXXX")")
cleanup() {
  if [ -n "${SPOOL_KEEP:-}" ]; then say "kept $tmp"; else rm -rf "$tmp"; fi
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
for file in bin/rattle bin/antt bin/rattle-format bin/coil VERSION LICENSE NOTICE share/rattle/docs/GUIDE.md share/rattle/library/std/src/lib.rt; do
  [ -e "$pkg/$file" ] || die "the package has no $file"
done
found=$(find "$pkg" -path "$pkg/share/licenses" -prune -o \( -iname '*.bazel' -o -name '*.bzl' -o -name '.bazel*' -o -name 'bazel*' \) -print -quit)
[ -z "$found" ] || die "$found is Bazel's, and a package is no Bazel module"
for folder in share/x86-model share/rattle/build share/rattle/compiler; do
  [ ! -e "$pkg/$folder" ] || die "the package has $folder, which nothing reads"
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
cp "$hello_source" "$tmp/unproved/main.rt"
libraries=()
for crate in "${std_crates[@]}"; do libraries+=("$crate=$pkg/lib/rattle/$crate.rti"); done
(IFS=,; cd "$tmp/unproved" && "$pkg/bin/rattle" build --unproved --crate-name hello --output "$tmp/unproved/hello" \
  --library-crates "${std_crates[*]}" "${libraries[@]}" hello=main.rt,core,std)
[ "$("$tmp/unproved/hello")" = "$expected" ] || die "the unproved hello printed something else"

step "proved build with bare rattle steps"
# As coil runs them: every option is from lib/rattle/, and the environment has nothing else.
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

cp "$hello_source" "$bare/main.rt"
rattle_step theorem hello hello.theorem "${logic_options[@]}" "${direct[@]}" "${contracts[@]}" --untracked main.rt
rattle_step verdict hello hello "${linux_logic_options[@]}" "${verdict_inputs[@]}" "${theorems[@]}" hello.theorem
chmod +x "$bare/hello"
[ "$("$bare/hello")" = "$expected" ] || die "the hello proved with bare steps printed something else"

# hello's test, as coil test builds it: the crate with its tests, and the package's two harnesses over it.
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
# The list has a line for each test: its id, its name and how it has to end, if that isn't by returning. A harness exits
# with 50 after its test returned, and with 52 if it hasn't the test.
[ "$(wc -l < "$bare/tests.list")" = 1 ] || die "hello has one test, but the list is: $(cat "$bare/tests.list")"
read -r id test_name _ < "$bare/tests.list"
[[ $test_name == *has_a_greeting* ]] || die "the list of hello's tests has $test_name"
[[ $id =~ ^[0-9a-f]+$ ]] || die "the id of hello's test is '$id'"
absent=${id//?/0}
[ "$id" != "$absent" ] || die "the id of hello's test is all zeros, which stands for a test that isn't there"
for run in "$id 50" "$absent 52"; do
  status=0
  timeout 60 "$bare/plain" "${run% *}" < /dev/null > "$bare/tests.log" 2>&1 || status=$?
  [ "$status" = "${run#* }" ] || die "test ${run% *} of hello's harness exited with $status, not ${run#* }: $(cat "$bare/tests.log")"
done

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

step "coil"
# As a user runs it, but for spool: the package's own coil, with an environment of nothing else. It takes the toolchain
# that it is in. It has no network, where the machine lets a test do without one.
user=$tmp/user
mkdir -p "$user/home"
offline=(unshare -rn)
if ! "${offline[@]}" true 2> /dev/null; then
  say "SKIPPED: this machine allows no network namespace (unshare -rn), so coil has the network"
  offline=()
fi
# run_coil FOLDER ARGUMENT...: its status is coil's, and both of its streams go to $user/log.
run_coil() {
  local folder=$1
  shift
  (cd "$folder" && env -i HOME="$user/home" PATH=/usr/bin:/bin "${offline[@]}" "$pkg/bin/coil" "$@") > "$user/log" 2>&1 < /dev/null
}
coil_passes() { run_coil "$@" || die "coil ${*:2} failed: $(cat "$user/log")"; }
said() { grep -qF -- "$1" "$user/log" || die "coil didn't say '$1': $(cat "$user/log")"; }
coil_passes "$user" new hello
hello=$user/hello
coil_passes "$hello" -v build
said "toolchain $pkg (coil's own)"
said "[proved]"
coil_passes "$hello" run
said "Hello, world!"
coil_passes "$hello" test
said "test result: ok"
coil_passes "$hello" fmt --check
cp "$hello/src/main.rt" "$user/formatted.rt"
sed -i 's/^    / /' "$hello/src/main.rt"
! cmp -s "$user/formatted.rt" "$hello/src/main.rt" || die "the template has no indented line to spoil"
if run_coil "$hello" fmt --check; then die "coil fmt --check passed a file that isn't formatted"; fi
said "Diff in"
coil_passes "$hello" fmt
cmp "$user/formatted.rt" "$hello/src/main.rt" || die "coil fmt didn't format hello as it was"
# A goal that is false isn't proved, so there is no program.
printf '\nfn two() -> u8\n    ensures { result ≡ 3 }\n{\n    2\n}\n' >> "$hello/src/main.rt"
if run_coil "$hello" build; then die "coil proved a false claim"; fi
said "result ≡ 3"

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
