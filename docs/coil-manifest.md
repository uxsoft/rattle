# `Coil.toml`, coil's manifest

Each coil package has a `Coil.toml` at its root. It says what the package is called, which version it is, which crates it builds and how they are proved. `coil build` turns it into a Bazel module in `target/bazel/` that uses upstream's `rattle_library` and `rattle_binary` (`@rattle//bazel:rules.bzl`), so a package needs no Bazel files of its own. The keys below map to those rules' attributes, as [The generated BUILD.bazel](#the-generated-buildbazel) shows. [`crates/coil_core`](../crates/coil_core/README.md) reads the file (`coil_core::manifest`), and the tests there check each rule on this page.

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

[[bin]]                         # optional, any number
name = "hello"                  # required
                                # path: src/main.rt, for the bin named after the package

[[bin]]
name = "tool"
path = "src/bin/tool.rs"        # default for this one: src/bin/tool.rt

[proofs]
proved = true                   # default
unproved-modules = ["io-unproved", "string-unproved"]
const-eval = true               # default false

[dependencies]                  # optional: coil packages with a library
util = { path = "../util" }     # a folder, relative to this package's
bar = { git = "https://example.com/bar.git", tag = "v1" }  # or rev = "...", or branch = "..."

[profile.release]
o3 = false                      # default true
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

A root is a relative path under `src/` that ends in `.rt` or `.rs`, with only `A-Z a-z 0-9 _ - .` in its segments and no empty, `.` or `..` segment. The names of a package's crates are all different, and so are their roots.

Without a `[lib]` and `[[bin]]`, the targets are found as Cargo finds them:

- `src/lib.rt` makes a library named after the package;
- `src/main.rt` makes a binary named after the package, if no `[[bin]]` is written. If the library has the package's name, the binary is named `<package>_bin`, since two crates can't share a name.

A `[lib]` that is written counts, even with no `src/lib.rt`. The same goes for each `[[bin]]`. Inference never makes two crates share a name or a root. If it would, for example a `[[bin]] name = "hello"` in package `hello` next to a `src/lib.rt`, or a `<package>_bin` past 64 bytes, coil reports the conflict and asks for a `name` or `path` in `[lib]` or `[[bin]]` (`Manifest::targets`).

## `[proofs]`

| Key | Default | Rule attribute | What |
|---|---|---|---|
| `proved` | `true` | `proved` | Whether building checks the proofs. With `false`, a build skips its proofs and its dependencies'. Then no proved package may depend on this one, which coil checks before it builds (see [`[dependencies]`](#dependencies)). A package that uses FFI has to set it to `false`. |
| `unproved-modules` | `[]` | `unproved` | Modules that the crate's theorem leaves out, as upstream names them: the module's path with `-` between its parts, such as `string-unproved`. Each is `a-z 0-9 _` in parts joined by `-`, and appears once. With `proved = false` they do nothing, and coil warns. |
| `const-eval` | `false` | `const_eval` | Whether the crate's constants run another crate's `const fn`, as `thread_local!` or a static `AtomicUsize::new(0)` does. |

The keys apply to each of the package's crates.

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

**Proved packages and unproved dependencies.** A package with `[proofs] proved = true` (the default) can't depend on one with `proved = false`, directly or through another package: upstream's rules prove a crate with its dependencies' proofs. coil checks this on every dependency when it resolves the project, before Bazel runs:

```text
error: `app` is proved, so it can't depend on `util` (/home/me/util), which sets `[proofs] proved = false` (upstream's rule: a proved crate's proof needs its dependencies' proofs); make `util` proved, or set `proved = false` in `[proofs]` of `app`'s Coil.toml
```

A dependency that leaves some modules unproved (`unproved-modules`) is allowed, as upstream's `std` is.

When it resolves a project, coil also refuses: a cycle (`the dependencies form a cycle: util -> extra -> util`), two packages of one name, two crates of one name anywhere in the project (each crate is a Bazel package `//<crate>` of one module), a dependency without a library, a key that isn't the package's name, and a path with no `Coil.toml`.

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
- `Finished` says `[proved]`, `[partly proved]` or `[unproved]` for the members built and their dependencies.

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

| Key | Default | Rule attribute | What |
|---|---|---|---|
| `o3` | `true` | `o3` | Whether `coil build --release` (and `coil run --release`) runs every optimization, for the binaries. Other builds don't. With `--unproved`, it is `-O3`. |

## The generated BUILD.bazel

Each crate is a Bazel package of its own, `target/bazel/<crate>/`. Its `BUILD.bazel` has the crate's rule, its `src` is a link to the package's `src/`, and its `specs`, `proofs` and `lemmas` are links to the crate's folders above, where they exist. Bazel names a spec or proof module by its path below the Bazel package, so a crate can't share one with another: a binary would look for the library's modules in its own crate. This package:

```toml
[package]
name = "hello"
version = "0.1.0"

[lib]
name = "hello_lib"

[proofs]
unproved-modules = ["io-unproved"]
```

with `src/lib.rt` and `src/main.rt`, gives, for `coil build --release`, `target/bazel/hello_lib/BUILD.bazel`:

```starlark
load("@rattle//bazel:rules.bzl", "rattle_binary", "rattle_library", "rattle_test")

rattle_library(
    name = "hello_lib",
    root = "src/lib.rt",
    specs = glob(
        ["specs/**/*.antt", "lemmas/**/*.antt"],
        exclude = ["specs/bin/**", "lemmas/bin/**"],
        allow_empty = True,
    ),
    proofs = glob(["proofs/**/*.antt"], exclude = ["proofs/bin/**"], allow_empty = True),
    unproved = ["io-unproved"],
    deps = [
        "@rattle//library/std",
    ],
)

rattle_test(
    name = "hello_lib_test",
    crate = ":hello_lib",
    proved = False,
    o3 = True,
)
```

and `target/bazel/hello/BUILD.bazel`, whose `proofs` link leads to `proofs/bin/hello/`:

```starlark
load("@rattle//bazel:rules.bzl", "rattle_binary", "rattle_library", "rattle_test")

rattle_binary(
    name = "hello",
    root = "src/main.rt",
    unproved = ["io-unproved"],
    o3 = True,
    deps = [
        "//hello_lib",
        "@rattle//library/std",
    ],
)

rattle_test(
    name = "hello_test",
    crate = ":hello",
    proved = False,
    o3 = True,
)
```

- `root` is the crate's root, and `srcs` the rules' default, everything under `src/`. The main crate's `specs` and `proofs` leave out the other binaries' `bin/` folders; another binary's are the rules' defaults, in its own folders.
- `proved = false` writes `proved = False`, and then no `unproved`. `const-eval = true` writes `const_eval = True`.
- `o3 = True` is there only for a binary, and each crate's `rattle_test`, in a release (`--release`), unless `[profile.release] o3 = false`.
- Each binary depends on the library, if there is one, as in Cargo.
- Each crate has upstream's `rattle_test`, `<crate>_test`, which `coil test` builds. It says `proved = False` when the crate isn't proved, or leaves modules unproved as here, since then its tests' harness gets no verdict. (`coil test` then builds `<crate>.tests` too, so the crate's own proofs are still checked.) In an optimized release it has `o3 = True`, since its harnesses are binaries, a library's included.
- `target/bazel/_unproved/<crate>/` holds a copy of each crate's package for `coil test --unproved`: the same rules with `proved = False` and no `unproved` or `o3`, each binary depending on the library's copy, `//_unproved/hello_lib`.
- `Finished` says `[proved]` when every crate's theorem is whole, `[partly proved]` with `unproved-modules`, and `[unproved]` with `proved = false` or `--unproved`.

`coil build --unproved` uses no Bazel. It builds each binary with `rattle build --unproved`, run in the project's folder, so the crates inside it are given by relative paths. rattle reads each crate as `NAME=ROOT,DEP,...`, so a crate outside the project whose path has a `,` or `=` is refused with a message. It builds its package's library and every library that it depends on first, in order, and `-O3` in an optimized release.

### With dependencies

Each package of the project, members and dependencies, adds its crates to the one module; a dependency adds only its library. A crate depends on its own package's library, then on the library of each of its package's dependencies, sorted by name. In the fixture workspace of `coil_core`'s and coil's tests, `ws/` with the members `app` (a binary) and `util` (a library), and `extra`, a library in `../extra` that `app` depends on, `target/bazel/app/BUILD.bazel` is, for `coil build --release`:

```starlark
rattle_binary(
    name = "app",
    root = "src/main.rt",
    specs = glob(
        ["specs/**/*.antt", "lemmas/**/*.antt"],
        exclude = ["specs/bin/**", "lemmas/bin/**"],
        allow_empty = True,
    ),
    proofs = glob(["proofs/**/*.antt"], exclude = ["proofs/bin/**"], allow_empty = True),
    o3 = True,
    deps = [
        "//extra",
        "//util",
        "@rattle//library/std",
    ],
)
```

Each crate takes its `[proofs]` from its own package's Coil.toml. The links of a package inside the root are relative, as for one package (`target/bazel/util/src` → `../../../util/src`); those of a package outside it, a path dependency elsewhere or a checkout in the git cache, are absolute (`target/bazel/extra/src` → `/home/me/extra/src`). The unproved copies depend on the copies of the libraries, `//_unproved/extra`.

## Names

The package's name and each crate's name are `[a-z][a-z0-9_]*`, at most 64 bytes, because each becomes a crate's name and a Bazel target's. A name may not be:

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

The roots are the files in [`crates/coil_core/src/templates/`](../crates/coil_core/src/templates). coil's own build proves and tests them as crates, so a new package starts from code that builds and passes its test.

`coil init` makes a package in a folder that may hold files already. It writes only what is missing, adds `/target/` to an existing `.gitignore` that lacks it, and stops if `Coil.toml` is there. Without `--lib` or `--bin`, a folder with `src/lib.rt` and no `src/main.rt` becomes a library.

If `coil new` fails partway, for example on a full disk, it removes the folders that it made, so it can be run again.
