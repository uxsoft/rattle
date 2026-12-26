# Removing Bazel

What Bazel did for spool and coil, why they can do without it, and the tickets that get there. Ticket 18 is done: packages ship the proof results as plain files ([`dist/README.md`](../dist/README.md#proof-results)). So is ticket 19: `coil_core` plans the steps and gives each one's key ([its README](../crates/coil_core/README.md#the-build-graph)). Tickets 20 and 21 are done too: coil runs those steps itself ([how](#coils-own-engine)), after [a comparison](#the-two-engines-compared) with what it built through Bazel, and **its users need no Bazel**. So is ticket 22: `Coil.toml` says all that our `BUILD.bazel` files did ([how](#from-buildbazel-to-coiltoml)). With ticket 23, coil builds this repository, itself included ([how](#how-this-repository-builds-itself)). With ticket 24, packages are built without Bazel, and are no Bazel module any more ([how](#packages-without-bazel)). With ticket 25, `make std-test` runs the fork's tests without it ([how](#the-forks-tests-without-bazel)). **Nothing here uses Bazel any more.** Checked against upstream `3237c1496` on 2026-12-26.

## Where Bazel is used

This is how it was before ticket 18.

Bazel orchestrates. Upstream's rules (`rattle/bazel/*.bzl`) run `rattle` subcommands in order, cache their results, run them in parallel within memory limits, and sandbox them. `rattle` itself does the compiling and the proving, with AnTT linked in.

- **spool** never uses Bazel.
- **coil** needed it for every proved `build`, `run` and `check`, and for `test`, `--unproved` or not. Without `bazel` on `PATH` it downloaded Bazelisk, which downloaded Bazel, which downloaded rule modules. `new`, `init`, `fmt`, `add`, `update` and `build --unproved` didn't need it.

| Where | Before | Replaced by |
|---|---|---|
| A. Users' machines. Done | coil wrote a module in `target/bazel/` and ran Bazel | coil runs the `rattle` steps itself |
| B. This repository. Done | `make build`, `test`, `run`, `fmt`, `coil-e2e`, and the static release builds | coil builds this repository as a workspace |
| C. Packages and the library fork. Done | recording proof results, std's code, `rattle-format`, `make std-test` | coil, and scripts in `dist/` and `tools/` |

Bootstrapping the compiler doesn't run Bazel: upstream's `bootstrap.sh` calls the steps directly. `tools/toolchain.sh` only installed Bazelisk for the rest.

Decisions: coil's Bazel path was replaced outright, not kept as a fallback, and toolchain packages stop shipping a Bazel module. People who use Rattle from their own Bazel projects will need upstream's.

## The steps

For a crate whose dependencies are built. "Library" below means the seven std crates, `core os access global alloc heap std`, in that order, which upstream's rules give them in everywhere. (`unproved_command`, for a build from sources, uses another that also works.)

| Step | Reads | Writes |
|---|---|---|
| `interface` | sources; `.rti` and `.rtc` of direct dependencies | `.rti`, and `.rtc` with `--codegen-output` |
| `bodies` | the same | `.rtb`, and `.rtg` with `--export-output` |
| `object` (unproved dev builds, and any unproved program with C FFI) | own `.rtb`; every `.rtg` below (dev), or every `.rtb` below (`-O3`, only with C FFI; the library's own are its `.rto`) | `.rts` |
| `build --unproved -O3` (unproved `-O3` programs without C FFI, in one step) | `NAME=<crate>.rti` for the program and every crate below it, dependencies first, with the `.rtb` beside each | the executable |
| `contracts` (libraries, and crates with their tests) | sources; `specs/`, `lemmas/` and `proofs/Impls*`; `.rti` of direct dependencies; `.contracts` of those and of the library, each with its `.below` beside it | `.contracts`, `.below`, `.layouts`, `.records` |
| `theorem` | sources; `proofs/`; the same `.rti` and `.contracts`; for a library, its own `.contracts` with the `.below` and `.records` beside it, or for a program and a crate with its tests what `contracts` reads of `specs/`, `lemmas/` and `proofs/Impls*` | `.theorem` |
| `theorem` again, as `linked-theorem` (crates with their tests) | what a library's `theorem` reads, `.below` and `.records` included | `.linked-theorem` |
| `typing` (libraries) | own `.theorem`; every `.contracts` and `.layouts` below | the typed theorem, or for a `--sliced` library only `passed` |
| `verdict` (programs) | every theorem, dependencies first: the library's `.theorem`, since it is `--sliced`, but the typed theorem of any other library, and the `.linked-theorem` of a crate with its tests; every `.rtb`, as hints | the executable |
| `link` (unproved dev programs) | every `.rts` | the executable |
| `imports`, `cc`, then `link --image` (unproved programs with C FFI) | every `.rts`; for `cc`, the system's libc and libraries, or the package's musl | an ELF object, the image, the executable |
| `imports`, `cc`, then `verdict --image --axiom` (proved programs with C FFI) | the same, from dev objects at every level, and what `verdict` reads, but the program's typed theorem: it is proved as a library is, over its own `.contracts` | the same, and the list of the axioms, `<executable>.axioms` |
| `test-list` | sources with `--tests`; `.rti` and `.rtc` | each test's id, name and expected ending |

**Files that no argument names.** `rattle` finds `.below` and `.records` beside a `.contracts`, `.rtb` beside a `.rti` that `build` is given, and a crate's modules from its root. The graph has to list them as inputs all the same. A crate's `.records` changes when a dependency's contracts do, even if its own `.contracts` doesn't, and then its theorem has to be made again. Only the crate's own theorem reads it.

**Other details**, found with `bazel aquery`:

- `contracts` alone gets `--library-crates`, and every proving step `--threads 12`, though it reserves 1 processor. It reserves four fifths of the memory in `proofs.bzl`: 1520 MB for `contracts`, 3520 for `theorem`, 880 for `typing` and 4000 for `verdict`.
- Compiling steps always get their dependencies' `.rtc`, proving steps only with `const-eval`.
- `typing` reads the `.contracts` and `.layouts` of every crate below, and no `.below`.
- The `io` harness gets `--if-io-tests` in `theorem` and `verdict`, for each interface that it depends on.
- A proved test also needs the theorem of each harness's own tests crate, though a harness has no tests.
- Bazel requests a library's `.rtb`, `.rts` and `.rtg` too, so that an error in a body shows with no program linked.

**The logic.** Every proving step also takes `--logic NAME=FOLDER` for each library in the order of `bazel/BUILD.bazel`, `--logic-hashes` (written by `bazel/hash_library.sh`) and `--checked-logic`. There are two sets of these, each with its own hashes file and checked folder:

- `verdict` always needs the **Linux logic**, `linux_logic` with `checked_linux_logic`: it cites `RattleLinuxHost`, which only that has.
- `contracts`, `theorem` and `typing` take the **ordinary logic**, `logic` with `checked_logic`, in upstream's rules.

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
| `verdict` with the ordinary logic | Refused: "module `RattleLinuxHost.Host`: not found" |
| A library's `theorem` without the `.records`, or the `.below`, beside its contracts | Refused: "can't read", for each |
| hello, unproved at `-O3`, by one `build` and by `object` and `link` | Both ran, but the executables differ (86,736 and 88,168 bytes) |
| A first coil, from the bootstrapped `rattle` and sources alone: std from `std/library/`, then coil's crates, unproved, linked with `cc` | Passed in 3 s. It printed its version and made a package with `coil new` |
| `rattle-format`, by one `rattle build --unproved` of its eight crates over the package's std | Passed, `const-eval` included. It formatted 381 files of ours exactly as the package's `bin/rattle-format` did |
| `checked_linux_logic` in place of `checked_logic` | Passed for hello's `theorem` and a library's `contracts`, but the contracts' bytes differ from those made with the other logic |

Most of these ran side by side, so take the times as rough. What wasn't tried: `-O3` verdicts, a proved crate with `const-eval` or unproved modules, a test with `io` clauses, proving the library itself, and comparing an executable with the one that Bazel makes. Ticket 21 [did all of that](#the-two-engines-compared), but for proving the library.

The commands, shortened. `$S` stands for the scratch folder, `$C` for the package's `lib/rattle`, `$L` for the unpacked `library/`, and `LOGIC` and `LINUX_LOGIC` for the options of the two logics above:

```sh
rattle theorem --crate-name hello --output hello.theorem --threads 12 LOGIC \
  --interface $C/core.rti --interface $C/std.rti \
  --contracts $L/core/core.contracts ... --contracts $L/std/std.contracts --untracked src/main.rt
rattle verdict --crate-name hello --output hello --threads 12 LINUX_LOGIC \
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

It also has to carry what Bazel generates today, without which no proving step can run on a user's machine:

- **the call table's sources**, the folder for `--logic RattleCallTable=`. Upstream's `bootstrap/steps.sh` (`write_call_table`) makes them too, and leaves them in a bootstrapped checkout's `build/call-table/`;
- **the logic's hashes files**, for `--logic-hashes`, one for each logic that ships;
- **the order and folders** of the logic's libraries, now in `bazel/BUILD.bazel`, and **the test harness's sources**, now in `bazel/harness/`.

**Ticket 18 decided to ship both logics**, each with its hashes file, its list of libraries and its checked folder, and coil's steps use them as upstream's rules do. The Linux logic is the other one plus one library, and it served the two other steps that were tried. But the choice shows in the contracts' bytes, so the library would have to be proved a second time with it, and couldn't share its results with the entries that Bazel's rules take. Shipping one would save 160 MB: the theorems are the bulk, and every verdict reads them.

## What coil takes on

Upstream's threat model trusts Bazel not to supply a stale proof, and warns of stale proofs outside it. AnTT calls its cache its weakest part. So coil has to:

- **Key each step** on the SHA-256 of the compiler, the arguments, and every input's path together with the hash of its contents, sorted by path, as upstream's `checked.sh` does. Paths are relative to the project or the toolchain, so that moving either keeps the results. The contents alone aren't enough: only a crate's root is an argument, so renaming a module, or swapping two modules' contents, would leave the key as it was. Never use times alone.
- **Empty `<output>.cache`** before each proving step. AnTT trusts what it finds there, and Bazel empties it.
- **Hash sources before and after a step**, and drop the result if they changed in between.
- **Write to a temporary name** and rename on success only, with a lock on `target/`.
- **Prove what `rattle_binary` proves**: the program's own tests crate, and every crate below it with its tests. Always run `typing` for a library, which nothing else enforces outside Bazel.
- **Limit parallel steps by memory** as well as by cores, starting from the figures in `proofs.bzl`, and set the `GLIBC_TUNABLES` of `malloc.bzl`.
- **Do without a sandbox**: list every input in the graph, those that no argument names included, clear the environment, and say in the docs that a build no longer runs in one ([README](../README.md#how-coil-builds)).

## Coil's own engine

`crates/coil/src/engine.rt` and `engine/` run a plan, for `build`, `run`, `check` and `test`. `build --watch` alone is `rattle build`'s own session.

A build goes so:

1. coil lists the files of each crate's `src/`, `specs/`, `proofs/` and `lemmas/`, plans, and takes `target/.coil-lock`. A second coil waits for it, and `coil clean` takes it too.
2. It checks the toolchain. `bin/rattle` and every file in `lib/rattle/` have to be those of the package's `SHA256SUMS`, with none missing and none extra. The first build in a project hashes them all, 3 GB. Later ones hash again only the files whose device, inode, size, modification time or change time differ from what `target/build/toolchain.stamp` has. A file that changed in the 2 seconds before it was hashed is always hashed again, since a later change could have the same times.
3. It hashes every source, always. No time or size stands for a source or for a result in `target/`.
4. It starts each step once its inputs are there, within the machine's cores and the smaller of two thirds of its memory and what is free. One step may always run. The key has the actual hash of each input, so a step whose inputs came out the same is reused, though the steps before it ran.
5. A result is reused only if the record beside it (`<output>.coil-step`) has that key and each output still has its recorded hash. Only the latest result of each step is kept, at its planned path.
6. Otherwise `rattle` runs, with an environment of only `GLIBC_TUNABLES`, and writes to a fresh folder, `target/build/.run/<pid>.<time>/<step>/`. So no `<output>.cache` is ever there before a step, and none is kept. Then coil lists and hashes the step's sources again. If one changed, even back to what it was, or a file came or went, the build fails and says which. The files that editors keep beside an open one don't count, there or in a key. If not, the outputs are moved to their paths, and the record is written last.
7. On a failure, Ctrl-C, `SIGTERM` or `SIGHUP`, coil kills each child, waits for it, and removes `.run/`. A signal that coil was started to ignore stays ignored, as `SIGHUP` does under `nohup`.
8. `coil test` then copies the harnesses to `target/build/.tests/<pid>.<time>/`, lets go of the lock, and runs the copies. It holds a lock in that folder as long, and removes the folders there that nobody holds. An unproved program has another name than the proved one (`app.unproved`, `app.verdict`), so `--unproved` never replaces a proof's result.

**A program that calls C** has one step that isn't `rattle`'s: `cc`, which links the image. It runs in every build and is never reused, since it reads the system's linker, libc and libraries, and no key of ours could cover those. It gets the user's environment, which wrappers and `LIBRARY_PATH` need. The steps after it have the image's hash in their keys, so they run again only when `cc` made another one. The same input gave the same bytes with gcc, so a second build runs `cc` alone. With a `cc` that doesn't, the verdict would run in every build too.

**Limits:**

- There is no sandbox. `rattle` runs with the user's rights, and could read or write any file of theirs. A step could also read a file that its key doesn't have, if the plan missed one. The plans are compared with recordings of upstream's rules (`crates/coil_plans`), and `rattle` gets no environment that names other files.
- If coil itself is killed with `SIGKILL`, a `rattle` that runs finishes on its own. It writes to a folder that no later build reads.
- A source that includes an editor's file, such as `main.rt~`, isn't built again when that changes.
- The memory limit is by reservation, as Bazel's is. It doesn't cap what a step uses.
- Whoever can write to `target/` can forge a record with its result, as with Bazel's own cache.

**Timings**, on 2026-12-26, with coil at `-O3`, a 0.3.0 package, 24 cores and 30 GB of memory, on an idle machine with the package's files in memory. Two runs of each, in seconds. "Workspace" is a program over two libraries. Bazel's repository cache was filled already:

| | coil's engine | Bazel |
|---|---|---|
| `coil new hello`, first build | 5.0, 5.1 | 17.2, 24.1 |
| Nothing to do | 0.05 to 0.06 | 0.18 to 0.32 |
| A function added | 2.5, 2.6 | 3.0, 3.5 |
| `check` after it | 0.06, 0.07 | 0.9, 1.2 |
| `check`, nothing to do | 0.05 | 0.10, 0.12 |
| `build --unproved`, first | 0.06 | 0.01, 0.05 |
| `build --unproved --release`, first | 0.13 | 0.09 |
| Workspace, first build | 6.2, 6.3 | 18.9, 23.5 |
| Nothing to do | 0.08 | 0.23, 0.26 |
| A body of the lowest library edited | 3.0, 3.1 | 3.5, 4.1 |
| `check` after it | 0.09, 0.10 | 0.17, 0.18 |
| `build --unproved`, first | 0.06 | 0.02, 0.06 |

In Bazel's column, the unproved builds are `rattle build --unproved` from sources, which never used Bazel. A project takes 3.4 GB of disk with Bazel, whose output base has its own copy of the proof results, and 7 to 16 MB with the engine. With the package's files not in memory, or a busy machine, the engine's first build in a project takes longer, since it reads them all: 9 to 21 s were seen.

## The two engines compared

On 2026-12-26, before coil's Bazel path was deleted, one coil built 26 packages both ways, on copies of the same files and with the same 0.3.0 package. Each got seven commands: `build`, `build --release`, `check`, `test`, `test --release`, `build --unproved` and `test --unproved`. The comparison is `crates/coil_e2e/src/tests/compare.rt` in the commit that added this section. The next one deletes it.

**Both engines accepted and refused the same in all 182 runs.** Every contract, theorem, typed theorem, interface and list of tests that both made is the same, byte for byte. So is every proved executable, `-O3` and both of the tests' harnesses included, but for a path in one of them (difference 1).

| Packages | Cases | Both engines |
|---|---|---|
| `coil_e2e`'s: `coil new`'s hello, a library with a proof and a binary, a library with a failing test, a workspace with path and git dependencies, three crates in a chain | 5 | accept them. The failing test fails |
| A crate with no tests | 1 | build it, and refuse to test it, since `rattle` won't list no tests |
| `const-eval`; `unproved-modules`; `proved = false`, with a goal that no proof answers; a test with a contract; tests with and without `io` clauses; tests that should panic, fail or be ignored | 6 | accept them, with the same result for each test |
| A proved package over an unproved one | 1 | refuse it before any step |
| Wrong: a goal with no answer, a false `ensures`, a proof of a false claim, a false claim in a test, and one in a test's `io` clause | 5 | refuse to prove them |
| An axiom; a foreign function; `println!` in a confined `main`; a program, and a test, that need what a module left unproved | 5 | refuse them where a proof is needed |
| `const fn` of another crate with no `const-eval`; a type error; a type error in a test | 3 | refuse them |

**The differences**, and why each is harmless:

1. **Source paths.** Bazel gave `rattle` the path `p/src/lib.rt` in its module, and coil gives it `src/lib.rt`. A panic's message in the Rust dialect has that path, so the program does too, and so do its bodies and the theorem about them. From a workspace where the package's path is `p/`, coil's executable was Bazel's, byte for byte. In the same way, the harness's own `.rtb` holds the path of its source, but the finished harness doesn't.
2. **`build --unproved`** gives other bytes. Through Bazel's coil it was one `rattle build --unproved` from sources, and now it is separate steps, whose program has one constant twice. The code of each function is the same. Neither is proved.
3. **Which failures are shown.** Each engine starts no step after one failed, so with several wrong crates, or a crate that is wrong with and without its tests, one engine may show a message that the other never got to, or show it twice.
4. **The line above a message.** Bazel's named the package of a harness that failed, `app`, and coil's names the harness, `app_test_harness`. coil's also ends a failed unproved build with `error: the build failed`.
5. **Files that coil never needs**: the MIR's and the baseline's objects, and Bazel's scripts and manifests.

## How this repository builds itself

No coil and no package is needed, and no prebuilt binary. Three scripts in `tools/` follow each other, and `make build`, `test`, `run` and `fmt` run them all when something changed:

1. **`first-coil.sh`** builds a first coil from `crates/`, with the bootstrapped `rattle` and `cc` alone: `interface`, `bodies` and `object` for std's seven crates and coil's seven, then `imports`, `cc` and `link --image`. It is at `-O3`, since it hashes gigabytes, and unproved, so it never ships. It takes 4 to 9 s, and stays in `.toolchain/first-coil/` until a source, the compiler or the script changes.
2. **`dev-toolchain.sh`** makes a toolchain laid out as a package, `$SPOOL_STORE/dev/<key>/`, which `.toolchain/dev` links to. That coil's `internal-std` command ([its README](../crates/coil/README.md#the-standard-library)) checks both logics, and compiles and proves the library, from the tree that `std/fork.sh tree` makes. The script adds the compiler, the logic's sources and hashes, the call table from the checkout's `build/call-table/`, the harnesses, musl, `rattle-format` (`format.sh`) and, last, `SHA256SUMS`.
3. **`coil.sh`** runs the first coil with that toolchain, on the workspace. The coil that this proves and builds is the one that `dist/` packages.

**What makes a toolchain current** is its key: `coil internal-std key`, which has the compiler, the logic, every source of the library and every step's arguments, and the hashes of all that the script adds. So a change to coil makes a new toolchain only if it changes what is run. Worktrees with equal keys share one. The steps' results are in `$SPOOL_STORE/dev/work/target/`, with the engine's records, so an edit proves only what it reaches, and toolchains are hard links to them. A toolchain is made in `<key>.new` and renamed when it is whole, so a proof that fails leaves none. If a source changed since the key was made, even while the run waited for a lock, it is refused, so no toolchain gets the key of other sources. Whoever uses one holds `<key>.lock` shared, and only those that nobody holds are removed, but for the three used last.

**The library's options**, such as `--sliced` and `--max-type-depth`, are in no `Coil.toml`. They are in `std/crates.toml`, outside the vendored paths, and `std/fork.sh check` compares it with upstream's `BUILD.bazel` files there.

**Compared with Bazel**, on 2026-12-26, before its files were deleted here:

- The steps of the library's nine crates are those of upstream's rules: arguments, inputs, outputs and reservations ([the recordings](../crates/coil_plans/README.md)). coil runs no test of the library; `make std-test` does.
- Everything in `lib/rattle/` is the same, byte for byte, as in a package that Bazel built from the same `std/`: the code, contracts, theorems, checked logic and hashes. `rattle-format` differs, but formatted all of our files and the library's the same way.
- All 345 tests that `bazel test //...` ran still run, the templates' included, and so does the check of the axioms.

**Limits:**

- Tests lost Bazel's sandbox. `make std-test` still cuts each one off from the network. `make test` and `tools/coil.sh test` give them a clean environment, an empty `HOME` and a temporary folder, but the network and your files stay reachable.
- The first coil is this checkout's, so a bug in coil can keep the repository from building. `COIL=<path>` makes the scripts use another coil.

## Packages without Bazel

Since ticket 24 (0.5.0), `dist/build-package.sh` takes the library, its proof results and `rattle-format` from `tools/dev-toolchain.sh`. For a stable package that is the development toolchain itself, so CI proves the library once. A nightly gets a toolchain of its own, made from `HEAD`'s library with the fork's patch, and so does `SPOOL_DIST_FRESH=1` ([`dist/README.md`](../dist/README.md#proof-results)).

**Compared with the last package that Bazel built** (0.4.0, 2026-12-26), from the same compiler and the same `std/`:

- **Every file in `lib/rattle/` is the same, byte for byte**: each contract with its side files, theorem and typing result, the compiled code, both checked logics, their hashes, the call table, the harnesses and musl. So is every `.antt` and `.rt` file in `share/rattle/`.
- `bin/rattle-format` differs. It is now at `-O3`, and Bazel's was a dev build. Both, and a dev build by `tools/format.sh`, formatted the 1,453 `.rt` files of ours and of the library the same way, as they are and with their indentation spoiled. Over all of the spoiled ones in one run, `-O3` took 0.41 s and the dev build 0.57 s.
- `bin/coil`, `VERSION` and the copy of `std/FORK.md` differ, since the version and that text did.
- **Gone** is what only Bazel read: `bazel/`, `build/`, `compiler/` and the module's files in `share/rattle/`, the `BUILD.bazel` files among the sources, three files of `logic/linux/table/`, and `share/x86-model/`.

## The fork's tests without Bazel

Since ticket 25, `tools/std-test.sh` reads what the tests are from the vendored BUILD files, has `coil internal-std test` prove and build them, and runs them itself ([how](../std/FORK.md#the-tests)).

**Compared with Bazel** on 2026-12-26, from the same compiler and `std/`, before Bazel went:

- **The tests are the same 266**, by name, and all pass both ways. The count of 264 that `std/FORK.md` had was from before the fork's last tests.
- **The steps are the same.** Of the 1,551 `rattle` commands that coil ran for the tests, each has the arguments that `bazel aquery` gave for it, but for paths and `--threads`. Everything that Bazel built for a test, coil built too. Bazel proved a program again for each of its variants, from the same inputs; coil proves it once and gives each variant its own verdict. `crates/coil_plans` keeps the steps of six tests, inputs and reservations included.
- **What is wrong fails**, tried in a copy: a broken proof in a crate of the library (`arena`), in a test's library and in a test program; a wrong output, a wrong status, for the interpreter too, and a wrong message in the `errors_test`; and a program that connects to an address outside, which finds the network unreachable. Each was named, and the rest still ran. An attribute that the reader doesn't know, or a value that isn't literal, stops it, and so does a machine that allows no namespace.

`coil clean` no longer stops the server that coil 0.3.0 and older left. It ends by itself after three idle hours.

## From BUILD.bazel to Coil.toml

What `crates/**/BUILD.bazel` and `dist/BUILD.bazel` said, and how a `Coil.toml` says it ([every key](coil-manifest.md)). Ticket 23 wrote those files, and deleted the old ones.

| Bazel | `Coil.toml` |
|---|---|
| `cc_deps = []` on a crate with `extern` blocks | `[ffi]`, with `ffi = false` in the `[lib]` or `[[bin]]` of the package's other crates |
| `cc_deps = []` on a binary or a test above one | nothing: coil finds it in the graph |
| `axioms = [...]` | `[proofs] axioms`, in the package of the program or the tests |
| `proved = False` (`mmap`) | `[proofs] proved = false` |
| `o3 = True` (`sha256_bench`) | `[[bin]] o3 = true` |
| `coil_release` and `spool_release`, for `//dist:linux_musl` | `coil build --release` with `[profile.release] static = true` |
| `args = ["600"]` (`coil_e2e_test`) | `[lib] test-timeout = 600` |
| `sys`'s `axioms_test`, over the lists of the programs that we ship | the same script, over the `<name>.axioms` that coil writes beside each program |
| `root`, `srcs`, and empty `specs` and `proofs` (the four templates) | each template in a package of its own, below |
| `size`, `timeout`, `tags`, `visibility` | not needed |

**The templates** of `coil new` are four crates that share a folder, two of them libraries, and a package has only one library. So ticket 23 made each a small member of the workspace, in `crates/coil_core/src/templates/template_<name>/` with its own `src/`. That needs no new key.

**Rust libraries** (`rust_deps`) have no key: none of our crates uses one.

## Tickets

| # | Ticket | Needs |
|---|---|---|
| 18 | Packages: ship proof results as plain files, beside today's tars | – |
| 19 | coil_core: the build graph, proved. Done | – |
| 20 | coil: run the graph for build, run and check. Done | 18, 19 |
| 21 | coil: test on the new engine, then delete Bazel. **From here users need no Bazel**. Done | 20 |
| 22 | Coil.toml: C FFI and per-target options. Done | 21 |
| 23 | Build this repository with coil, from a first coil that `rattle` alone builds. Done | 22 |
| 24 | dist: build packages without Bazel, and drop the Bazel module and the comparison of coil's plans with it. Done | 23 |
| 25 | std-test without Bazel, and the last of it. Done | 24 |

**Ticket 18 kept `share/rattle/build/checked/*.tar`**, the proof results in the form that Bazel's rules took. The large ones only named the plain files, which a changed `checked.sh` of ours copied and checked. Ticket 24 removed them, with that script and the rest of the Bazel module.

**Ticket 19's plans** ([`crates/coil_plans`](../crates/coil_plans/README.md)) have the same arguments, inputs, outputs and reservations as upstream's rules for seven sample packages and each of coil's commands. They leave out what coil never uses: the MIR (`.rtm`), the baseline objects (`.rto`), the whole-program and `-O3` objects of a program with no foreign code, the image of one with foreign code, which upstream links with rustc, and the copy of a finished executable. Programs have a name for each kind, such as `app.verdict` and `app.o3.verdict`, so that none replaces another. By hand, the planned steps built, proved and tested a program over a library with a package's `rattle` and no Bazel, and built it unproved at `-O3`.

**Ticket 21 kept one use of Bazel in coil's tests:** `make coil-e2e` asked real Bazel what upstream's rules do, and compared coil's plans with that. With the Bazel module gone from packages, there is nothing left to ask, so ticket 24 removed that comparison and the way to record again. The recordings stay, as the plans that a change to `coil_core` has to match.

**Building from a clean clone** needs no Bazel, no coil and no prebuilt binary since ticket 23: `make toolchain` bootstraps `rattle` and makes the development toolchain, and `make build` and `make test` do the rest ([how](#how-this-repository-builds-itself)).

**`rattle-format`** is upstream's crate over seven others of the compiler's and formatter's, which have only Bazel files, and we never edit the checkout. So `tools/format.sh`, from ticket 23, reads those crates and their dependencies from the BUILD files, as upstream's `bootstrap/steps.sh` does, and gives them to one `rattle build --unproved`. It fails if one is missing. Packages use it too since ticket 24.

**What stays:** the vendored `BUILD.bazel` files in `std/library/`, so that a rebase of the fork stays simple. No Bazel reads them, but `tools/std-tests.awk` does, and `std/fork.sh check`. Upstream's tests of its own compiler remain Bazel's; we don't run them.

**Risks:** a mistake in coil's keys could accept a stale proof, so tickets 19 to 21 test that directly. Upstream may change its rules, so each rebase of the pin must compare `rattle/bazel/` with the last one, by reading: nothing asks Bazel since ticket 24 ([the steps](../std/FORK.md#rebasing-onto-a-newer-upstream)). `tools/format.sh` reads the formatter's BUILD files by their form, so a new upstream may break it. So may `tools/std-tests.awk`, which reads the tests' files, but it stops at what it doesn't know. The hash of upstream's `tests/defs.bzl` in `tools/std-test.sh` stops the script when the rules of the tests change.
