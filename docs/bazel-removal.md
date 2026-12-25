# Removing Bazel

What Bazel does for spool and coil today, why coil can do without it, and the tickets that get there. Nothing here is implemented yet. Checked against upstream `3237c1496` on 2026-12-25.

## Where Bazel is used

Bazel orchestrates. Upstream's rules (`rattle/bazel/*.bzl`) run `rattle` subcommands in order, cache their results, run them in parallel within memory limits, and sandbox them. `rattle` itself does the compiling and the proving, with AnTT linked in.

- **spool** never uses Bazel.
- **coil** needs it for every proved `build`, `run` and `check`, and for `test`, `--unproved` or not. Without `bazel` on `PATH` it downloads Bazelisk, which downloads Bazel, which downloads rule modules. `coil clean` only stops its server. `new`, `init`, `fmt`, `add`, `update` and `build --unproved` don't need it.

| Where | Today | Replaced by |
|---|---|---|
| A. Users' machines | coil writes a module in `target/bazel/` and runs Bazel | coil runs the `rattle` steps itself |
| B. This repository | `make build`, `test`, `run`, `fmt`, `coil-e2e`, and the static release builds | coil builds this repository as a workspace |
| C. Packages and the library fork | recording proof results, std's code, `rattle-format`, `make std-test` | coil, and scripts in `dist/` and `tools/` |

Bootstrapping the compiler doesn't run Bazel: upstream's `bootstrap.sh` calls the steps directly. `tools/toolchain.sh` only installs Bazelisk for the rest.

Decisions: coil's Bazel path is replaced outright, not kept as a fallback, and toolchain packages stop shipping a Bazel module. People who use Rattle from their own Bazel projects will need upstream's.

## The steps

For a crate whose dependencies are built. "Library" below means the seven std crates, `core os access heap global alloc std`, in that order.

| Step | Reads | Writes |
|---|---|---|
| `interface` | sources; `.rti` and `.rtc` of direct dependencies | `.rti`, and `.rtc` with `--codegen-output` |
| `bodies` | the same | `.rtb`, and `.rtg` with `--export-output` |
| `object` (unproved builds) | own `.rtb`; every `.rtg` below (dev) or every `.rtb` below (`-O3`) | `.rts` |
| `contracts` (libraries, and crates with their tests) | sources; `specs/`, `lemmas/` and `proofs/Impls*`; `.rti` of direct dependencies; `.contracts` of those and of the library, each with its `.below` beside it | `.contracts`, `.below`, `.layouts`, `.records` |
| `theorem` | sources; `proofs/`; the same `.rti` and `.contracts`; own `.contracts`, or for a program its `specs/` | `.theorem` |
| `typing` (libraries) | own `.theorem`; every `.contracts` and `.layouts` below | the typed theorem, or for a `--sliced` library only `passed` |
| `verdict` (programs) | every theorem, dependencies first; every `.rtb`, as hints | the executable |
| `link` (unproved programs) | every `.rts` | the executable |
| `imports`, `cc`, then `link --image` (programs with C FFI) | every `.rts` | an ELF object, the image, the executable |
| `test-list` | sources with `--tests`; `.rti` and `.rtc` | each test's id, name and expected ending |

Every proving step also takes the logic: `--logic NAME=FOLDER` for each library in the order of `bazel/BUILD.bazel`, `--logic-hashes` (written by `bazel/hash_library.sh`) and `--checked-logic`.

A test build compiles and proves the crate again with `--tests`, makes a second theorem that is given the crate's own contracts (`linked-theorem`), and gets a verdict for two harnesses, `bazel/harness/plain.rt` and `with_io.rt`. With `--if-io-tests`, the second is an empty file if no test has `io` clauses.

## What was tried

By hand, in a scratch folder, with the package `0.1.3+3237c1496.std.c28e15ccb` and no Bazel. The library's contracts and theorems and the checked logic came from its `share/rattle/build/checked/*.tar`, unpacked. The call table's sources (`logic/linux/table`, which Bazel generates) came from the bootstrapped checkout's `build/call-table/`.

| Check | Result |
|---|---|
| Prove `coil new`'s hello, and run it | Passed. `theorem` took 0.8 s, `verdict` and the run 2.0 s |
| `ensures { result ≡ 3 }` on a function that returns 2 | Refused: status 1, and no theorem written. With `≡ 2` the same crate is proved, given a `proofs/Lib.antt` with the default tactic |
| A program that uses a proved library (`contracts`, `theorem`, `typing`, `verdict`) | Passed, and ran |
| Edit only a function's body in that library | `.rti`, `.rtc`, `.contracts`, `.layouts` and `.below` came out byte for byte the same, so its dependents' own steps needn't run again. Its theorem, and so the program's verdict, do |
| hello's test, with both harnesses, run by upstream's `run_tests.sh` | `1 passed, 0 failed`; the `io` harness was empty, as expected |
| A program over `crates/sys` that starts a child, linked against glibc by `cc` | Passed. No rustc |
| The same, linked statically with the musl of the pinned Rust toolchain (`self-contained/`) | Passed. No `INTERP`, no dynamic section |
| `checked_linux_logic` in place of `checked_logic` | Passed for hello's `theorem` and a library's `contracts`, but the contracts' bytes differ from those made with the other logic |

Most of these ran side by side, so take the times as rough. What wasn't tried: `-O3` verdicts, a crate with `const-eval` or unproved modules, a test with `io` clauses, proving the library itself, and comparing an executable with the one that Bazel makes. Ticket 21 does that comparison.

The commands, shortened. `$S` stands for the scratch folder, `$C` for the package's `lib/rattle`, `$L` for the unpacked `library/`, and `LOGIC` for the logic's options:

```sh
rattle theorem --crate-name hello --output hello.theorem --threads 12 LOGIC \
  --interface $C/core.rti --interface $C/std.rti \
  --contracts $L/core/core.contracts ... --contracts $L/std/std.contracts --untracked src/main.rt
rattle verdict --crate-name hello --output hello --threads 12 LOGIC \
  --bodies $C/core.rtb ... --bodies $C/std.rtb $L/core/core.theorem ... $L/std/std.theorem hello.theorem

# Foreign code, once each crate has its .rts
rattle imports --crate-name app --output imports.o $C/core.rts ... sys.rts app.rts
cc imports.o -o image                                   # or, for musl, with $X = .../self-contained:
cc -static -nostdlib -nostartfiles $X/crt1.o $X/crti.o imports.o $X/libc.a -lgcc -lgcc_eh $X/libc.a $X/crtn.o -o image
rattle link --unproved --crate-name app --output app --image image $C/core.rts ... sys.rts app.rts
```

### What a package has to carry

Unpacked, the proof results are about 3 GB, mostly `core`'s and `std`'s:

| | Size |
|---|---|
| `core.theorem`, `std.theorem` | about 880 MB each |
| `core`'s and `std`'s contracts, with their side files | 519 MB and 434 MB |
| `checked_logic`, `checked_linux_logic` | about 160 MB each |
| Everything else | under 170 MB |

The Linux logic is the other one plus one library, so if it serves every step, as it did the two that were tried, a package needs only that. The library then has to be proved with it too, since the choice shows in the contracts' bytes. This saves 160 MB, not more: the theorems are the bulk, and every verdict reads them.

## What coil takes on

Upstream's threat model trusts Bazel not to supply a stale proof, and warns of stale proofs outside it. AnTT calls its cache its weakest part. So coil has to:

- **Key each step** on the SHA-256 of the compiler, the arguments and the contents of every input, never on times or paths alone.
- **Empty `<output>.cache`** before each proving step. AnTT trusts what it finds there, and Bazel empties it.
- **Hash sources before and after a step**, and drop the result if they changed in between.
- **Write to a temporary name** and rename on success only, with a lock on `target/`.
- **Prove what `rattle_binary` proves**: the program's own tests crate, and every crate below it with its tests. Always run `typing` for a library, which nothing else enforces outside Bazel.
- **Limit parallel steps by memory** as well as by cores, starting from the figures in `proofs.bzl`, and set the `GLIBC_TUNABLES` of `malloc.bzl`.
- **Do without a sandbox**: name every input on the command line, clear the environment, and say in the docs that a build no longer runs in one.

## Tickets

| # | Ticket | Needs |
|---|---|---|
| 18 | Packages: ship proof results as plain files | – |
| 19 | coil_core: the build graph, proved | – |
| 20 | coil: run the graph for build, run and check | 18, 19 |
| 21 | coil: test on the new engine, then delete Bazel. **From here users need no Bazel** | 20 |
| 22 | Coil.toml: C FFI and per-target options | 21 |
| 23 | Build this repository with coil | 22 |
| 24 | dist: build packages without Bazel, and drop the Bazel module | 23 |
| 25 | std-test without Bazel, and the last of it | 24 |

**What stays:** the vendored `BUILD.bazel` files in `std/library/`, unused, so that a rebase of the fork stays simple. Upstream's tests of its own compiler remain Bazel's; we don't run them.

**Risks:** a mistake in coil's keys could accept a stale proof, so tickets 19 to 21 must test that directly. Upstream may change its rules, so each rebase of the pin must compare `rattle/bazel/` with the last one. Ticket 25 is the least certain, since it replaces upstream's test macros.
