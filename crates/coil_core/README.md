# coil_core

coil's logic, with no side effects: what `Coil.toml` must say, which names a package and its crates may have, what the command line asks for, what `coil new` and `coil init` write, the Bazel module that `coil build` writes, what it shows of a failed build, and how `coil test` and `coil fmt` read what upstream's tools give. It is pure Rattle with no FFI, and it is **proved never to panic**, whatever its input. [`crates/coil`](../coil/README.md) is the thin unproved layer that does the IO: files, git and the terminal.

## Modules

| Module | What |
|---|---|
| `manifest` | `Coil.toml` ([`docs/coil-manifest.md`](../../docs/coil-manifest.md)). `Manifest::parse` gives a `Parsed { manifest, warnings }` or the first `FieldError`, each with its line, from `toml::Document::position` (spool_core's `fields`). It checks names, the version (with [`crates/semver`](../semver/README.md)), the dialect, the toolchain name (with spool_core's grammar), target names and roots, unproved modules, and that `[dependencies]` is empty. Unknown keys and tables are warnings. `targets(has_lib_root, has_main_root)` gives the crates to build, inferred as Cargo does when no `[lib]` or `[[bin]]` is written, or an error when two would share a name or a root, or a derived name isn't valid. |
| `name` | `check`: `[a-z][a-z0-9_]*`, at most 64 bytes, not a crate that every toolchain has (`RESERVED`) and not a keyword (`KEYWORDS`). `NameError::message` suggests a valid spelling, as `my_app` for `my-app`. |
| `args` | The command line, parsed by hand, and the help texts: `new`, `init`, `build`, `run`, `check`, `test` (a filter, `--release`, `--unproved`), `fmt` (`--check`), `clean`, `help`, `--version`, `-v` and `-q` anywhere but as an option's value or after `--` (which options take a value depends on the command), and the commands that aren't there yet (`NOT_YET`). |
| `bazel` | The module in `target/bazel/`: `module_bazel`, `BAZELRC`, `build_bazel` (a `rattle_library` or `rattle_binary` per crate, with `[proofs]` as `proved`, `unproved` and `const_eval`, `o3 = True` in an optimized release, and binaries depending on the library, then the crate's `rattle_test`), `unproved_build` (the crate's copy in `_unproved/<crate>/`, with `proved = False`, for `coil test --unproved`), `files` and `links`. Also the labels that `build`, `check` and `test` build, `unproved_args` for `rattle build --unproved` (and `--watch`, `-O3`), and the `Finished` line's tags. |
| `testing` | `coil test`'s logic. `parse_list` reads the list that `rattle test-list` writes (`ID PATH`, then nothing, `ignored` or `panics HEX`). `matches` is the filter, and `short_name` drops the crate's name from a path. `outcome` decides from how a harness ended (`Ending`) whether a test passed, as upstream's `bazel/run_tests.sh` does, with `panic_message` for `#[should_panic(expected = ...)]`. Then Cargo's lines: `running_line`, `case_line`, `failures` (each stream under its own header) and `result_line`. |
| `fmt` | `coil fmt`'s: which files it formats (`is_source`), and `first_difference` and `diff_line` for `--check`. |
| `report` | `summarize`: what to show of a failed Bazel build's standard error. It drops Bazel's notes and progress, names the crate that failed to prove or compile, keeps the compiler's and the prover's messages, and takes `target/bazel/` out of their paths. |
| `template` | The roots that `coil new` writes, from `src/templates/` through `include_str!`, and a new package's `Coil.toml` and `.gitignore`. |
| `layout` | `plan`: the folders and files of a new package, in order. `add_target` adds `/target/` to an existing `.gitignore`. |

## The templates

`src/templates/{bin,lib,bin_rust,lib_rust}/` hold the four roots that `coil new` can write: a binary that prints `Hello, world!` and a library with `greeting()`, each with one `#[test]`, in plain Rattle and in the Rust dialect. They aren't modules of `coil_core`. Its `BUILD.bazel` also builds each one as a crate of its own (`template_bin`, `template_lib`, `template_bin_rust`, `template_lib_rust`), proved, with a `rattle_test`. So `bazel test //...` proves and runs exactly the code that a new package starts with.

## Proofs

The crate is `#![never_panics]`. Building it checks every proof, its tests' included, with the default tactic `auto` and no handwritten proofs. As in `toml` and `spool_core`, the code never uses an operator that asks for a proof: it reads with `get`, `split_first` and iterators, and counts with `saturating_add`. No module is unproved.

## Tests

`bazel test //crates/coil_core/...` covers:

- the full example from `docs/coil-manifest.md`, the defaults, and one error for each rule with its exact line;
- warnings for unknown keys and tables, and for `unproved-modules` with `proved = false`;
- target inference, with and without `[lib]` and `[[bin]]`, and each conflict that it reports;
- names, valid and invalid, and the suggestions;
- the command line: every command, the options of `new` and `init`, `-v` and `-q`, option values and `--`, refusals and help;
- the plan of a new package, that its `Coil.toml` reads back, and `.gitignore` handling;
- each crate's generated `BUILD.bazel`, text for text, for a binary, a library, a library with two binaries, `proved = false`, `unproved-modules`, `const-eval` and each profile; which crate is the main one and the specs and proofs folders of each; the links and path rewrites; `MODULE.bazel` with a path that needs escaping, and `.bazelrc`; the `Finished` tags, `[partly proved]` included;
- the command line of an unproved build, at each level, with and without a library, and with `--watch`;
- the crate named for a failure of a test's harness, in either of a crate's packages, and of a target at a module's root;
- the summary of real Bazel failures: an unanswered goal, a type error, an analysis error, noise only, and a binary's proof failure whose path reads `proofs/bin/<name>/`; paths are rewritten only where they start;
- `build`, `run` and `check`'s options, `run`'s arguments after `--`, and their refusals;
- `test`'s filter and options, `--` before a filter that starts with `-`, `fmt --check`, `clean`, and their refusals and help;
- each crate's `rattle_test`, with `proved = False` when the crate or a module of it isn't proved, the test labels, and each crate's unproved copy and its links;
- the test list: each kind of line, blank lines, and the refusal of a line that can't be read, with its number; the filter and short names; every ending, as `run_tests.sh` reads it, a `should_panic` message from either form of the panic's line, and the last panic's; Cargo's lines;
- what `fmt` formats, the first line that differs, and the line that `--check` prints;
- the four templates, as crates.
