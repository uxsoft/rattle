# coil_core

coil's logic, with no side effects: what `Coil.toml` must say, which names a package and its crates may have, what the command line asks for, what `coil new` and `coil init` write, the steps that a build runs, what it shows of a failed build, and how `coil test` and `coil fmt` read what upstream's tools give. It is pure Rattle with no FFI, and it is **proved never to panic**, whatever its input. [`crates/coil`](../coil/README.md) is the thin layer that does the IO: files, git and the terminal.

## Modules

| Module | What |
|---|---|
| `manifest` | `Coil.toml` ([`docs/coil-manifest.md`](../../docs/coil-manifest.md)). `Manifest::parse` gives a `Parsed { manifest, warnings }` or the first `FieldError`, each with its line, from `toml::Document::position` (spool_core's `fields`). It checks names, the version (with [`crates/semver`](../semver/README.md)), the dialect, the toolchain name (with spool_core's grammar), target names, roots and options, unproved modules, axioms, the C libraries of `[ffi]`, and each dependency (`path`, or `git` with at most one of `rev`, `tag` and `branch`). `Manifest::parse_root` reads a project's root, which may be a package, a package with a `[workspace]`, or a `[workspace]` alone (`Root`). Unknown keys and tables are warnings. `targets(has_lib_root, has_main_root)` gives the crates to build, inferred as Cargo does when no `[lib]` or `[[bin]]` is written, or an error when two would share a name or a root, or a derived name isn't valid. |
| `name` | `check`: `[a-z][a-z0-9_]*`, at most 64 bytes, not a crate that every toolchain has (`RESERVED`) and not a keyword (`KEYWORDS`). `NameError::message` suggests a valid spelling, as `my_app` for `my-app`. |
| `args` | The command line, parsed by hand, and the help texts: `new`, `init`, `build`, `run`, `check`, `test` (a filter, `--release`, `--unproved`), `fmt` (`--check`), `clean`, `help`, `--version`, `-v` and `-q` anywhere but as an option's value or after `--` (which options take a value depends on the command), `add` and `update`, and `-p` and `--locked` on `build`, `run`, `check` and `test`. |
| `unit` | A package of a build (`Unit`: its manifest, its crates, its folder and the libraries that it depends on), the profiles, which crate is the main one and which folder has a crate's specs and proofs, and the `Finished` line's tags. |
| `unproved` | The command line of `rattle build --unproved` from sources, with every library in order (`unproved_inputs`, `unproved_command`, `unproved_args`), with `--watch` and `-O3`. |
| `crates`, `steps`, `plan`, `checks`, `key` | The build graph. See [below](#the-build-graph). |
| `library` | The standard library's own crates, for [`coil internal-std`](../coil/README.md#the-standard-library): `parse` reads their settings, `plan_library` plans the steps, `shipped` says what a toolchain takes, and `plan_key` gives one key for all of it. |
| `fork_tests` | The tests of the library's fork, for `coil internal-std test`: `parse` reads the list of them that `tools/std-test.sh` makes, `select` picks those in some folders with what they need, and `plan_tests` plans the steps that prove them and build their programs, in all of their variants. Its contract says what `plan`'s does, and that the steps check the proofs of every crate that isn't said to be unproved. `variant` and `files_of` say what each program is for. |
| `graph` | `check`: the rules of a resolved project, before anything is built. Each dependency's key must be its package's name, it must have a library, a proved package can't depend on one with `proved = false`, and no two packages or crates may share a name. It gives the packages in an order where each comes after its dependencies, or the first error, with the cycle's path (`a -> b -> a`). |
| `lock` | `Coil.lock`: `Lock::parse`, `locked_commit` (the commit locked for a dependency, if its URL and reference are the same), `git_source` (`git+<url>?tag=v1#<commit>`) and `render`, the text, sorted, through `toml::write_formatted`. |
| `project` | A project's choices, with no IO: `is_within`, `relative_to` and `relative_path` for folders, `current_member`, `select` (`-p`), `run_package` (the package `coil run` takes), `add_target` (the one `coil add` changes), `closure` (the packages a build needs) and `arrange` (the packages in `graph::check`'s order, with their dependencies and linked libraries). |
| `edit` | `add_dependency`: `coil add`'s change to Coil.toml, an inline table in `[dependencies]` written with the file's comments (`toml::Format`), checked as a manifest. |
| `testing` | `coil test`'s logic. `parse_list` reads the list that `rattle test-list` writes (`ID PATH`, then nothing, `ignored` or `panics HEX`). `matches` is the filter, and `short_name` drops the crate's name from a path. `outcome` decides from how a harness ended (`Ending`) whether a test passed, as upstream's `bazel/run_tests.sh` does, with `panic_message` for `#[should_panic(expected = ...)]`. Then Cargo's lines: `running_line`, `case_line`, `failures` (each stream under its own header) and `result_line`. |
| `fmt` | `coil fmt`'s: which files it formats (`is_source`), and `first_difference` and `diff_line` for `--check`. |
| `report` | `failure` and `messages`: what to show of a failed step. They name the crate that failed to prove or compile, and keep the compiler's and the prover's messages. |
| `template` | The roots that `coil new` writes, from `src/templates/` through `include_str!`, and a new package's `Coil.toml` and `.gitignore`. |
| `layout` | `plan`: the folders and files of a new package, in order. `add_target` adds `/target/` to an existing `.gitignore`. |

## The build graph

`plan::plan` turns the project's `Unit`s, their files and a `Request` (build, check or test, proved or not, the profile and the packages) into the steps to run, in order: runs of `rattle`, and of `cc` for a program that calls C. coil runs them ([its engine](../../docs/bazel-removal.md#coils-own-engine)).

- **`crates`** has the crates: the library's seven, each of the project's with and without its tests, and for a test the two harnesses.
- **`steps`** has each step's arguments, inputs, outputs and reservation, as upstream's rules have them. A `Step`'s `inputs` are sources and toolchain files, and its `built` are the outputs that it reads of earlier steps. Both include the files that no argument names, such as a crate's modules, and `.contracts.records` beside its contracts.
- **`plan`** picks the steps. It starts from what the command asks for and goes back through what each step reads.
- **`checks`** refuses a plan that is out of order or lacks a proof. `plan` returns only what passes.
- **`key`** has a step's key: the SHA-256 of the compiler's hash, the arguments, and each input's path with its contents' hash, sorted by path.

A plan refuses a proved crate that depends on an unproved one, a proved program that calls C without the axioms for it, an axiom of a crate that calls no C or that the program's package and those below it don't have, a crate with a harness's name, sources in `target/build/`, a request that chooses no crate, and, in a proved build, anything but `.antt` files in `proofs/` and `lemmas/` and an `.antt` file with a `=` in its name.

[`crates/coil_plans`](../coil_plans/README.md) compares the steps with recordings of those of upstream's Bazel rules.

Three more modules decide what the engine does with a plan, and have no IO either:

- **`sums`** reads a package's `SHA256SUMS` and compares it with the files found. A missing, extra or different file is a problem, with its own message for `bin/rattle`.
- **`record`** has the text that says which key and outputs a step's result has, and the toolchain's stamps. Text that can't be read, or is cut short, stands for nothing.
- **`schedule`** picks the next step, from what is done and the free cores and memory. One step may always run.

## The templates

`src/templates/template_{bin,lib,bin_rust,lib_rust}/` hold the four roots that `coil new` can write: a binary that prints `Hello, world!` and a library with `greeting()`, each with one `#[test]`, in plain Rattle and in the Rust dialect. They aren't modules of `coil_core`. Each is a package of its own, a member of this repository's workspace, named after its folder. So `make test` proves and runs exactly the code that a new package starts with.

## Proofs

The crate is `#![never_panics]`. Building it checks every proof, its tests' included, with the default tactic `auto`. Only the build graph has specs and handwritten proofs:

- **Order.** In every plan, each step comes after all those that it reads from (`InOrder` in [`specs/Plans.antt`](specs/Plans.antt)).
- **Completeness.** A plan with a program's verdict also checks the proofs of the program's tests crate, and of every crate of the project below it: its typed theorem, and its tests' (`Complete`). This is about steps' kinds and crates. That their arguments are right is tested, not proved. The library's proofs, its tests' included, are trusted from the toolchain. That a program lists its axioms is tested, not proved, and `rattle` checks it again for each function.
- **The library.** A plan of the library checks the proofs of every crate, and of its tests (`IsProved`).
- **Keys.** `ordered_key` gives the SHA-256 of a text that [`specs/Keys.antt`](specs/Keys.antt) defines, and `one_key` in [`proofs/Keys.antt`](proofs/Keys.antt) shows that equal texts mean the same compiler, arguments and inputs. Sorting the inputs first is tested, not proved.

The contracts of `plan`, `plan_library` and `ordered_key` state these. As in `toml` and `spool_core`, the code never uses an operator that asks for a proof: it reads with `get`, `split_first` and iterators, and counts with `saturating_add`. No module is unproved.

## Tests

`tools/coil.sh test -p coil_core` covers:

- the full example from `docs/coil-manifest.md`, the defaults, and one error for each rule with its exact line;
- `[ffi]`, `axioms`, `static`, and the options of a target, with each rule's error;
- warnings for unknown keys and tables, and for `unproved-modules` with `proved = false`;
- target inference, with and without `[lib]` and `[[bin]]`, and each conflict that it reports;
- names, valid and invalid, and the suggestions;
- dependencies and `[workspace]`: each source and each error with its line, the `version` warning, members and their globs, virtual roots;
- the graph: the order, cycles, duplicates, reserved names, a dependency with no library, a key that isn't the package's name, and the proved/unproved rule with its exact message; `Coil.lock` parsed, rendered and stable, and its locked commits;
- the fixture workspace: `app` depending on `extra` and `util`, and an unproved build's command line with every library;
- plans: their refusals, a request that chooses nothing included, that only a proved build refuses a spec or proof whose name has a `=`, that the checks catch a plan out of order or with a proof missing, and one program of two;
- plans of programs that call C, proved and not, static and not, with libraries of their own; a package of which only some crates call C; which axioms each verdict gets, and the refusals; and a binary with a level of its own;
- keys: they change when a module is renamed, when two modules swap their contents, and with the compiler, a `.below`, a `.records` or a `.layouts`, but not with the order that the inputs are given in; a repeated input is refused, and `crates/coil_plans` checks that every step of its samples' plans has a key;
- the engine's decisions: a list of sums with a file missing, extra or different; a record cut short or with another key; when a stamp may stand for a file; which step starts, within the limits;
- the project's choices: folders, the member that `-p`, `run` and `add` take, a build's closure, and the order of the packages with the libraries that each is linked with;
- `coil add`'s edit: comments kept, an entry replaced with its comment, a git source with a tag, and refusals;
- the command line: every command, the options of `new` and `init`, `-v` and `-q`, option values and `--`, refusals and help;
- the plan of a new package, that its `Coil.toml` reads back, and `.gitignore` handling;
- which crate is the main one, and the specs and proofs folders of each; the `Finished` tags, `[partly proved]` included;
- the command line of an unproved build, at each level, with and without a library, and with `--watch`;
- what is shown of a failed step: an unanswered goal, a type error, and the crate named for a test's harness;
- `build`, `run` and `check`'s options, `run`'s arguments after `--`, and their refusals;
- `test`'s filter and options, `--` before a filter that starts with `-`, `fmt --check`, `clean`, and their refusals and help;
- the test list: each kind of line, blank lines, and the refusal of a line that can't be read, with its number; the filter and short names; every ending, as `run_tests.sh` reads it, a `should_panic` message from either form of the panic's line, and the last panic's; Cargo's lines;
- what `fmt` formats, the first line that differs, and the line that `--check` prints;
- the library's settings and their refusals; that its plan proves every crate with its tests, and which files ship; and what its key changes with.

The four templates are tested as packages: `tools/coil.sh test -p template_bin`, and so on.
