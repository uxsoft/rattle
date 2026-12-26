#!/usr/bin/env bash
# Proves and tests the fork of the library (make std-test; std/FORK.md has its timings).
#
#   tools/std-test.sh [FOLDER..]    default: all of the tests. Else those in the folders, such as library/std/tests/net,
#                                   or a single one, such as library/std/tests/net/echo. Paths are in upstream's rattle/.
#
# It runs what upstream runs for its library, without Bazel:
#
#   - the proofs of the logic, and of every crate of the library with its #[test]s;
#   - the crates and programs in library/*/tests/: each is proved, unless upstream says that it isn't, and each program
#     runs as it is, from the baseline generator, at O3 if it asks for that, and in the interpreter;
#   - upstream's own tests of std::net, in its tests/library/net.
#
# Nothing comes from a package or from the store but the compiler, so every proof is checked here. In out/std-test/,
#
#   root/      a module root as std/fork.sh tree makes it: upstream's checkout at the pin, with std/'s library and logic in
#              place of upstream's, and, when std/ changes the logic, the compiler that tools/std-compiler.sh rebuilt for it
#   std/       where the first coil (tools/first-coil.sh) proves and builds all of that, with `coil internal-std test`
#   work/      what it made, which stays, so that a second run proves and builds only what changed. Delete it for a run
#              from nothing.
#   results/   what each test wrote, and why it failed
#
# tools/std-tests.awk reads what the tests are from the BUILD.bazel files beside them, which nothing else reads any
# more, and stops at anything that it doesn't know. How a test runs is upstream's rattle/tests/defs.bzl, followed here by
# hand, so the script stops when that file isn't the one that was followed.
#
# Every program runs in a network namespace of its own, with a loopback and nothing else, as in Bazel's sandbox: tests
# that open sockets can't meet, or reach anything outside. It has a namespace of processes too, so whatever it started
# ends with it, and with this script. It runs in an empty folder with the files that its test names,
# and with no variable of yours. Unlike in Bazel's sandbox, it could write to your other files.
set -euo pipefail
shopt -s inherit_errexit
source "$(dirname "$0")/../dist/lib.sh"
export LC_ALL=C

followed=d038d75335142c1b46ee4d97b9c93c033edde968a8177b9b92d192adaadb4c21
# Without these, a change of the files' form could drop the tests of sockets in silence.
expected=(library/std/tests/system/dns:server_test tests/library/net:sockets_test)
# Upstream's --test_timeout for a small test, in seconds.
limit=600

# isolated COMMAND..: becomes that command, in a network and a tree of processes of its own, as the same user, with none
# of the rights that made them. When the command ends, or this process or the one that started it is killed, all that is
# left in the tree is killed too. unshare itself ignores Ctrl-C and SIGTERM.
isolated() {
  exec setpriv --pdeathsig KILL unshare --user --map-current-user --keep-caps --net \
    --pid --fork --kill-child --mount-proc sh -c \
    'ip link set lo up && exec setpriv --ambient-caps=-all --inh-caps=-all "$@"' sh "$@"
}

# run_one NUMBER: runs the test in that line of $work/tests, and leaves ok, or why it failed, in $results/NUMBER.
# xargs calls it, in a shell of its own.
run_one() {
  local folder name how status input output ulimits arguments variables signal
  # Each field ends with \037, so that read gives an empty one too.
  IFS=$'\037' read -r folder name how status input output ulimits arguments variables signal < <(sed -n "$1p" "$work/tests")
  local result=${results:?}/${1:?} files place program script word words=() code=0 dep
  mkdir -p "$result/tmp" "$result/run"
  exec > "$result/said" 2>&1
  if [ "$how" != errors ]; then
    files=$(awk -F'\t' -v folder="$folder" -v name="$name" '$1 == folder && $2 == name { print $3 }' "$work/made")
    if [ -z "$files" ]; then
      echo "it wasn't built; see above"
      return 0
    fi
  fi
  place=$result/run/$folder
  mkdir -p "$place"
  for word in "$input" "$output"; do
    if [ -n "$word" ]; then mkdir -p "$(dirname "$place/$word")"; cp -L "$module/$folder/$word" "$place/$word"; fi
  done
  input=${input:+$folder/$input} output=${output:+$folder/$output}
  script=$result/script
  # It fails too if only one of them ends with a newline, or is binary.
  local compared="diff -u --label 'should print' --label printed ${output:-/dev/null} \"\$TEST_TMPDIR/output\""
  {
    case $how in
      run)
        program=$folder/${name%_test}
        ln "$here/$files" "$result/run/$program" 2> /dev/null || cp "$here/$files" "$result/run/$program"
        while IFS= read -r -d $'\036' word; do echo "ulimit $word || exit"; done <<< "$ulimits"
        while IFS= read -r -d $'\036' word; do printf "%s='%s' " "${word%%=*}" "${word#*=}"; done <<< "$variables"
        printf '%s ' "$program"
        while IFS= read -r -d $'\036' word; do words+=("'$word'"); done <<< "$arguments"
        [ ${#words[@]} -gt 0 ] || words=("\"\$TEST_TMPDIR\"")
        printf '%s < %s > "$TEST_TMPDIR/output"' "${words[*]}" "${input:-/dev/null}"
        if [ -n "$signal" ]; then
          # Sent once the program has printed something.
          printf ' &\nwhile [ ! -s "$TEST_TMPDIR/output" ] && kill -0 $!; do sleep 0.01; done\nkill -%s $!\nwait $!' "$signal"
        fi
        printf '\nstatus=$?\necho "exited with $status, and should with %s"\n' "$status"
        printf '[ $status = %s ] && %s\n' "$status" "$compared"
        ;;
      interpret)
        # A shell reports 132 for a program that dies of SIGILL, a panic, and 133 for SIGTRAP, an overflow.
        case $status in 132 | 133) word='aborted.*' ;; *) word="returned $status" ;; esac
        printf '"%s" interpret --crate-name %s --output "$TEST_TMPDIR/outcome"' "$rattle" "${name%_interpreter_test}"
        for program in $files; do printf ' "%s"' "$here/$program"; done
        printf ' > "$TEST_TMPDIR/output" || exit\ncat "$TEST_TMPDIR/outcome"; echo; echo "should have %s"\n' "$word"
        printf 'head -n 1 "$TEST_TMPDIR/outcome" | grep -qx "%s" && %s\n' "$word" "$compared"
        ;;
      errors)
        # The messages name the source as it is given, so the step runs in its folder.
        printf 'top=$PWD\ncd %s\n"%s" object --baseline --crate-name app --output /dev/null' "$(dirname "$input")" "$rattle"
        while IFS= read -r -d $'\036' dep; do words+=("$here/target/build/${dep#library/}/${dep#library/}"); done <<< "$arguments"
        for dep in "${words[@]}"; do printf ' --interface "%s.rti"' "$dep"; done
        for dep in "${words[@]}"; do printf ' --codegen-interface "%s.rtc"' "$dep"; done
        printf ' "%s" 2> "$TEST_TMPDIR/errors"\n' "$(basename "$input")"
        printf '[ $? = 1 ] && diff -u --label "should say" --label said "$top/%s" "$TEST_TMPDIR/errors"\n' "$output"
        ;;
    esac
  } > "$script"
  # In the background, so that a signal ends the wait at once, and with it the test. bash has such a command ignore
  # Ctrl-C, which a test must not inherit.
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  (
    cd "$result/run"
    isolated env -i --default-signal=INT,QUIT PATH=/usr/local/bin:/usr/bin:/bin HOME="$result/tmp" TMPDIR="$result/tmp" TEST_TMPDIR="$result/tmp" \
      timeout --kill-after=10 "$limit" sh "$script" 6>&-
  ) &
  wait $! || code=$?
  if [ "$code" -eq 0 ]; then
    touch "$result/ok"
    # Some leave large files.
    chmod -R u+w "${result:?}/tmp" "${result:?}/run"
    rm -rf "${result:?}/tmp" "${result:?}/run"
  elif [ "$code" -eq 124 ] || [ "$code" -eq 137 ]; then
    echo "it took more than $limit seconds"
  fi
}
if [ "${1:-}" = --run-one ]; then
  run_one "$2"
  exit 0
fi

for tool in unshare setpriv ip timeout xargs; do
  command -v "$tool" > /dev/null || die "$tool is not installed (unshare and setpriv are in util-linux, ip is in iproute2)"
done
said=$(isolated true 2>&1) ||
  die "a test has to run in namespaces of its own, for its network and its processes, and this machine doesn't let you make them: ${said:-no reason given}. Nothing was run on the real network. Ubuntu 24.04 forbids it with the sysctl kernel.apparmor_restrict_unprivileged_userns, others with user.max_user_namespaces or kernel.unprivileged_userns_clone; containers often do too"

work=$root/out/std-test
upstream=$store/upstream/$pin
[ "$(cat "$upstream.built" 2> /dev/null)" = "$pin" ] || die "the pin isn't bootstrapped in $store; run make toolchain"
"$root/std/fork.sh" check
[ "$(sha256sum < "$upstream/rattle/tests/defs.bzl")" = "$followed  -" ] ||
  die "upstream's rattle/tests/defs.bzl isn't the one that this script follows. Read what changed (std/FORK.md, \"Rebasing\"), change tools/std-test.sh and tools/std-tests.awk to match, and then the hash in here"

mkdir -p "$work"
exec 6> "$work/lock"
flock --nonblock 6 || { say "waiting for another run in $work"; flock 6; }

options=()
if "$root/std/fork.sh" logic-changed || [ -n "${SPOOL_STD_REBUILD:-}" ]; then
  say "std/ changes the logic; its proofs need the compiler built for it"
  options=(--compiler-checkout "$("$root/tools/std-compiler.sh")")
fi
"$root/std/fork.sh" tree "$work/root" "${options[@]}"
module=$work/root/rattle
coil=${COIL:-}
[ -n "$coil" ] || coil=$("$root/tools/first-coil.sh")
coil=$(realpath "$coil")
here=$(COIL=$coil "$root/tools/dev-toolchain.sh" --tree "$work/root" --work "$work" --folder)
rattle=$here/base/bin/rattle

# The tests, as the BUILD files have them.
ln -sfn "$module/tests" "$here/tests"
logic=$here/base/lib/rattle/logic
(
  cd "$module"
  # library/<crate>/BUILD.bazel is for std/crates.toml, which std/fork.sh check compared with it.
  mapfile -t files < <(find -L library/*/*/ tests/library/net/ -name BUILD.bazel | sort)
  awk -v toml="$here/tests.toml" -v rows="$work/all" -v logic="$here/own_logic.libraries" \
    -f "$root/tools/std-tests.awk" "${files[@]}"
) || die "the library's BUILD.bazel files can't be read"
# The logic that one of them adds to ours, with its hashes, as upstream's rule makes them.
cp "$logic/linux_logic.hashes" "$here/own_logic.hashes"
while IFS=$'\t' read -r library folder; do
  mapfile -t files < <(find -L "$here/base/$folder" -name '*.antt' -printf '%P\n' | sort)
  [ ${#files[@]} -gt 0 ] || die "the logic's library $library has no files in $here/base/$folder"
  bash "$module/bazel/hash_library.sh" "$library" "$here/base/$folder" "${files[@]}" >> "$here/own_logic.hashes"
done < "$here/own_logic.libraries"
cat "$logic/linux_logic.libraries" "$here/own_logic.libraries" > "$logic/tests_logic.libraries"
mv "$here/own_logic.hashes" "$logic/tests_logic.hashes"
ln -sfn ../../../../target/build/logic/checked-tests "$logic/checked-tests"

# What coil builds of them. It doesn't know the errors_test, which needs only the library, so a path that names nothing
# else stands for the test's folder.
folders=("$@")
if [ $# -eq 0 ]; then
  cp "$work/all" "$work/tests"
  for test in "${expected[@]}"; do
    grep -qF "${test%:*}"$'\037'"${test#*:}"$'\037' "$work/tests" || die "$test isn't among the tests"
  done
else
  # As coil_core::fork_tests::select has it: a folder, at any depth, or one crate's folder and name.
  while IFS= read -r line; do
    IFS=$'\037' read -r folder name how _ <<< "$line"
    name=${name%_test} name=${name%_interpreter} name=${name%.baseline} name=${name%.o3} name=${name%.o3_crates}
    is_in=
    for ((i = 0; i < $#; i++)); do
      path=${*:i+1:1}
      [[ $folder/$name/ == "$path"/* ]] || continue
      is_in=1
      if [ "$how" = errors ] && [ "$path" = "$folder/$name" ]; then folders[i]=$folder; fi
    done
    if [ -n "$is_in" ]; then printf '%s\n' "$line"; fi
  done < "$work/all" > "$work/tests"
fi
total=$(wc -l < "$work/tests")

say "proving the logic and the library, and proving and building its tests"
start=$SECONDS
status=0
(cd "$here" && "$coil" internal-std test tests.toml "${folders[@]}" 6>&-) > "$work/made" || status=$?
# coil ends by itself after Ctrl-C and the like, with the status of a program that the signal ended.
case $status in 129 | 130 | 143) say "interrupted; no test was run"; exit "$status" ;; esac
say "built in $(duration $((SECONDS - start)))"

results=$work/results
if [ -d "${results:?}" ]; then
  chmod -R u+w "${results:?}"
  rm -rf "${results:?}"
fi
mkdir "$results"
export work results here module rattle limit
say "running $total tests"
# What fails leaves no `ok`, so xargs's own status says nothing new. The lock stays held until the last of them ends.
seq "$total" | xargs -P "$(nproc)" -I{} "$root/tools/std-test.sh" --run-one {} || true

failed=0
for ((i = 1; i <= total; i++)); do
  [ ! -e "$results/$i/ok" ] || continue
  failed=$((failed + 1))
  IFS=$'\037' read -r folder name _ < <(sed -n "${i}p" "$work/tests")
  {
    echo "FAILED  $folder:$name ($results/$i)"
    head -c 4000 "$results/$i/said" 2> /dev/null | sed 's/^/    /' || true
  } >&2
done
elapsed=$(duration $((SECONDS - start)))
# A crate that is only proved has no test to run, so this alone tells of one that isn't.
[ "$status" -eq 0 ] || say "error: not all was proved and built; see above"
[ "$failed" -eq 0 ] || die "$failed of the fork's $total tests failed, after $elapsed"
[ "$status" -eq 0 ] || die "failed after $elapsed, though each of the $total tests that ran passed"
say "the fork's library and logic are proved and its $total tests pass, in $elapsed"
