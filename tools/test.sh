#!/usr/bin/env bash
# Proves and tests every crate of this repository, templates of `coil new` included, and compares what the programs that
# we ship take on trust with the reviewed list (tools/test-axioms.sh).
#
#   tools/test.sh [coil test's arguments]
#
# tools/coil.sh says what the tests get of your environment. It alone is enough to test one crate:
# `tools/coil.sh test -p <crate>`.
set -euo pipefail
if [ -n "${COIL:-}" ]; then COIL=$(realpath "$COIL"); export COIL; fi
cd "$(dirname "$0")/.."

tools/coil.sh build
tools/coil.sh test "$@"
tools/test-axioms.sh crates/sys/axioms.txt target/debug/{coil,spool}{,.axioms}
