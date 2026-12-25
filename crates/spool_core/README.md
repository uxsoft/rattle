# spool_core

spool's logic, with no side effects: what a toolchain name means, what a channel manifest must say, where the dist root is, what the settings and install records hold, whether an install has work to do, which toolchain a proxy runs, what the command line asks for, and whether a package's tar archive is safe to unpack. It is pure Rattle with no FFI, and it is **proved never to panic**, whatever its input. [`crates/spool`](../spool) is the thin unproved layer that does the IO: files, `curl`, `zstd`, `tar` and the terminal.

## Modules

| Module | What |
|---|---|
| `name` | The toolchain-name grammar, below. `ToolchainName::parse`, `to_text` (the canonical text, which is also the folder name), `is_channel`. `Date::parse` takes real calendar dates only. |
| `manifest` | The channel manifest, schema 1 ([`dist/SCHEMA.md`](../../dist/SCHEMA.md)). `Manifest::parse` checks every rule there: the schema number, required keys and their types, channel, date, version, a 40-digit commit, 64-digit lowercase sha256, size, url segments and unique targets. Unknown keys are ignored. Errors carry the line, from `toml::Document::position`. `package_for(target)`, `matches(&name)`. |
| `dist` | `DistRoot::parse` (`file:///path`, `file://localhost/path`, `https://host/...`, or `https://github.com/<owner>/<repo>/releases`, which has a layout of its own), `resolve` (`SPOOL_DIST_SERVER`, then the settings, then `DEFAULT_DIST_SERVER`, this repository's releases), `join` (for https, each `+` becomes `%2B`), and where each root has its manifests: `manifest_path(&root, &name)` and `release_path(&root)`. |
| `settings` | `settings.toml`: `default-toolchain`, `dist-server` and the `[overrides]` table (`overrides`, `set_override`, `remove_override`). Other keys and tables are kept when it is written again. An invalid `default-toolchain`, or an override that isn't a string, doesn't stop the file from being read; `default_problem` reports the first, and `select` the second when it picks it. |
| `select` | Which toolchain a proxy runs: `resolve` over an abstract `Input` (the `+<name>`, `SPOOL_TOOLCHAIN`, the working directory, the overrides, the toolchain files found and the default). The order is `+<name>`, `SPOOL_TOOLCHAIN`, then a walk up from the working directory where the first folder with an override or a `rattle-toolchain.toml` decides (the override first), then the default. The first source that is set decides, and an invalid name there is an error that names it. `Source` says why (`reason`, `describe`) and whether a missing toolchain is installed (`auto_installs`, only for a file). Without a working directory (one that can't be read) there is no walk. The default is passed as written, so an invalid one is reported rather than skipped. |
| `toolchain_file` | `rattle-toolchain.toml`: `[toolchain] channel = "<name>"`, with errors that carry the line. |
| `paths` | `normalize` (made absolute, `.`, `..` and `//` folded), `ancestors` and `join`, on paths as text. |
| `record` | The install record, `toolchains/<name>/.spool-toolchain.toml`. |
| `plan` | `decide` (install, reinstall or up to date), `needs_manifest`, `update_targets` (installed channels only), and the text of `list` and `show`. |
| `args` | The command line, parsed by hand, and the help texts. `invoked_as` tells spool from its proxies (`PROXIES`) by `argv[0]`. |
| `release` | spool's own release manifest, `spool-release.toml` ([`dist/SCHEMA.md`](../../dist/SCHEMA.md#release-manifest)): `[release] version` and the channel manifest's `[[package]]` rules, which it shares with `manifest`. |
| `shell` | The shell setup that `self install` writes: `env_sh` and `env_fish` (put `SPOOL_HOME/bin` first on PATH, once), `source_lines` (`. "$HOME/.spool/env"` when the home is below HOME, else the quoted absolute path), and `add_line` and `remove_lines`, which keep the rest of a profile byte for byte. |
| `tarcheck` | The archive check, below. |
| `fields` | Typed TOML fields with errors that name the field and its line. |

## Toolchain names

```text
name    := channel | channel "-" date | version
channel := "stable" | "nightly"
date    := YYYY "-" MM "-" DD            a real calendar date
version := digit [0-9A-Za-z.+-]*         at most 128 bytes
```

A channel tracks its latest build, and `spool update` moves it. A dated name and a version are pins. The canonical text starts with a letter or a digit and has no `/`, so it is always one safe path segment.

## The archive check

`tarcheck::Checker` reads the tar stream as `zstd -dc` gives it, in chunks of any size, before anything is unpacked. It checks every header's checksum and skips the data. It refuses the archive unless every member is under the one top folder `rattle-<version>-<target>/` and is one of these:

- a regular file or a folder whose path is relative, with no empty, `.` or `..` segment;
- a symlink whose target is relative, of the form `(../)*rest`, where `rest` has no `.`, `..` or empty segment, and doesn't climb above the top folder from the link's own folder.

A folder or symlink must have a size of 0: GNU tar reads data only after a regular file's header, so a checker that skipped a folder's "data" would miss headers that tar extracts. No member may lie below a symlink, or at the path of one. With that rule the lexical check of a target is enough, as the module's comment explains. The checker reads ustar headers, GNU `L` and `K` long names, and the POSIX prefix. It refuses hard links, devices, FIFOs, pax headers, sizes in base-256, and an archive that ends before its end-of-archive block.

## Proofs

The crate is `#![never_panics]`. Building it checks every proof, its tests' included, with the default tactic `auto` and no handwritten proofs. That works because, as in `toml`, the code never uses an operator that asks for a proof: it reads bytes with `get` and `split_at_checked`, counts with `saturating_add` and `checked_mul`, and converts with `try_from`. No module is unproved.

## Tests

`bazel test //crates/spool_core:spool_core_test` covers:

- the name grammar, valid and invalid;
- the manifest example from `dist/SCHEMA.md`, and one error for each rule, with its line;
- dist roots, which URLs are GitHub's releases and which only look like them, joining, and the manifests' paths under each kind of root;
- settings and record round trips;
- install decisions, update targets, and the exact text of `list` and `show`;
- toolchain selection, exhaustively: all 32 combinations of the five sources; an override and a file at every pair of depths of the walk; whole-folder matching; an invalid name in each source, and that one below the source that decides is never read;
- toolchain files, path normalization and ancestors, and the overrides in the settings;
- the command line, and how spool was invoked;
- the archive check, on tar streams built byte for byte in the test and fed in chunks of 1, 7, 512 and 1000 bytes: long names, the POSIX prefix, and every kind of refusal.

`crates/spool`'s tests run the commands end to end. They run the proxies too, under each way of selecting a toolchain, by running the program that the proxy would exec.
