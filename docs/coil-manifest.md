# `Coil.toml`, coil's manifest

Each coil package has a `Coil.toml` at its root. It says what the package is called, which version it is, which crates it builds and how they are proved. `coil build` turns it into the `rattle` steps that compile and prove those crates ([What the keys do to a build](#what-the-keys-do-to-a-build)). [`crates/coil_core`](../crates/coil_core/README.md) reads the file (`coil_core::manifest`), and the tests there check each rule on this page.

The file is TOML, as [`crates/toml`](../crates/toml/README.md) reads it. Keys are kebab-case, as in Cargo.

## Example

`coil new hello` writes this:

```toml
[package]
name = "hello"
version = "0.1.0"
dialect = "rattle"
```

Every table and key:

```toml
[package]
name = "hello"                  # required
version = "1.2.3-rc.1"          # required: SemVer 2.0.0
dialect = "rust"                # optional: "rattle" (the default) or "rust"
toolchain = "stable-2026-12-22" # optional: the toolchain that the project pins

[lib]                           # optional
name = "hello_lib"              # default: the package's name
path = "src/lib.rt"             # default
test-timeout = 60               # default: seconds for each test of this crate
ffi = false                     # default true: [ffi] isn't for this crate, which has no `extern "C"` block

[[bin]]                         # optional, any number
name = "hello"                  # required
                                # path: src/main.rt, for the bin named after the package

[[bin]]
name = "tool"
path = "src/bin/tool.rs"        # default for this one: src/bin/tool.rt
o3 = true                       # default: what the profile does
test-timeout = 300              # as in [lib]
ffi = true                      # as in [lib]

[ffi]                           # optional: this package has `extern "C"` blocks; empty is enough for libc
libs = ["z"]                    # C libraries to link, as `cc -lz`
search = ["native/lib"]         # folders to look for them in, as `cc -L`

[proofs]
proved = true                   # default
unproved-modules = ["io-unproved", "string-unproved"]
const-eval = true               # default false
axioms = ["sys::libc::*"]       # contracts of C functions that this package takes on trust

[dependencies]                  # optional: coil packages with a library
util = { path = "../util" }     # a folder, relative to this package's
bar = { git = "https://example.com/bar.git", tag = "v1" }  # or rev = "...", or branch = "..."

[profile.release]
o3 = false                      # default true
static = true                   # default false: link programs that call C statically, with musl
```

## `[package]`

| Key | | What |
|---|---|---|
| `name` | required | The package's name, and the default name of its crates. See [Names](#names). |
| `version` | required | A version as [SemVer 2.0.0](https://semver.org/spec/v2.0.0.html) defines it, such as `0.1.0` or `1.0.0-rc.1+build.5`. [`crates/semver`](../crates/semver/README.md) is proved to accept exactly what SemVer's grammar allows. |
| `dialect` | `"rattle"` | `"rattle"` or `"rust"`. `"rust"` means that the crates' roots start with `#![dialect(Rust)]`, as `coil new --rust-dialect` writes them: overflow and bad indices panic, and fewer proofs are asked for (upstream's [`tests/dialect/README.md`](https://github.com/anthropics/rattle/blob/main/tests/dialect/README.md)). The dialect is set in the code, so the key records it for coil and for readers. A later coil may check that the roots agree. |
| `toolchain` | none | A spool toolchain name: `stable`, `nightly`, `stable-YYYY-MM-DD`, `nightly-YYYY-MM-DD` or a version such as `0.1.1+3237c1496` (the grammar is in [`crates/spool_core`](../crates/spool_core/README.md#toolchain-names)). It is checked, but nothing uses it yet: until the `coil` proxy ships with the toolchains, pin a toolchain for spool with a `rattle-toolchain.toml` (README, [Proxies and toolchain selection](../README.md#proxies-and-toolchain-selection)). |

## Targets: `[lib]` and `[[bin]]`

Each target is one crate, and each crate has one root. A crate's files are its root and the modules below it, under `src/`, plus its specs and proofs (upstream's [`docs/GUIDE.md`](https://github.com/anthropics/rattle/blob/main/docs/GUIDE.md#setting-up-a-crate)). Specs and proofs belong to one crate, since they name its modules, so each crate has folders of its own:

- the **main crate** has the package's `specs/`, `proofs/` and `lemmas/`, less their `bin/` folders. It is the library if there is one, else the binary named after the package, else the only binary;
- **every other binary** `<name>` has `specs/bin/<name>/`, `proofs/bin/<name>/` and `lemmas/bin/<name>/`, which it may lack.

So in a package with a library and `src/main.rt`, the library's proofs go in `proofs/`, and the binary's in `proofs/bin/<package>_bin/`.

| Key | | What |
|---|---|---|
| `lib.name` | the package's name | The library crate's name, which is what dependents write in `use`. |
| `lib.path` | `src/lib.rt` | Its root. |
| `bin.name` | required | A binary crate's name, which is the executable's. |
| `bin.path` | `src/main.rt` if `name` is the package's, else `src/bin/<name>.rt` | Its root. |
| `bin.o3` | the profile's | Whether this binary runs every optimization, in both profiles: `true` for a benchmark that a dev build should optimize too, `false` for one that a release build shouldn't. The programs that run its tests go by the profile alone. |
| `lib.test-timeout`, `bin.test-timeout` | `60` | How many seconds each test of the crate may run before `coil test` ends it, from 1 to 86400. |
| `lib.ffi`, `bin.ffi` | `true` | Whether the package's [`[ffi]`](#ffi) is for this crate. Set `false` for a crate with no `extern "C"` block of its own. With no `[ffi]` it does nothing, and coil warns. |

A root is a relative path under `src/` that ends in `.rt` or `.rs`, with only `A-Z a-z 0-9 _ - .` in its segments and no empty, `.` or `..` segment. The names of a package's crates are all different, and so are their roots.

Without a `[lib]` and `[[bin]]`, the targets are found as Cargo finds them:

- `src/lib.rt` makes a library named after the package;
- `src/main.rt` makes a binary named after the package, if no `[[bin]]` is written. If the library has the package's name, the binary is named `<package>_bin`, since two crates can't share a name.

A `[lib]` that is written counts, even with no `src/lib.rt`. The same goes for each `[[bin]]`. Inference never makes two crates share a name or a root. If it would, for example a `[[bin]] name = "hello"` in package `hello` next to a `src/lib.rt`, or a `<package>_bin` past 64 bytes, coil reports the conflict and asks for a `name` or `path` in `[lib]` or `[[bin]]` (`Manifest::targets`).

## `[proofs]`

| Key | Default | What |
|---|---|---|
| `proved` | `true` | Whether building checks the proofs. With `false`, a build skips its proofs and its dependencies'. Then no proved package may depend on this one, which coil checks before it builds (see [`[dependencies]`](#dependencies)). A package that calls C may be proved, with [`axioms`](#axioms-the-contracts-of-c). |
| `unproved-modules` | `[]` | Modules that the crate's theorem leaves out, as upstream names them: the module's path with `-` between its parts, such as `string-unproved`. Each is `a-z 0-9 _` in parts joined by `-`, and appears once. With `proved = false` they do nothing, and coil warns. |
| `const-eval` | `false` | Whether the crate's constants run another crate's `const fn`, as `thread_local!` or a static `AtomicUsize::new(0)` does. |
| `axioms` | `[]` | The contracts of C functions that the package's programs and tests take on trust: see [Axioms](#axioms-the-contracts-of-c). With `proved = false` they do nothing, and coil warns. |

The keys apply to each of the package's crates.

### Axioms: the contracts of C

No proof covers what a C function does. Rattle takes the contract that an `extern` block gives it, and a program's proof holds only if that contract is true. So a proved program has to name the contracts that it trusts:

```toml
[proofs]
axioms = ["sys::libc::*", "png::decode"]
```

- An axiom is `crate::path::name` for one function, `crate::path::*` for all of a module, or `crate::*` for all of a crate. The axioms of a logic, such as `Prim.Axiom.lem`, aren't supported yet.
- The key counts for the programs of its own package, and for the programs that run its tests, a library's too. **A dependency's `axioms` don't count for the packages above it**: each package with programs lists all that it trusts.
- Every package that calls C at or below a proved program has to be named, even if the program calls none of its functions, since C code can run without being called. A package calls C if it has an [`[ffi]`](#ffi) table that is for a crate which the program links. coil checks this before any step:

```text
error: `app` is proved, and `low` calls C, which no proof covers. If you trust the contracts of its `extern` blocks, add them to `[proofs]` of `app`'s Coil.toml: `axioms = ["low::*"]`; or build with `--unproved`
```

- An axiom has to be of a crate that calls C: one of the package's own, or the library of a package below it. Any other is an error, so that a typo or a dependency that has gone doesn't go unnoticed.
- `rattle` checks the rest: it refuses a verdict if the program needs a foreign contract that no axiom allows. coil then says to add the function to `axioms`.

coil writes the contracts that a program's verdict took on trust to `target/debug/<name>.axioms` (or `release/`), beside the program, and `Finished` says `[proved, with axioms]`.

**What such a verdict doesn't cover:** whether the contracts are true, what the C code does to the program's memory, the C compiler and linker, and the libc. Without foreign code, the verdict covers the executable itself. [`crates/sys/README.md`](../crates/sys/README.md) shows how to argue for each contract.

## `[ffi]`

A package with `extern "C"` blocks has this table. For libc, an empty one is enough:

```toml
[ffi]
```

| Key | Default | What |
|---|---|---|
| `libs` | `[]` | C libraries to link, by the name that `cc -l` takes: `z` for `libz.so` or `libz.a`. Each has only `A-Z a-z 0-9 _ . + -`, doesn't start with `-`, and appears once. |
| `search` | `[]` | Folders to look for them in, before the system's: relative to the package, or absolute. |

- Without the table, a program that calls the package's C functions isn't linked, and coil says that the table may be missing.
- Only the package with the `extern` blocks has the table. coil links every program above that package with its libraries.
- The table is for each of the package's crates that doesn't set `ffi = false`. **Set that for a crate with no `extern "C"` block**, such as a library beside a `src/main.rt` that calls C. `rattle` proves a program with C only if a crate that it links calls some, so without the key the programs that run the library's tests are refused:

```toml
[lib]
ffi = false
```

- So a proved program can't be linked with a package that has a C library and calls none of its functions, for example for a constructor alone.
- **Linking needs a C compiler**: a `cc` in `PATH`, such as gcc or clang. coil says so before any step if there is none. Programs that call no C don't need one, and nothing here needs rustc.
- coil builds no C code. Build your library first, and name its folder in `search`.
- A package may be proved, with [`axioms`](#axioms-the-contracts-of-c), or set `proved = false`.
- `build --unproved` works as for any package. `build --unproved --watch` doesn't: `rattle`'s watching session can't link C.
- `coil run` and `coil test` put the `search` folders on the program's `LD_LIBRARY_PATH`, so that it finds shared libraries there. A program that you start yourself has to find them by other means: coil puts no path in it. `cc` takes a shared library before a static one in the same folder.
- Rust libraries aren't supported.

By default, a program is linked with the system's libc, and needs it to run. With `[profile.release] static = true`, `coil build --release` links it with the musl that the toolchain ships, and it runs on any x86-64 Linux. A library in `libs` must then be a static one (`.a`), built for musl. The parts of libc that musl keeps in its `libc.a` are left out of the link, since the system has glibc's: `c`, `crypt`, `dl`, `m`, `pthread`, `resolv`, `rt`, `util` and `xnet`. So `libs = ["m"]` works for both.

## `[dependencies]`

Each key is a dependency, named as its package is, and each value says where the package is:

```toml
[dependencies]
util = { path = "../util" }                                       # a folder
bar = { git = "https://example.com/bar.git" }                     # a repository's default branch
baz = { git = "https://example.com/baz.git", tag = "v1.2.0" }     # a tag
qux = { git = "https://example.com/qux.git", branch = "next" }    # a branch
quux = { git = "file:///srv/git/quux.git", rev = "4f1c0de" }      # a commit, or anything `git rev-parse` takes
```

- A dependency is a coil package with a library: its `Coil.toml` has a `[package]`, and it has `src/lib.rt` or a `[lib]`. Its library becomes a dependency of every crate of the package that names it, binaries and tests included; its binaries aren't built.
- The key must be the dependency's package name (there is no renaming), and a valid [name](#names), so `core` or `my-lib` is an error.
- `path` is relative to the folder of the `Coil.toml` that has it. A package reached by two paths to the same folder is one package.
- `git` is a URL that `git` can fetch (`https://`, `ssh://`, `file://`, or a path). With none of `rev`, `tag` and `branch`, the dependency follows the repository's `HEAD`, which must name a branch that the repository has (a `tag`, `branch` or `rev` dependency doesn't need it). At most one of them may be given, and none without `git`. The package must be at the repository's root. A dependency, from git or a path, can't have a `[workspace]` in its Coil.toml: depending on a workspace's root, or on its members from git, isn't supported. A path dependency of a package from git must stay inside its repository.
- `version` gives a warning, and is ignored: coil has no registry. Other keys give a warning too.
- A value must be a table with exactly one of `path` and `git`.

**Proved packages and unproved dependencies.** A package with `[proofs] proved = true` (the default) can't depend on one with `proved = false`, directly or through another package: a program's verdict needs the proofs of every crate below it. coil checks this on every dependency when it resolves the project, before it builds anything:

```text
error: `app` is proved, so it can't depend on `util` (/home/me/util), which sets `[proofs] proved = false` (upstream's rule: a proved crate's proof needs its dependencies' proofs); make `util` proved, or set `proved = false` in `[proofs]` of `app`'s Coil.toml
```

A dependency that leaves some modules unproved (`unproved-modules`) is allowed, as upstream's `std` is.

When it resolves a project, coil also refuses: a cycle (`the dependencies form a cycle: util -> extra -> util`), two packages of one name, two crates of one name anywhere in the project (a program can't link both), a dependency without a library, a key that isn't the package's name, and a path with no `Coil.toml`.

`coil add <name> --path <folder>` and `coil add <name> --git <url> [--rev|--tag|--branch <ref>]` write the entry as an inline table, in the package of the working directory or the one that `-p` names. `--path` is relative to the working directory, and Coil.toml keeps it relative to the package. coil writes the file again with its comments (`toml::write_formatted`), with its keys and tables in order, and resolves the project with the new dependency before it keeps the file: if the dependency isn't a package of that name with a library, or breaks a rule above, Coil.toml is left as it was. An inline table longer than 80 columns is written as a `[dependencies.<name>]` table, which means the same.

## `[workspace]`

A workspace is several packages that build together, with one `target/` and one `Coil.lock`, at the workspace's root:

```toml
# ws/Coil.toml
[workspace]
members = ["app", "util", "libs/*"]   # folders below this one; `*` as the last part takes each folder there with a Coil.toml
exclude = ["libs/old"]                # optional
```

- The root's `Coil.toml` may also have a `[package]`, which is then a member too (its tables stay as for any package), or only `[workspace]` (a virtual root), when no other table is allowed.
- A member must be inside the root's folder, and have a `Coil.toml` with a `[package]`. A member can't be a workspace itself: workspaces don't nest.
- Members depend on each other with `path` dependencies, like any package.
- From any folder, coil finds the nearest `Coil.toml` above, then keeps looking further up for a workspace whose members include it, as Cargo does. A package that isn't a member of one is a project of its own.
- `coil build`, `check` and `test` work on every member, or on the one that `-p <name>` (`--package`) names. `coil run` runs a binary of `-p`'s package, else of the member whose folder holds the working directory, else of the only member with a binary. Binaries go to the root's `target/debug/` and `target/release/`. `coil fmt` formats every member's `src/`, and `coil clean` removes the root's `target/`.
- `Finished` says `[proved]`, `[proved, with axioms]`, `[partly proved]` or `[unproved]` for the members built and their dependencies.

## `Coil.lock`

coil writes `Coil.lock` at the project's root every time it resolves the project, if it changed. It lists every package, members and dependencies, sorted by name, each with its dependencies; a package from git also has its source, the URL, the reference that Coil.toml asks for and the commit that it resolved to:

```toml
# Written by coil from the packages that it resolved. Don't edit it: `coil update` refreshes it.

version = 1

[[package]]
dependencies = ["bar", "util"]
name = "app"
version = "0.1.0"

[[package]]
name = "bar"
source = "git+https://example.com/bar.git?tag=v1#9fceb02d0ae598e95dc970b74767f19372d61af8"
version = "1.0.0"

[[package]]
name = "util"
version = "0.1.0"
```

- A git dependency stays at its locked commit, even when its branch or tag moves, as long as its URL and reference in Coil.toml are what the lock has. A new dependency, or a changed URL or reference, is resolved again.
- `coil update` resolves every git dependency again, to the newest commit of its reference; `coil update <name>...` only the ones named. A name that isn't a git dependency of the project is an error.
- `--locked`, on `build`, `run`, `check` and `test`, fails if the lock would change or is missing, and writes nothing. A git dependency that the lock doesn't pin fails it at once, before anything is fetched. The message: `` `Coil.lock` needs to change, and --locked forbids it; run coil without --locked, or `coil update` ``. Use it in CI, with the lock committed.
- Path dependencies have no source and no hash in the lock: they are what is on disk.

## The git cache

Git dependencies are kept in spool's home, shared by every project: `$SPOOL_HOME/git/` (by default `~/.spool/git/`).

- `db/<name>-<hash>/` is a bare repository for each URL, where `<hash>` is the first 16 hex digits of the URL's SHA-256. `git fetch` fills it with the remote's branches, tags and `HEAD`.
- `checkouts/<name>-<hash>/<commit>/` holds a commit's files. coil makes it under a temporary name and renames it into place, so a checkout that is there is whole; it is never written again. The generated module links to it.

coil fetches only when it must: on `coil update`, for a dependency that isn't locked yet, or for a locked commit that isn't in the cache. Otherwise it works offline. It runs `git` from `PATH`, with prompts for credentials turned off, so a private repository needs credentials that git finds without asking (an SSH agent, or a credential helper). Removing `$SPOOL_HOME/git/` is safe: coil fetches again what it needs.

## `[profile.release]`

| Key | Default | What |
|---|---|---|
| `o3` | `true` | Whether `coil build --release` (and `coil run --release`) runs every optimization, for the binaries. Other builds don't. A binary's own `o3` goes first. With `--unproved`, it is `-O3`. |
| `static` | `false` | Whether `--release` links the package's programs that call C statically, with the toolchain's musl ([`[ffi]`](#ffi)). A program that calls no C is always static. This needs a toolchain from 0.4.0 on. |

## What the keys do to a build

coil runs `rattle`'s own steps for each crate ([the steps](bazel-removal.md#the-steps)), and [`coil_core`](../crates/coil_core/README.md#the-build-graph) plans them. Results go to `target/build/<crate>/`. This package:

```toml
[package]
name = "hello"
version = "0.1.0"

[lib]
name = "hello_lib"

[proofs]
unproved-modules = ["io-unproved"]
```

with `src/lib.rt` and `src/main.rt`, has two crates, the library `hello_lib` and the binary `hello`, which depends on it. `coil build --release` runs for `hello_lib`: `interface` and `bodies`, which compile it, `contracts`, `theorem` and `typing`, which prove it, and the same proofs again with its tests. For `hello` it runs `interface`, `bodies`, `theorem`, its tests' proofs, and `verdict -O3`, which checks all of them and writes the executable. With the keys:

| Key | What it does to the steps |
|---|---|
| `lib.path`, `bin.path` | The crate's root, the source that each step is given. The step also reads every file under `src/`, so a change to any of them reruns it. |
| `proved = false` | The package's crates get no proving step. Its programs are linked with no verdict, as with `--unproved`. |
| `unproved-modules` | Each module is an `--unproved-module` of `theorem`. Its tests' harnesses then get no verdict, so `coil test` links them unproved, and still proves the rest of the crate. |
| `const-eval = true` | The proving steps are also given the code of the crates that this one uses (`.rtc`), which the compiling steps always have. |
| `[profile.release] o3` | `-O3` in a program's last step, with `--release`: a program's `verdict`, and those of the tests' harnesses. The proofs before it are the same for both profiles, so a release build uses those that a dev build checked. |
| `bin.o3` | The same, for one binary and in both profiles. |
| `[ffi]`, `ffi` | A program with a crate that the table is for, at or below it, gets three more steps: `rattle imports`, which writes an object that asks for the C functions; `cc`, which links it with `libs` and the libc into an image; and the program's last step takes that with `--image`. |
| `axioms` | Each one of a crate at or below the program is an `--axiom` of its `verdict`. |
| `static` | `cc` links the image with `lib/rattle/musl/` of the toolchain. |
| `test-timeout` | Nothing: only `coil test` reads it, when it runs the tests. |
| `[dependencies]` | A crate's steps read what its own package's library, and the library of each dependency, gave: interfaces, contracts and theorems. |

- A crate's specs and proofs are the `.antt` files of its folders above. An `.antt` file with a `=` in its name is refused in a proved build, since `rattle` couldn't be told about it. In a proved build, nothing but `.antt` files may lie in `proofs/` and `lemmas/` either.
- coil leaves out the files that an editor keeps beside an open one, such as vim's `.main.rt.swp` and `main.rt~` (`coil_core::unit::is_editor_file`), so opening a source changes no build. So a source mustn't include one: coil wouldn't see it change.
- Each crate takes its `[proofs]` from its own package's Coil.toml. A dependency adds only its library.
- `--unproved` compiles every crate and links the programs, and proves nothing. Those programs have files of their own in `target/build/`, so the proved ones stay. `--watch`, which is always unproved, runs `rattle build --unproved --watch` from the sources instead. It reads each crate as `NAME=ROOT,DEP,...`, so there a crate whose path has a `,` or `=` is refused.
- `Finished` says `[proved]` when every crate's theorem is whole, `[partly proved]` with `unproved-modules`, `[proved, with axioms]` when a package among them has `[ffi]`, and `[unproved]` with `proved = false` or `--unproved`.
- `cc` runs in every build of a program that calls C. What it reads of the system, such as the libc, is in no plan, so coil can't tell when its result is out of date. It takes a fraction of a second. The steps after it run again only if it made another image.

## Names

The package's name and each crate's name are `[a-z][a-z0-9_]*`, at most 64 bytes, because each becomes a crate's name. A name may not be:

- a crate that every toolchain has: `alloc`, `core`, `os`, `proc_macro`, `std`, `test`;
- a keyword of Rust, strict or reserved, or one that Rattle adds: `fn`, `mod`, `self`, `type`, `gen`, `ghost`, `requires`, `ensures` and the rest that `coil_core::name::KEYWORDS` lists.

`-` and capitals aren't allowed. The error suggests the name with `_` and in lowercase, so `my-App` suggests `my_app`.

## Errors and warnings

A problem that makes the file meaningless is an error, and the first one stops coil. These are errors: TOML that doesn't parse, a missing required key, a value of the wrong type, and a value that the rules above don't allow. A key or table that coil doesn't know only gives a warning, so that a typo doesn't go unnoticed and a later coil's key doesn't stop an older one. Both name the key and its line (`FieldError::text`):

```text
line 3: `package.version` is not a SemVer version, such as `0.1.0`: a number has a leading zero at byte 1
line 2: `package.name`: `my-app` is not a valid name: it may only have `a-z`, `0-9` and `_`, not `-`; use `my_app`
line 4: unknown key `package.edition`, which coil ignores
```

The line is that of the key, or of the table's header when a key is missing. For a missing `[package]` there is no line.

## What `coil new` and `coil init` write

```text
hello/
  Coil.toml      [package] name, version = "0.1.0", dialect
  src/main.rt    prints a greeting, with one #[test] (src/lib.rt with --lib)
  specs/         empty
  proofs/        empty
  .gitignore     /target/
  .git/          from `git init`, unless the folder is in a repository already, or --vcs none
```

The roots are the files in [`crates/coil_core/src/templates/`](../crates/coil_core/src/templates). Each is a package of this repository's workspace, which `make test` proves and tests, so a new package starts from code that builds and passes its test.

`coil init` makes a package in a folder that may hold files already. It writes only what is missing, adds `/target/` to an existing `.gitignore` that lacks it, and stops if `Coil.toml` is there. Without `--lib` or `--bin`, a folder with `src/lib.rt` and no `src/main.rt` becomes a library.

If `coil new` fails partway, for example on a full disk, it removes the folders that it made, so it can be run again.
