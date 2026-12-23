# coil

The `coil` binary: a project manager for Rattle, in the spirit of Cargo. This crate is the thin layer that does IO, the files, git and the terminal. What it decides comes from the proved [`coil_core`](../coil_core/README.md). It starts git through [`sys`](../sys/README.md), which calls libc, so it isn't proved.

So far it makes packages. Building, running and testing them come in later tickets, and those commands say so.

```sh
bazel run //crates/coil -- new hello            # or `coil new hello`, once coil is on PATH
bazel run //crates/coil -- init --lib .
bazel run //crates/coil -- --help
```

| Command | What it does |
|---|---|
| `coil new <path> [--lib] [--rust-dialect] [--name <name>] [--vcs git\|none]` | Makes a package in a new folder: `Coil.toml`, `src/main.rt` (or `src/lib.rt` with `--lib`), empty `specs/` and `proofs/`, a `.gitignore` with `/target/`, and a git repository. It stops if the folder exists. If it fails partway, it removes the folders that it made. `--` ends the options, so `coil new -- -h` makes a folder named `-h`. The package is named after the folder unless `--name` says otherwise. |
| `coil init [<path>] [...]` | The same in a folder that may hold files already, by default the working directory. It writes only what is missing, adds `/target/` to an existing `.gitignore`, and stops if `Coil.toml` is there. Without `--lib` or `--bin`, a folder with `src/lib.rt` and no `src/main.rt` becomes a library. |
| `coil build`, `run`, `check`, `test`, `fmt`, `clean`, `add`, `update` | Not implemented yet: they say so, and exit with 1. |
| `coil help [<command>]`, `--help`, `--version` | Help, and `coil 0.1.0`. |
| `-v`, `--verbose` / `-q`, `--quiet` | Anywhere on the line, except as an option's value or after `--`: also show each folder and file written and each git command, or show only warnings and errors. |

Under `bazel run`, relative paths are taken from the folder that `bazel run` was run in (`BUILD_WORKING_DIRECTORY`), not from the runfiles.

The exit status is 0 on success, 1 when a command fails and 2 when the command line is wrong.

**git**: with `--vcs git`, the default, coil runs `git rev-parse --is-inside-work-tree` in the folder, or the nearest one above it that exists, before it writes anything. If that is in a repository already, it runs no `git init`, as Cargo does. If git can't be found, or can't be run in that folder, it warns, saying which, and makes the package without one.

The manifest is described in [`docs/coil-manifest.md`](../../docs/coil-manifest.md).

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
- `-q` and `-v`, help, `--version`, and the commands that aren't there yet.
