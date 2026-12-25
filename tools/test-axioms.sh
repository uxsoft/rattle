#!/usr/bin/env bash
# Checks what proved programs take on trust: that each has a verdict, and that its axioms are those that we have
# reviewed. The reviewed text, crates/sys/axioms.txt, is the list as a verdict writes it (NAME.verdict.axioms),
# then the files of crates/sys/specs/, since the list only names the definitions that its clauses cite.
#
#   tools/test-axioms.sh <axioms.txt> <file>...
#   tools/test-axioms.sh --print <axioms.txt> <NAME.verdict.axioms>
#
# The files are the programs and their lists, as Bazel gives a proved binary's outputs. Each program needs its list
# beside it. The specs are in specs/, next to axioms.txt. `make test` runs this on spool and coil
# (//crates/sys:axioms_test), and build_static in dist/lib.sh on the binaries that we ship. If a change to
# crates/sys/src/libc.rt or to the specs is meant to change the text, say in crates/sys/README.md why each new axiom
# holds, and write it again:
#
#   make build
#   tools/test-axioms.sh --print crates/sys/axioms.txt bazel-bin/crates/spool/spool.verdict.axioms > axioms.new
#   mv axioms.new crates/sys/axioms.txt
set -euo pipefail
export LC_ALL=C

usage() { echo "usage: test-axioms.sh [--print] <axioms.txt> <file>..." >&2; exit 2; }

# What a program with this list trusts.
trusted() {
  local spec found=0
  cat "$1"
  while IFS= read -r spec; do
    found=1
    printf '\n==== specs/%s\n\n' "$spec"
    cat "$specs/$spec"
  done < <(cd "$specs" && find -L . -type f | sed 's|^\./||' | sort)
  [ "$found" = 1 ] || { echo "no specs in $specs" >&2; return 1; }
}

print=0
if [ "${1:-}" = --print ]; then print=1; shift; fi
[ $# -ge 2 ] || usage
expected=$1
specs=$(dirname "$expected")/specs
shift
if [ "$print" = 1 ]; then
  [ $# = 1 ] || usage
  trusted "$1"
  exit
fi

checked=0 failed=0
for program in "$@"; do
  case $program in *.verdict.axioms) continue ;; esac
  checked=$((checked + 1))
  list=
  for file in "$@"; do
    if [ "$file" = "$program.verdict.axioms" ]; then list=$file; fi
  done
  if [ -z "$list" ]; then
    echo "$program has no list of axioms, so it isn't proved" >&2
    failed=1
  elif ! actual=$(trusted "$list"; echo .) || ! diff -u "$expected" <(printf %s "${actual%.}"); then
    echo "$program doesn't trust just what was reviewed, $expected" >&2
    failed=1
  fi
done
[ "$checked" -gt 0 ] || { echo "no program was given" >&2; exit 1; }
[ "$failed" = 0 ] || exit 1
echo "$checked program(s) trust just the reviewed axioms"
