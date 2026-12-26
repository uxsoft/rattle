# coil

The `coil` binary: a project manager for Rattle, in the spirit of Cargo. This crate is the thin layer that does IO: the files, git, `rattle` and the terminal. What it decides and writes comes from the proved [`coil_core`](../coil_core/README.md). It starts programs through [`sys`](../sys/README.md), which calls libc. It is proved free of undefined behavior, with the contracts of `sys`'s C functions as [axioms](../sys/README.md#the-axioms).

It makes packages, and builds, runs, checks, tests, formats and cleans them, alone or as a workspace, with path and git dependencies and a `Coil.lock`. The README's [coil](../../README.md#coil) section explains how: the toolchain it takes, the steps it runs and keeps in `target/build/`, and what it doesn't do, such as run them in a sandbox. coil needs no Bazel, and [builds itself](#the-standard-library).

```sh
make build                                      # or `coil new hello`, once coil is on PATH
export SPOOL_TOOLCHAIN_DIR=$PWD/.toolchain/dev  # the toolchain that `make build` made
target/debug/coil new /tmp/hello
target/debug/coil --help
```

| Command | What it does |
|---|---|
| `coil new <path> [--lib] [--rust-dialect] [--name <name>] [--vcs git\|none]` | Makes a package in a new folder: `Coil.toml`, `src/main.rt` (or `src/lib.rt` with `--lib`), empty `specs/` and `proofs/`, a `.gitignore` with `/target/`, and a git repository. It stops if the folder exists. If it fails partway, it removes the folders that it made. `--` ends the options, so `coil new -- -h` makes a folder named `-h`. The package is named after the folder unless `--name` says otherwise. |
| `coil init [<path>] [...]` | The same in a folder that may hold files already, by default the working directory. It writes only what is missing, adds `/target/` to an existing `.gitignore`, and stops if `Coil.toml` is there. Without `--lib` or `--bin`, a folder with `src/lib.rt` and no `src/main.rt` becomes a library. |
| `coil build [--release] [--unproved] [--watch] [--bin <name>] [-p <package>] [--locked]` | Runs the `rattle` steps whose inputs changed, which check every proof of every crate, its tests' included, and copies each binary to `target/debug/<name>`, or `target/release/<name>` with `--release` (O3 unless `[profile.release] o3 = false`). `--unproved` compiles and links with no proof, after a loud warning. `--watch`, which means `--unproved` too, runs `rattle build --unproved --watch`, which builds again on each change until it is stopped. `--bin` builds only that binary. |
| `coil run [--release] [--unproved] [--bin <name>] [-p <package>] [--locked] [-- <args>...]` | Builds one binary as `build` does, prints `Running`, runs it with the arguments after `--` in the working directory, and exits with its status (128 plus the signal, if one ended it). With several binaries, `--bin` picks one, unless one is named after the package. |
| `coil check [--release] [-p <package>] [--locked]` | Checks each crate's proofs, its tests' included, and links nothing. |
| `coil test [<filter>] [--release] [--unproved] [-p <package>] [--locked]` | Proves each crate with its tests, links their harnesses, and runs each test that the filter picks (its path, such as `tests::adds`, has the filter's text) in a process of its own, for at most 60 seconds or the target's `test-timeout`. It prints Cargo's lines and exits with 1 if a test failed. A crate with no test at all is an error, as `rattle` has it. `--unproved` proves nothing, after a loud warning, and its results never replace the proved ones. `--` makes the next word the filter, even one that starts with `-`. |
| `coil fmt [--check]` | Runs the toolchain's `bin/rattle-format` over every `.rt` file in `src/`, in place. `--check` formats copies in `target/fmt-check/` instead, prints `Diff in <file> at line <n>:` with that line before and after for each file that would change, and exits with 1 if one would. |
| `coil clean` | Removes `target/`, read-only folders included, following no link. A `target` that is a link is removed as a link alone. |
| `coil add <name> (--path <folder> \| --git <url> [--rev\|--tag\|--branch <ref>]) [-p <package>]` | Writes the dependency in `[dependencies]` of the package in the working directory (or `-p`'s), keeping the file's comments, once the project resolves with it; otherwise Coil.toml is left as it was. Then writes `Coil.lock`. `--path` is taken from the working directory. |
| `coil update [<name>...]` | Resolves the git dependencies again, all of them or those named, to the newest commit of their branch, tag or `HEAD`, and writes `Coil.lock`. |
| `coil help [<command>]`, `--help`, `--version` | Help, and `coil 0.5.0`. |
| `-v`, `--verbose` / `-q`, `--quiet` | Anywhere on the line, except as an option's value or after `--`: also show the toolchain, each folder and file written, and each step and command run; or show only warnings and errors. |

The exit status is 0 on success, 1 when a command fails (for `coil test`, when a test fails; for `coil fmt --check`, when a file would change) and 2 when the command line is wrong. `coil run` exits with its program's status.

**git**: with `--vcs git`, the default, coil runs `git rev-parse --is-inside-work-tree` in the folder, or the nearest one above it that exists, before it writes anything. If that is in a repository already, it runs no `git init`, as Cargo does. If git can't be found, or can't be run in that folder, it warns, saying which, and makes the package without one.

**Projects**: from the working directory, coil finds the nearest `Coil.toml`, then a `[workspace]` further up whose members include it (`workspace::members`). `workspace::load` then reads each member's dependencies, breadth first: a path dependency from its folder, a git dependency from spool's git cache (`git.rt`: a bare repository per URL in `$SPOOL_HOME/git/db/` and a checkout per commit in `$SPOOL_HOME/git/checkouts/`, made with `git` from `PATH`). It checks the graph with `coil_core::graph`, writes `Coil.lock` with `coil_core::lock` if it changed (or, with `--locked`, fails if it would), and orders the packages so that each comes after its dependencies. `-p` selects a member; build, check and test take every member otherwise. `target/` and `Coil.lock` are at the root.

The manifest, dependencies, workspaces, the lock and the git cache are described in [`docs/coil-manifest.md`](../../docs/coil-manifest.md).

**The engine**: `engine.rt` and `engine/` run the steps that `coil_core` plans. [`docs/bazel-removal.md`](../../docs/bazel-removal.md#coils-own-engine) says how it works, and what it doesn't protect from. `coil test` copies the harnesses to `target/build/.tests/<pid>.<time>/` before it lets go of the lock on `target/`, and runs the copies. So another coil can build meanwhile, and a test may run coil itself. The copies go at the end, or with the next `coil test` if coil was killed: each running coil holds a lock on its own copies.

## The standard library

`coil internal-std` builds and proves the library's own crates, which gives a toolchain its proof results. **It is for this repository's scripts, not for users**: no help text names it, and it may change at any time. `tools/dev-toolchain.sh` runs it with a first coil, and its result is what builds this repository, coil included, and what packages ship ([how](../../docs/bazel-removal.md#how-this-repository-builds-itself)).

| Command | What it does |
|---|---|
| `coil internal-std key` | Prints a key for all that a build would make: the compiler, the logic, the sources, and each step's arguments. It runs no step. |
| `coil internal-std build <folder> <key>` | Refuses to run if the sources' key isn't `<key>` any more, since the result is stored under it. Else it checks the ordinary logic and the Linux logic, compiles the crates that ship, and proves every crate, `arena` and `bump` included, with its tests. Then it puts the code, the proof results and the checked logic in `<folder>/lib/rattle/`, as hard links where it can. If a step fails, it puts nothing there. |
| `coil internal-std test <file> [<folder>..]` | For `tools/std-test.sh`, which runs what this makes. Checks both logics, and proves every crate as `build` does, and every test that the file lists, or those in the folders with what they need. It compiles the programs, each in all of its variants, and what the interpreter runs. A step that fails stops only those that need it. At the end it prints a line for each program or interpreter test that it made, with its folder, its name and its files, separated by tabs, and fails if any step did. |

They run in the working directory, which must have:

- `crates.toml`, the crates' settings: [`std/crates.toml`](../../std/crates.toml);
- `library/<name>/`, the crates;
- `base/`, a toolchain with no library yet: `bin/rattle`, `share/rattle/{antt,logic}`, and in `lib/rattle/logic/` the call table and each logic's `.libraries` and `.hashes`;
- for `test`, the folders of the tests, and a third logic, `tests_logic`, for a test with `own-logic`.

The steps are those of upstream's rules ([`crates/coil_plans`](../coil_plans/README.md) compares them), run by [the engine](#coil), so `target/` keeps each result until something that it is made from changes. The library's crates take options that no `Coil.toml` has, such as `--sliced` and `--max-type-depth`; `coil_core::library` reads them, and `coil_core::fork_tests` those of the tests.

## Tests

`tools/coil.sh test -p coil` runs coil's commands in-process, each in a folder of its own under the test's `TEST_TMPDIR`, and checks:

- `coil new hello --vcs none`: the exact files and folders, the root against its template, and that `Coil.toml` reads back with no warning;
- with git, found on the test's own `PATH`: a `.git` exactly when `git rev-parse` says the folder isn't in a repository already. Without git (a `PATH` with none), a warning, and the package anyway;
- a `coil new` that fails partway removes the folders that it made;
- `coil new deep/er/tools --lib --rust-dialect --vcs none`: missing parents are made, and the root is in the Rust dialect;
- `coil new` inside a repository: no nested `.git`;
- refusals: an existing folder is left as it was, an invalid name gets a suggestion and makes nothing, and a bad option exits with 2;
- `coil init`: existing files are kept, `/target/` is added to `.gitignore`, a second `init` fails, a lone `src/lib.rt` makes a library, and `--bin` still makes a binary there;
- a folder named `-h`, after `--`;
- `-q` and `-v`, help, `--version`, and `add` and `update` outside a package;
- `test`, `fmt` and `clean` outside a package, and with a wrong command line;
- absolute paths: a relative `SPOOL_HOME` or `HOME` is refused, and a relative `SPOOL_TOOLCHAIN_DIR` or `PATH` folder is taken from the working directory;
- the toolchain's lookup: coil's own package first, even when `SPOOL_TOOLCHAIN_DIR` names another (with a warning, and none when the two are the same), then `SPOOL_TOOLCHAIN_DIR`, the message with neither and no spool, and the one for a toolchain that `spool which` names but that isn't installed, and for one that is too old, with no `lib/rattle/SHA256SUMS`;
- which binary `run` takes, and the refusals of `build`, `run` and `check` outside a package or with no toolchain;
- `coil test`'s runner, against stand-in harnesses (shell scripts that exit as upstream's do): an exit status, a `SIGILL`, a timeout that kills the test, the two streams apart, and a test that leaves a process holding them, which coil doesn't wait for; then a whole suite, with Cargo's lines and counts, the harness for tests with `io` clauses, an ignored test, `#[should_panic]`, a `should_panic` message on standard output that doesn't count, the filter, and a list that can't be read;
- `coil fmt`, against stand-in formatters: `--check` names each `.rt` file in `src/` (nested ones too, and nothing else) that would change, with its line, exits with 1 and leaves the sources as they were and no `target/` where there was none; `fmt` rewrites them; a failing formatter's message is shown; a toolchain without one is refused;
- the fixture workspace, a virtual root with the members `app` (a binary) and `util` (a library), and `extra`, a library outside the root that `app` depends on by path: three packages, each after its dependencies; the shared `Coil.lock` and `target/` at the root; `-p` and its refusal, which lists the members; the members found from a member's folder and from the root;
- `Coil.lock`'s stability: a second resolve writes the same bytes and keeps the file's time; reordering `[dependencies]` changes nothing; `--locked` passes when the lock is current, and fails, writing nothing, when it is missing or would change;
- a proved package with an unproved path dependency: the exact error, before any step runs, and none once the dependent is unproved too;
- the graph's errors: a cycle, two packages of one name, `core` as a name, a dependency with no library, a key that isn't the package's name, a missing folder, a dependency that is a workspace's root, and `coil update` of a name that isn't a git dependency;
- `coil add --path`: from a folder below the package, the path kept relative to the package, a comment and an end-of-line comment kept, the lock updated; a failing add leaves Coil.toml as it was; `-p` from the root, and its absence there;
- git dependencies, from a bare repository that the test makes with git (skipped, with a note, without git), with spool's home in the test's folder: a tag checked out in the cache at its commit and locked as `git+file://...?tag=v1#<commit>`; a branch held at its locked commit when it moves, until `coil update bar`; `coil update` of an unknown name; `coil add --git --tag`, and a missing tag that leaves Coil.toml as it was. The bare repository's `HEAD` names a branch that was never pushed, which a tag or branch doesn't need, while a dependency on the default branch says so until `HEAD` names `main`; `--locked` with a dependency that the lock doesn't pin fails without fetching;
- each Coil.toml's warnings shown once by `coil add`;
- the engine, against a stand-in for `rattle` that logs each step, and a small package of proof results. What runs again, and that nothing does after that: a source, spec, proof, dependency, compiler, logic or option changed, a module renamed, two modules swapped, a change to only a `.records`, and results or records that are cut short, altered, missing or left by a killed build. A source that changes during a step, even back again, fails the build, and an editor's swap file doesn't. A failure and an interrupt end every child and leave no files; the limits of cores and memory hold; a second coil, and `coil clean`, wait for the first; and a toolchain whose files aren't those of its `SHA256SUMS` is refused. For `coil test`: that a build with `--unproved` between two proved ones makes neither run a step again; an edited test; `unproved-modules`, `proved = false` and `-p`; and an interrupt during a test, which ends it and removes the copies, as the next run does with those of a killed coil;
- `internal-std`, against the same stand-in: what it puts in the folder, that a second build runs nothing, that the key changes with a source, and that a proof that fails leaves nothing there, and neither do sources that changed since their key was made;
- `coil clean`: `target/` goes, with a read-only folder in it, while the package's `src/`, which a link in it leads to, stays; with no `target/` it does nothing. A linked `target` loses only the link, and what it led to keeps its permissions.

`crates/coil_e2e` builds for real: `make coil-e2e TOOLCHAIN=<unpacked toolchain package>` runs coil as a user would, with only `git` on its `PATH` and an empty `SPOOL_HOME`:

- `coil new hello`, then `build`, `run`, a second build that runs no step, `build --unproved` and `check`, which fails with the prover's message and its `src/` path once a goal is unanswered. Then a library with a proof and a binary that uses it;
- a library with a passing and a failing test, and a module that isn't formatted: `test`, its filter, `test --unproved`, `fmt --check`, `fmt` and `clean`;
- a workspace: `app` uses `util`, a member, `extra`, a path dependency outside the root, and `gitdep`, which `coil add --git --tag v1` adds from a bare repository of the test's own. Also the refusal of a proved package with an unproved dependency;
- three crates that each use the next: an edit to a body reruns only its own crate's steps and the program's verdict; a contract that alters only a dependent's `.records` has its theorem made again; a proof of a false claim fails with its `proofs/` path; and after Ctrl-C or `kill -KILL` during a proof, the next build passes;
- `const-eval`, `unproved-modules`, tests with `io` clauses, `#[should_panic]` and ignored tests, each with a claim or a test that has to fail too, and Ctrl-C during a test.

Its 16 tests run one after another, and took 369 s on 24 cores that a package build shared. Each test may take up to 600 s, not the usual 60 (`test-timeout` in its `Coil.toml`). With no toolchain (as in `make test`) the tests say that they are skipped, and pass.
