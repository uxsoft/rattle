# Dist root and channel manifest, schema 1

This is the contract between `dist/build-package.sh` and `dist/publish-local.sh`, which write a dist root, and spool, which reads one from `SPOOL_DIST_SERVER`. The reader is [`crates/spool_core`](../crates/spool_core/README.md) (`manifest`, `dist` and `tarcheck`), on top of [`crates/toml`](../crates/toml/README.md). The format is a strict subset of TOML, so that a small hand-written parser can read it and any TOML parser still accepts it.

## Dist root

`SPOOL_DIST_SERVER` is the root: an `https://` URL or a `file://` path to a folder. Under it:

```
channel-rattle-stable.toml
channel-rattle-nightly.toml
dist/<YYYY-MM-DD>/channel-rattle-<channel>.toml
rattle/<version>/channel-rattle.toml
rattle/<version>/rattle-<version>-<target>.tar.zst
rattle/<version>/rattle-<version>-<target>.tar.zst.sha256
spool-release.toml
spool-init.sh
spool/<version>/<target>/spool
spool/<version>/<target>/spool.sha256
```

- A channel's latest manifest is at `<root>/channel-rattle-<channel>.toml`. The channels are `stable` and `nightly`.
- Each manifest is also kept where a pinned toolchain name finds it. spool reads:
  - `dist/<date>/channel-rattle-<channel>.toml` for `<channel>-<date>`, such as `stable-2026-12-22`. Its `channel.date` is that date. A later build of the same channel on the same date replaces it.
  - `rattle/<version>/channel-rattle.toml` for a version, such as `0.1.1+3237c1496`. Its `toolchain.version` is that version. It is written once, like the archive beside it.

  Both are copies of the channel's manifest, written before it. Clients check that a manifest they fetched names what they asked for. These files were added without a new schema number, since old readers never look for them.
- An archive is at `<root>/<url>`, where `url` comes from the manifest. Clients take it from there and never build the path themselves.
- The `.sha256` file beside each archive is in `sha256sum` format: 64 lowercase hex digits, two spaces, the archive's file name and a newline. It is there for people and mirrors. Clients check against the manifest's `sha256`.
- Archives are never replaced. A version names one archive for good. A manifest is replaced atomically, and only after its archive is in place.
- `spool-release.toml`, `spool-init.sh` and `spool/` are spool itself: see [Release manifest](#release-manifest). They were added without a new schema number, since toolchain readers never look at them.

## Versions

- `stable`: `<base>+<commit>.std.<rev>`, for example `0.1.3+3237c1496.std.e3b0c4429`.
- `nightly`: `<base>-nightly.<YYYYMMDD>+<commit>.std.<rev>`, for example `0.1.3-nightly.20261224+3237c1496.std.e3b0c4429`.

`<base>` is spool's channel version (`dist/VERSION`), `<commit>` is the first 9 hex digits of the upstream commit, `<rev>` is the first 9 hex digits of the sha256 of our fork's changes to upstream's library ([`std/FORK.md`](../std/FORK.md#versions)), and the date is the UTC build date. Versions before 0.1.3 have no `.std.<rev>`: they shipped upstream's library. The characters are `[0-9A-Za-z.+-]`. Clients compare versions only for equality, and use `toolchain.upstream-commit` to tell builds apart.

## Manifest grammar

The file is UTF-8 with LF line endings. Every line is one of these, after optional leading spaces or tabs:

| Line | Form |
|---|---|
| blank | only spaces and tabs |
| comment | `#` followed by anything |
| table header | `[` name `]` |
| array-of-tables header | `[[` name `]]` |
| key/value | key, `=`, value |

Spaces and tabs are allowed between tokens and at the end of a line. A table header, an array header or a key/value line may end with a comment: `#` and anything after it, outside a string.

- **Names and keys** are bare: one or more of `A-Z a-z 0-9 _ -`. Dotted keys, quoted keys and dotted table names are not allowed.
- **Values** are one of:
  - **string**: `"` … `"` on one line. Inside, any character except `"`, `\` and control characters (U+0000–U+001F, U+007F). The only escapes are `\"` and `\\`.
  - **integer**: decimal digits, `0` or no leading zero, no sign and no `_`. The value is at most 2^63 − 1, the largest TOML integer.
  - **boolean**: `true` or `false`.
- **Not allowed**, and a parser rejects them: inline tables, arrays, floats, dates and times, multi-line or literal (`'`) strings, other escapes, and a key/value line before the first header.
- **Structure**:
  - A `[name]` table appears at most once.
  - Each `[[name]]` header starts a new element of the array `name`.
  - A key appears at most once in a table or element.
  - A name is used either as a table or as an array of tables, not both.

A parser rejects the whole file on any error and reports the line number.

## Schema

Readers ignore tables, arrays and keys that they don't know, so later schemas can add them. Readers reject a `manifest.schema` they don't know.

| Table | Key | Type | Required | Meaning |
|---|---|---|---|---|
| `[manifest]` | `schema` | integer | yes | `1` for this document. A change that old readers can't safely ignore gets a new number. |
| `[channel]` | `name` | string | yes | `stable` or `nightly`, and the same as the file name. |
| | `date` | string | yes | UTC build date, `YYYY-MM-DD`. |
| `[toolchain]` | `version` | string | yes | The version, as above. |
| | `upstream-repo` | string | yes | The upstream Git repository, `https://github.com/anthropics/rattle`. |
| | `upstream-commit` | string | yes | The full upstream commit, 40 lowercase hex digits. |
| `[[package]]` | `target` | string | yes | Target triple. Schema 1 has only `x86_64-unknown-linux-musl`. |
| | `url` | string | yes | The archive's path, relative to the dist root. |
| | `sha256` | string | yes | The archive's SHA-256, 64 lowercase hex digits. |
| | `size` | integer | yes | The archive's size in bytes. |

There is one `[[package]]` per target, and a target appears at most once. A `url`:
- uses only `A-Z a-z 0-9 . _ + / -`;
- does not start with `/`;
- has no empty segment, and no `.` or `..` segment.

Over `https://`, a client joins it to the root with one `/` and percent-encodes each `+` as `%2B`, because some servers read a bare `+` as a space. Over `file://`, it joins it to the folder.

Example:

```toml
# spool channel manifest. dist/SCHEMA.md describes it.
[manifest]
schema = 1

[channel]
name = "stable"
date = "2026-12-22"

[toolchain]
version = "0.1.0+3237c1496"
upstream-repo = "https://github.com/anthropics/rattle"
upstream-commit = "3237c1496bb7566637d2bacf51c67d8c984d4e56"

[[package]]
target = "x86_64-unknown-linux-musl"
url = "rattle/0.1.0+3237c1496/rattle-0.1.0+3237c1496-x86_64-unknown-linux-musl.tar.zst"
sha256 = "0000000000000000000000000000000000000000000000000000000000000000"
size = 123456789
```

## Installing an archive

1. Read the manifest and find the `[[package]]` for the host's target.
2. Download `url`. Stop if more than `size` bytes arrive, and reject the archive unless it is exactly `size` bytes.
3. Check `sha256` before unpacking anything.
4. Unpack. The archive is a zstd frame (window at most 2^27 bytes, so no `--long` flag is needed to decompress), holding a POSIX tar (GNU format) with one top folder, `rattle-<version>-<target>/`.
5. Refuse any member whose path is absolute or contains `..`, and any member other than a regular file, a folder or a relative symlink that stays inside the top folder.

The archive's layout is described in [README.md](README.md#package-layout). From version 0.1.2 on (`dist/VERSION`), it also has `bin/coil`, coil built for the toolchain that it ships in. That needed no new schema number: the manifest is unchanged, readers ignore files that they don't know, and spool's `coil` proxy says so when a toolchain predates coil.

## Release manifest

`spool-release.toml` at the root says which spool is current. `spool-init.sh` reads it to install spool, and `spool self update` to replace it. Its grammar is the one above. [`crates/spool_core`](../crates/spool_core/README.md) (`release`) reads it, and `spool-init.sh` reads its few keys with awk.

| Table | Key | Type | Required | Meaning |
|---|---|---|---|---|
| `[manifest]` | `schema` | integer | yes | `1` |
| `[release]` | `version` | string | yes | spool's version, as `spool --version` prints it after `spool `: a digit, then `[0-9A-Za-z.+-]`. `spool self update` replaces spool when this differs from its own; versions are compared only for equality. |
| `[[package]]` | `target`, `url`, `sha256`, `size` | | yes | As in the channel manifest, with the same rules. `url` names the binary itself, an executable with no archive around it: `spool/<version>/<target>/spool`. |

- The binary is a static executable (no `INTERP` header, no `NEEDED` libraries), so it runs on any x86-64 Linux whatever its libc.
- `spool.sha256` beside it is in `sha256sum` format, with the file name `spool`.
- Like archives, a version's binary is never replaced. The manifest is replaced atomically, and only after its binary is in place. `spool-init.sh` is replaced atomically, before it.

Example:

```toml
# spool release manifest. dist/SCHEMA.md describes it.
[manifest]
schema = 1

[release]
version = "0.1.0"

[[package]]
target = "x86_64-unknown-linux-musl"
url = "spool/0.1.0/x86_64-unknown-linux-musl/spool"
sha256 = "0000000000000000000000000000000000000000000000000000000000000000"
size = 4993824
```
