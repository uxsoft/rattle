# coil

The `coil` binary: a project manager for Rattle, in the spirit of Cargo. This crate is the thin layer that does IO: the files, git, Bazel, `rattle` and the terminal. What it decides and writes comes from the proved [`coil_core`](../coil_core/README.md). It starts programs through [`sys`](../sys/README.md), which calls libc. It is proved free of undefined behavior, with the contracts of `sys`'s C functions as [axioms](../sys/README.md#the-axioms).

It makes packages, and builds, runs, checks, tests, formats and cleans them, alone or as a workspace, with path and git dependencies and a `Coil.lock`. The README's [coil](../../README.md#coil) section explains how: the toolchain it takes, the Bazel module it writes in `target/bazel/`, where Bazel comes from, and the output base.

```sh
bazel run //crates/coil -- new hello            # or `coil new hello`, once coil is on PATH
bazel run //crates/coil -- init --lib .
bazel run //crates/coil -- --help
```

| Command | What it does |
|---|---|
| `coil new <path> [--lib] [--rust-dialect] [--name <name>] [--vcs git\|none]` | Makes a package in a new folder: `Coil.toml`, `src/main.rt` (or `src/lib.rt` with `--lib`), empty `specs/` and `proofs/`, a `.gitignore` with `/target/`, and a git repository. It stops if the folder exists. If it fails partway, it removes the folders that it made. `--` ends the options, so `coil new -- -h` makes a folder named `-h`. The package is named after the folder unless `--name` says otherwise. |
| `coil init [<path>] [...]` | The same in a folder that may hold files already, by default the working directory. It writes only what is missing, adds `/target/` to an existing `.gitignore`, and stops if `Coil.toml` is there. Without `--lib` or `--bin`, a folder with `src/lib.rt` and no `src/main.rt` becomes a library. |
| `coil build [--release] [--unproved] [--watch] [--bin <name>] [-p <package>] [--locked]` | Writes the Bazel module in `target/bazel/` where it changed, builds every crate with Bazel, which checks every proof, and copies each binary to `target/debug/<name>`, or `target/release/<name>` with `--release` (O3 unless `[profile.release] o3 = false`). `--unproved` runs `rattle build --unproved` with the toolchain's prebuilt library instead, with no Bazel and no proof, after a loud warning; it builds binaries only. `--watch` runs that build again on each change (`rattle build --unproved --watch`) until it is stopped. `--bin` builds only that binary. |
| `coil run [--release] [--unproved] [--bin <name>] [-p <package>] [--locked] [-- <args>...]` | Builds one binary as `build` does, prints `Running`, runs it with the arguments after `--` in the working directory, and exits with its status (128 plus the signal, if one ended it). With several binaries, `--bin` picks one, unless one is named after the package. |
| `coil check [--release] [-p <package>] [--locked]` | Checks each crate's proofs, its tests' included, by building upstream's `NAME.tests` target, which links no executable. |
| `coil test [<filter>] [--release] [--unproved] [-p <package>] [--locked]` | Writes the module, builds each crate's `<crate>_test` with Bazel, which proves the crate with its tests, and runs each test that the filter picks (its path, such as `tests::adds`, has the filter's text) in a process of its own, for at most 60 seconds. It prints Cargo's lines and exits with 1 if a test failed. `--unproved` builds the crates' copies in `target/bazel/_unproved/`, which have `proved = False`, after a loud warning. `--` makes the next word the filter, even one that starts with `-`. |
| `coil fmt [--check]` | Runs the toolchain's `bin/rattle-format` over every `.rt` file in `src/`, in place. `--check` formats copies in `target/fmt-check/` instead, prints `Diff in <file> at line <n>:` with that line before and after for each file that would change, and exits with 1 if one would. |
| `coil clean` | Stops the package's Bazel server if one is up (`bazel shutdown`, with `bazel` on PATH or coil's Bazelisk, never downloading one, and with the module's or the toolchain's Bazel version), and removes `target/`, read-only folders included, following no link. A `target` that is a link is removed as a link alone. |
| `coil add <name> (--path <folder> \| --git <url> [--rev\|--tag\|--branch <ref>]) [-p <package>]` | Writes the dependency in `[dependencies]` of the package in the working directory (or `-p`'s), keeping the file's comments, once the project resolves with it; otherwise Coil.toml is left as it was. Then writes `Coil.lock`. `--path` is taken from the working directory. |
| `coil update [<name>...]` | Resolves the git dependencies again, all of them or those named, to the newest commit of their branch, tag or `HEAD`, and writes `Coil.lock`. |
| `coil help [<command>]`, `--help`, `--version` | Help, and `coil 0.2.21`. |
| `-v`, `--verbose` / `-q`, `--quiet` | Anywhere on the line, except as an option's value or after `--`: also show each folder and file written, each command run, and Bazel's own output; or show only warnings and errors. |

Under `bazel run`, relative paths are taken from the folder that `bazel run` was run in (`BUILD_WORKING_DIRECTORY`), not from the runfiles.

The exit status is 0 on success, 1 when a command fails (for `coil test`, when a test fails; for `coil fmt --check`, when a file would change) and 2 when the command line is wrong. `coil run` exits with its program's status.

**git**: with `--vcs git`, the default, coil runs `git rev-parse --is-inside-work-tree` in the folder, or the nearest one above it that exists, before it writes anything. If that is in a repository already, it runs no `git init`, as Cargo does. If git can't be found, or can't be run in that folder, it warns, saying which, and makes the package without one.

**Projects**: from the working directory, coil finds the nearest `Coil.toml`, then a `[workspace]` further up whose members include it (`workspace::members`). `workspace::load` then reads each member's dependencies, breadth first: a path dependency from its folder, a git dependency from spool's git cache (`git.rt`: a bare repository per URL in `$SPOOL_HOME/git/db/` and a checkout per commit in `$SPOOL_HOME/git/checkouts/`, made with `git` from `PATH`). It checks the graph with `coil_core::graph`, writes `Coil.lock` with `coil_core::lock` if it changed (or, with `--locked`, fails if it would), and orders the packages so that each comes after its dependencies. `-p` selects a member; build, check and test take every member otherwise. `target/` and `Coil.lock` are at the root.

The manifest, dependencies, workspaces, the lock and the git cache are described in [`docs/coil-manifest.md`](../../docs/coil-manifest.md).

## Tests

`bazel test //crates/coil:coil_test` runs coil's commands in-process, each in a folder of its own under the test's `TEST_TMPDIR`, and checks:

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
- the Bazel module, against a fake toolchain: its files and links, written from a folder below the package's; an older coil's single package is removed; a second run writes nothing and keeps the files' times; `--release` and a new key in `Coil.toml` rewrite only `BUILD.bazel`; a removed `specs/` loses its link;
- a library with two binaries: a Bazel package for each, a binary's proofs from `proofs/bin/<name>/`, and a removed binary's folder gone, with what its links led to kept;
- absolute paths: a relative `SPOOL_HOME` or `HOME` is refused, and a relative `SPOOL_TOOLCHAIN_DIR` or `PATH` folder is taken from the working directory;
- the toolchain's lookup: coil's own package first, even when `SPOOL_TOOLCHAIN_DIR` names another (with a warning, and none when the two are the same), then `SPOOL_TOOLCHAIN_DIR`, the message with neither and no spool, and the one for a toolchain that `spool which` names but that isn't installed;
- Bazelisk's download, from a `file://` URL: a wrong SHA-256 or size is refused and leaves no temporary file, and the right file is installed as an executable;
- which binary `run` takes, and the refusals of `build`, `run` and `check` outside a package or with no toolchain;
- the unproved copy of each crate's Bazel package, `_unproved/<crate>/`, its links, and its removal with the crate;
- `coil test`'s runner, against stand-in harnesses (shell scripts that exit as upstream's do): an exit status, a `SIGILL`, a timeout that kills the test, the two streams apart, and a test that leaves a process holding them, which coil doesn't wait for; then a whole suite, with Cargo's lines and counts, the harness for tests with `io` clauses, an ignored test, `#[should_panic]`, a `should_panic` message on standard output that doesn't count, the filter, and a list that can't be read. It also reads the script that `rattle_test` writes;
- `coil fmt`, against stand-in formatters: `--check` names each `.rt` file in `src/` (nested ones too, and nothing else) that would change, with its line, exits with 1 and leaves the sources as they were and no `target/` where there was none; `fmt` rewrites them; a failing formatter's message is shown; a toolchain without one is refused;
- the fixture workspace, a virtual root with the members `app` (a binary) and `util` (a library), and `extra`, a library outside the root that `app` depends on by path: three packages, each after its dependencies; the shared `Coil.lock` and `target/` at the root; `-p` and its refusal, which lists the members; the module's `//app` depending on `//extra` and `//util`, its unproved copy on their copies, members linked relatively and `extra` absolutely; the members found from a member's folder and from the root;
- `Coil.lock`'s stability: a second resolve writes the same bytes and keeps the file's time; reordering `[dependencies]` changes nothing; `--locked` passes when the lock is current, and fails, writing nothing, when it is missing or would change;
- a proved package with an unproved path dependency: the exact error, before any Bazel module is written, and none once the dependent is unproved too;
- the graph's errors: a cycle, two packages of one name, `core` as a name, a dependency with no library, a key that isn't the package's name, a missing folder, a dependency that is a workspace's root, and `coil update` of a name that isn't a git dependency;
- `coil add --path`: from a folder below the package, the path kept relative to the package, a comment and an end-of-line comment kept, the lock updated; a failing add leaves Coil.toml as it was; `-p` from the root, and its absence there;
- git dependencies, from a bare repository that the test makes with git (skipped, with a note, without git), with spool's home in the test's folder: a tag checked out in the cache at its commit and locked as `git+file://...?tag=v1#<commit>`; a branch held at its locked commit when it moves, until `coil update bar`; `coil update` of an unknown name; `coil add --git --tag`, and a missing tag that leaves Coil.toml as it was. The bare repository's `HEAD` names a branch that was never pushed, which a tag or branch doesn't need, while a dependency on the default branch says so until `HEAD` names `main`; `--locked` with a dependency that the lock doesn't pin fails without fetching;
- each Coil.toml's warnings shown once by `coil add`;
- `coil clean`: `target/` goes, with a read-only folder in it, while the package's `src/`, which a link in it leads to, stays; with no `target/` it does nothing. A linked `target` loses only the link, and what it led to keeps its permissions. The server is stopped with the Bazel version of the module's `.bazelversion`, else the toolchain's, and with neither it is left alone, with a warning.

`crates/coil_e2e` builds for real: `make coil-e2e TOOLCHAIN=<unpacked toolchain package>` runs `coil new hello`, `coil build` (proved, with Bazel), `coil run`, a second `coil -v build` that writes nothing, `coil build --unproved` and `coil check`, and checks that an unanswered goal fails `coil check` with the prover's message and its `src/` path. Then a library with a proof and a binary that uses it: `coil run` and `coil check`. After each package it stops that package's Bazel server, as a checked step. Then a library with a passing and a failing test, and a module that isn't formatted: `coil test` fails, with each line and the summary; `coil test passes` passes, with `1 filtered out`; `coil test --unproved fails` fails; `coil fmt --check` names the module and leaves it alone; `coil fmt` formats it, after which `--check` passes; and `coil clean` removes `target/`, and the Bazel server whose pid its output base held is gone. Then a workspace: `app` uses `util`, a member, `extra`, a path dependency outside the root, and `gitdep`, which `coil add --git --tag v1` adds from a bare repository of the test's own; `coil build` of the workspace, `coil run -p app`, `coil build --locked` from a member, `coil test -p util`, `coil build --unproved`, and the refusal of a proved package with an unproved dependency. With no toolchain (as in `bazel test //...`) it says that it is skipped, and passes. Unpack the toolchain outside `/tmp`, since Bazel's sandbox gives each action an empty `/tmp`.

The same target checks the recordings that coil's own plans are tested against ([`crates/coil_plans`](../coil_plans/README.md)): it asks real Bazel which steps upstream's rules would run, and builds nothing.

Its eight tests, three that build and five that compare plans, run one after another. They took 186 s with the repository cache in `SPOOL_HOME` filled, and 200 s with it empty, on a fast connection. Each test may take up to 600 s, not the runner's usual 60, and all of them together 900 s, Bazel's `long` timeout.
