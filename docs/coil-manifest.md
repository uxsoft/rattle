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

[dependencies]                  # must be empty for now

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

Each target is one crate, and each crate has one root. A crate's files are its root and the modules below it, under `src/`, plus the package's `specs/`, `proofs/` and `lemmas/` (upstream's [`docs/GUIDE.md`](https://github.com/anthropics/rattle/blob/main/docs/GUIDE.md#setting-up-a-crate)).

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
| `proved` | `true` | `proved` | Whether building checks the proofs. With `false`, a build skips its proofs and its dependencies'. Then no proved crate may depend on this package, which a later coil enforces. A package that uses FFI has to set it to `false`. |
| `unproved-modules` | `[]` | `unproved` | Modules that the crate's theorem leaves out, as upstream names them: the module's path with `-` between its parts, such as `string-unproved`. Each is `a-z 0-9 _` in parts joined by `-`, and appears once. With `proved = false` they do nothing, and coil warns. |
| `const-eval` | `false` | `const_eval` | Whether the crate's constants run another crate's `const fn`, as `thread_local!` or a static `AtomicUsize::new(0)` does. |

The keys apply to each of the package's crates.

## `[dependencies]`

Reserved for path and git dependencies, which come in a later coil. For now the table may be written, but it must be empty: a dependency in it is an error.

## `[profile.release]`

| Key | Default | Rule attribute | What |
|---|---|---|---|
| `o3` | `true` | `o3` | Whether `coil build --release` (and `coil run --release`) runs every optimization, for the binaries. Other builds don't. With `--unproved`, it is `-O3`. |

## The generated BUILD.bazel

For each crate, `coil build` writes a rule in `target/bazel/BUILD.bazel`, whose `src`, `specs`, `proofs` and `lemmas` are links to the package's own. This package:

```toml
[package]
name = "hello"
version = "0.1.0"

[lib]
name = "hello_lib"

[proofs]
unproved-modules = ["io-unproved"]
```

with `src/lib.rt` and `src/main.rt`, gives, for `coil build --release`:

```starlark
load("@rattle//bazel:rules.bzl", "rattle_binary", "rattle_library")

rattle_library(
    name = "hello_lib",
    root = "src/lib.rt",
    unproved = ["io-unproved"],
    deps = [
        "@rattle//library/std",
    ],
)

rattle_binary(
    name = "hello",
    root = "src/main.rt",
    unproved = ["io-unproved"],
    o3 = True,
    deps = [
        ":hello_lib",
        "@rattle//library/std",
    ],
)
```

- `root` is the crate's root. `srcs`, `specs` and `proofs` are the rules' defaults: everything under `src/`, `specs/` and `lemmas/`, and `proofs/`.
- `proved = false` writes `proved = False`, and then no `unproved`. `const-eval = true` writes `const_eval = True`.
- `o3 = True` is there only for a binary in `coil build --release`, unless `[profile.release] o3 = false`.
- Each binary depends on the library, if there is one, as in Cargo.

`coil build --unproved` uses no Bazel. It builds each binary with `rattle build --unproved`, the library first, and `-O3` in an optimized release.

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
