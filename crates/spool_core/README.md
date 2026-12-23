# spool_core

spool's logic, with no side effects: what a toolchain name means, what a channel manifest must say, where the dist root is, what the settings and install records hold, whether an install has work to do, what the command line asks for, and whether a package's tar archive is safe to unpack. It is pure Rattle with no FFI, and it is **proved never to panic**, whatever its input. [`crates/spool`](../spool) is the thin unproved layer that does the IO: files, `curl`, `zstd`, `tar` and the terminal.

## Modules

| Module | What |
|---|---|
| `name` | The toolchain-name grammar, below. `ToolchainName::parse`, `to_text` (the canonical text, which is also the folder name), `is_channel`. `Date::parse` takes real calendar dates only. |
| `manifest` | The channel manifest, schema 1 ([`dist/SCHEMA.md`](../../dist/SCHEMA.md)). `Manifest::parse` checks every rule there: the schema number, required keys and their types, channel, date, version, a 40-digit commit, 64-digit lowercase sha256, size, url segments and unique targets. Unknown keys are ignored. Errors carry the line, from `toml::Document::position`. `package_for(target)`, `matches(&name)`. |
| `dist` | `DistRoot::parse` (`file:///path`, `file://localhost/path`, or `https://host/...`), `resolve` (`SPOOL_DIST_SERVER`, then the settings, then the placeholder `DEFAULT_DIST_SERVER`), `join` (for https, each `+` becomes `%2B`), and `manifest_path(&name)`. |
| `settings` | `settings.toml`: `default-toolchain` and `dist-server`. Other keys and tables are kept when it is written again. An invalid `default-toolchain` doesn't stop the file from being read; `default_problem` reports it. |
| `record` | The install record, `toolchains/<name>/.spool-toolchain.toml`. |
| `plan` | `decide` (install, reinstall or up to date), `needs_manifest`, `update_targets` (installed channels only), and the text of `list` and `show`. |
| `args` | The command line, parsed by hand, and the help texts. |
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
- dist roots, joining and manifest paths;
- settings and record round trips;
- install decisions, update targets, and the exact text of `list` and `show`;
- the command line;
- the archive check, on tar streams built byte for byte in the test and fed in chunks of 1, 7, 512 and 1000 bytes: long names, the POSIX prefix, and every kind of refusal.

`crates/spool`'s tests run the commands end to end.
