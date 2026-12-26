# Rattle toolchain packages

The scripts in this folder turn a bootstrapped upstream checkout into a toolchain package and a channel manifest that spool installs from `SPOOL_DIST_SERVER`. We build every package ourselves, from source, at a known upstream commit. We never use prebuilt binaries from anyone else. Our CI reuses the compiler that [we built and published](#the-compiler-artifact). The library that a package ships is our fork of upstream's, in [`std/`](../std/FORK.md) (see [The library fork](#the-library-fork)).

```sh
dist/build-package.sh stable         # or: make dist            -> out/dist/
dist/test-package.sh                 # or: make dist-test       smoke test of the stable package
dist/publish-local.sh ~/rattle-dist  # or: make dist-publish DIR=$HOME/rattle-dist
SPOOL_DIST_SERVER=file://$HOME/rattle-dist spool toolchain install stable

dist/build-spool.sh                  # or: make dist-spool      spool itself and spool-init.sh -> out/dist/
dist/test-init.sh                    # or: make e2e             (builds first) the installer, end to end
dist/test-github.sh                  #     (part of make e2e)   publishing to GitHub and installing from it, both faked
dist/test-e2e.sh                     # or: make dist-e2e        spool-init.sh, then coil new, run and test, with a real package
SPOOL_DIST_SERVER=file://$HOME/rattle-dist sh ~/rattle-dist/spool-init.sh
```

[SCHEMA.md](SCHEMA.md) specifies the dist root and the manifest.

## Channels

| Channel | Upstream commit | Version |
|---|---|---|
| `stable` | the pin in `tools/UPSTREAM_COMMIT` | `0.4.0+3237c1496.std.e3b0c4429` |
| `nightly` | upstream's `HEAD` at build time | `0.4.0-nightly.20261224+3237c1496.std.e3b0c4429` |

`0.4.0` is in [`VERSION`](VERSION), and is what local builds call themselves; a [release](#versions-of-releases) puts its own number in place of the `0`. It went up from 0.1.0 to 0.1.1 when the rename to spool changed the overlay, to 0.1.2 when packages started to ship coil, to 0.1.3 when they started to ship our fork of the library, to 0.2.0 with the first releases on GitHub, to 0.3.0 when packages started to ship the proof results as plain files, and to 0.4.0 when they started to ship musl. `.std.<rev>` names the fork's changes (`std/fork.sh rev`; `e3b0c4429` is the unchanged fork). `build-package.sh` bootstraps a commit that isn't in the store yet through `tools/toolchain.sh`, which for nightly takes 4–6 hours. `SPOOL_DRY_RUN=1 dist/build-package.sh nightly` prints the commit and the version without building anything.

## The shared store

Bootstrapped checkouts live outside the repository, so every worktree shares them: `$SPOOL_STORE/upstream/<commit>/`, where `SPOOL_STORE` defaults to `~/.cache/spool`. `tools/toolchain.sh` clones and bootstraps a commit there under a lock. It marks the result with `<commit>.built` and logs to `<commit>.log`. For the pin, it links `.toolchain/rattle` to that checkout.

## What a toolchain needs at install time

An upstream checkout after the bootstrap is over 10 GB. Most of it is the compiler's sources and build stages, AnTT's mathlib, the x86 model and tests. A user's build needs much less. Here is each part and why it is needed, from reading upstream at 3237c1496 and checking with the smoke test.

| Part | Needed by | Where it comes from |
|---|---|---|
| `bin/rattle` | everything: `rattle build`, and Bazel's `//:bootstrapped` → `//bazel:rattle` | `rattle/build/rattle` (bootstrap stage 5), or the compiler that `tools/std-compiler.sh` rebuilt when the fork changes the logic |
| `bin/antt` | Bazel's proof steps (`antt.bzl` runs `@antt_src//:antt`) | `rattle/build/cargo/release/antt`, the static musl build from bootstrap stage 0 of the upstream checkout, even when `bin/rattle` was rebuilt for the fork |
| `bin/coil` | `coil`, the project manager, through spool's `coil` proxy. It ships in the toolchain so that a project's pinned toolchain brings a matching coil, which always builds with the `bin/rattle` beside it. | `//crates/coil:coil_release` from this repository, at O3 and linked statically against musl (`build_static` in `lib.sh`) |
| `bin/rattle-format` | `rattle-format FILE..`, upstream's `tools/format` | `bazel build //tools/format/cli:rattle_format` in the checkout. The crate depends on the compiler's crates (`//compiler/...`, 210 MB of sources), so we ship the binary, not the sources. |
| `lib/rattle/<crate>.rti`, with `.rtb`, `.rtc`, `.rtg`, `.rto` and `.rts` | `rattle build --unproved`, through `--library-crates core,os,access,heap,global,alloc,std <crate>=lib/rattle/<crate>.rti` | the `code` output group of `@rattle//library/<crate>`. All of the group ships beside the `.rti`, since we haven't established which of these files `rattle build` reads. |
| The rest of `lib/rattle/` | `rattle`'s proving steps without Bazel | the recorded proof results, and what Bazel generates for the logic: see [Plain proof results](#plain-proof-results) |
| `lib/rattle/musl/`: `crt1.o`, `crti.o`, `crtn.o` and `libc.a` | coil, to link a program that calls C statically (`[profile.release] static`) | the musl target of the Rust that `mise.toml` pins (`lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/`), musl 1.2.5, which `bin/rattle` is linked with too. Its license is `share/licenses/compiler/rattle/bootstrap/LICENSE-MUSL`. |
| `share/rattle/{MODULE,REPO,BUILD}.bazel`, `.bazelversion` | `bazel_dep(name = "rattle")` with `local_path_override` | upstream, unmodified |
| `share/rattle/bazel/` | `@rattle//bazel:rules.bzl` and the logic targets it uses | upstream, unmodified except `antt_src.bzl` and `checked.sh` (see below) |
| `share/rattle/logic/` | `//bazel:logic` and `linux_logic`: the AnTT libraries that every proof imports | upstream (sources and proofs), except `logic/linux/signatures/`, which is the fork's (`std/`) |
| `share/rattle/antt/` | `//antt:std`, `native`, `text`, `collections`, `seplogic` and `reals`, AnTT's own libraries | upstream's `antt/BUILD.bazel`, with `lib/` and `port/` copied from the files their symlinks reach in `../antt` |
| `share/rattle/library/` | `@rattle//library/std` and the other crates, with specs and proofs | our fork, `std/library/`, except each crate's `tests/` folder of test programs, which loads `//tests` |
| `share/rattle/compiler/backend/refinement/model/source/` | `MODULE.bazel` loads `x86_model.bzl` from here when Bazel reads the module | upstream (5 small files). `@x86_model` itself is fetched only by the compiler's own proofs. |
| `share/x86-model/` | `@call_table`, which `//logic/linux/table` needs, copies the files that `logic/linux/table/model.lock` lists from `x86-model/` beside the module root | only those 20 files |
| `share/rattle/build/checked/*.tar` | `--define checked=take`: the logic's and the library's proof results | recorded by `build-package.sh`; the large ones are links to `lib/rattle/` (see below) |
| `share/licenses/`, `LICENSE`, `NOTICE` | redistribution | upstream's, the compiler's (musl, libunwind), AnTT's and its third parties', and the model's; `share/licenses/compiler/` has the notices of all that is linked into `bin/rattle` and `bin/antt`, as upstream's `bootstrap/notices.sh` collects them; `share/licenses/std-fork/` has the fork's `FORK.md`, its LICENSE and NOTICE, and `changes.patch` (`std/fork.sh diff`), the notice of our changes |
| `VERSION` | spool, people | written by `build-package.sh`: the version, channel, target, upstream commit and date, `coil-version`, and the fork's `std=fork`, `std-base`, `std-rev` and `compiler=upstream\|rebuilt` |

What doesn't ship: `compiler/` (except the 5 files above), `bootstrap/`, `examples/`, `tests/`, `reference/`, `third_party/` at the top of `rattle/`, `tools/` other than the formatter's binary, the build stages, AnTT's Rust sources and `mathlib/`, and the rest of the x86 model. `rattle/docs/` ships (200 KB) because it is the language's documentation.

[`package.filter`](package.filter) is the exact list for `share/rattle/`, as rsync filter rules. `build-package.sh` applies it to the tree that `std/fork.sh tree` makes, upstream's checkout with the fork in it, and adds the rest.

### The library fork

The package's library is ours: [`std/`](../std/FORK.md) vendors upstream's `rattle/library/` and `rattle/logic/linux/signatures/` at the pin, and we add to it there. `build-package.sh`:

1. computes `std/fork.sh rev` for the version;
2. takes `std/` itself for stable. For nightly it runs `std/fork.sh apply`, which applies the fork's patch to `HEAD`'s library with three ways, and stops if that fails;
3. if that library's logic differs from the checkout's (`std/fork.sh logic-changed`), runs `tools/std-compiler.sh`. The compiler has the hashes of the logic built in and proves with no other. That script rebuilds the compiler with upstream's `./bootstrap.sh <compiler>` (about 45 minutes, kept in `$SPOOL_STORE/std/`, never a full bootstrap), and the package takes `bin/rattle` from there. `bin/antt` stays upstream's: AnTT has no logic built in, and the rebuild's own AnTT is built with less optimization. `SPOOL_STD_REBUILD=1` forces the rebuild, and adds `.rebuilt` to the version;
4. makes the tree (`std/fork.sh tree`) in `out/work/<package>/tree`, and copies `share/rattle/` from it;
5. records the proof results and builds `lib/rattle/` from the fork's files.

A change to `library/` alone needs no new compiler. `std/FORK.md` has the findings, the workflow, rebasing and the timings. `make std-test` proves and tests the fork on its own.

### The AnTT overlay

Upstream's `bazel/antt_src.bzl` makes `@antt_src` by building AnTT's crates with rules_rust. That downloads a Rust nightly and crates.io crates on a user's first build, and takes several minutes. The package replaces that one file with [`overlay/antt_src.bzl`](overlay/antt_src.bzl). The replacement makes `@antt_src//:antt` a copy of `<package>/bin/antt`, the AnTT that bootstrapped the compiler. The only other file of the module that isn't upstream's, byte for byte, is `bazel/checked.sh` ([below](#plain-proof-results)). Only the compiler's own crates use `@antt_src`'s other targets, and they don't ship.

### Proof results (`--define checked=take`)

Upstream's `bazel/checked.bzl` supports taking proof results from a release instead of checking them on every machine. These cover the logic (`//bazel:checked_logic`, `checked_linux_logic`) and each library crate and its `.tests`.

`build-package.sh` records them with `--define checked=record`. It builds against the staged module, through another root, prebuilt AnTT included, exactly as a user's build sees it. It then ships them in `share/rattle/build/checked/`. `checked.sh` keys each result on the compiler's sha256, the step's arguments and the sha256 of each input. It rewrites repository names out of the paths, so results recorded in one root are found in another. A result is used only if all of those match.

A project that uses a package puts `build --define checked=take` in its `.bazelrc`. Its own crates are still proved in full. To trust nothing we recorded, build with `--define checked=off`, which checks the logic and the library again (the first build takes much longer).

### Plain proof results

From 0.3.0, a package also has the proof results as plain files in `lib/rattle/`, for a build that runs `rattle`'s steps without Bazel, as coil does ([`docs/bazel-removal.md`](../docs/bazel-removal.md)). coil uses only these. The Bazel module in `share/rattle` is for projects that build with Bazel themselves, until ticket 24 removes it. They are the bytes that Bazel recorded.

| In `lib/rattle/` | What it is |
|---|---|
| `<crate>.contracts`, `.contracts.below`, `.contracts.layouts`, `.contracts.records` | A std crate's contracts, and what `rattle` looks for beside them |
| `<crate>.theorem` | What a verdict takes of the crate |
| `<crate>.typing` | `passed`: its types were checked. Upstream's rules write no more for a `sliced` crate, and all seven are. |
| `logic/logic.libraries`, `logic/linux_logic.libraries` | A line `NAME<TAB>FOLDER` for each library, in the order of the `--logic` options. Folders are relative to the package. |
| `logic/logic.hashes`, `logic/linux_logic.hashes` | For `--logic-hashes` |
| `logic/checked/`, `logic/checked-linux/` | For `--checked-logic` |
| `logic/call-table/src/` | The sources of `RattleCallTable`, which Bazel generates from `share/x86-model/`. `HEADERS` beside it has the license headers that the generated files leave out. |
| `harness/` | The programs that run a crate's tests, `plain.rt` and `with_io.rt`, with the module and the proof that they need |
| `SHA256SUMS` | The SHA-256 of every other file in `lib/rattle/`, and of the `bin/rattle` that made them. `sha256sum --check lib/rattle/SHA256SUMS` reads it from the package's folder. |

`verdict` takes the Linux logic, and every other step the ordinary one, as in upstream's rules. The Linux logic is the ordinary one and `RattleLinuxHost`. We ship both: the library was proved with the ordinary one, and proving it with the other gives contracts with other bytes, which the entries below couldn't share.

`build-package.sh` computes both hashes files again from the shipped folders, with upstream's `hash_library.sh`, and stops if they differ from those that the proofs were made with.

**Shared entries.** So that a package needn't hold 2.8 GB twice, the entries in `share/rattle/build/checked/` of the seven crates' contracts and theorems are small. Each has its key and a list of its results: a SHA-256, a link beside the entry, and the result's name. The link, such as `core.theorem.tar`, leads to the plain file, and its name ends in `.tar` so that upstream's `glob` gives it to Bazel as an input. Our [`overlay/checked.sh`](overlay/checked.sh), upstream's script with this one addition, copies the file and checks the copy's SHA-256 before a build uses it. `build-package.sh` installs it only over the version of upstream's script that it was made from. If the pin's has changed, the build stops, and the overlay has to be made again. A nightly then keeps upstream's script and whole entries, and is about 2.8 GB larger. The checked logic is still there twice (about 320 MB), since an entry can't share a folder.

## Package layout

```
rattle-<version>-x86_64-unknown-linux-musl/
  bin/rattle  bin/antt  bin/rattle-format  bin/coil
  lib/rattle/
    {core,os,access,heap,global,alloc,std}.{rti,rtb,rtc,rtg,rto,rts}
    {core,os,access,heap,global,alloc,std}.{contracts,contracts.below,contracts.layouts,contracts.records,theorem,typing}
    logic/ harness/ musl/ SHA256SUMS
  share/rattle/            the Bazel module root
    MODULE.bazel REPO.bazel BUILD.bazel .bazelversion
    build/rattle -> ../../../bin/rattle
    build/checked/*.tar    some are links to lib/rattle/
    bazel/ logic/ antt/ library/ compiler/backend/refinement/model/source/ docs/
  share/x86-model/
  share/licenses/
  VERSION  LICENSE  NOTICE
```

A project uses it like this:

```starlark
# MODULE.bazel
bazel_dep(name = "rattle")
local_path_override(module_name = "rattle", path = "/path/to/rattle-<version>-x86_64-unknown-linux-musl/share/rattle")
```

```
# .bazelrc
build --define checked=take
```

The project doesn't need to register a Rust toolchain. Bazel still fetches the modules that `rattle` depends on (rules_cc, rules_rust, bazel_skylib, platforms, rules_shell) from the Bazel Central Registry, but no Rust compiler. [`templates/consumer/`](templates/consumer) is a complete example.

The archive is a reproducible tar: sorted names, owner 0, and the upstream commit's time as every file's mtime. It is compressed with `zstd -19 --long=27`. `VERSION` holds the commit's date, not the build's, so rebuilding a version on another day gives the same contents.

A version names one archive for good, and `publish-local.sh` refuses to replace a published archive with different bytes. When the packaging changes (this folder's scripts, `package.filter` or the overlay), or coil does (`crates/coil` and the crates it uses), raise [`VERSION`](VERSION) (and the `VERSION` constants of spool and coil, which have to be the same) before you publish to a dist root that has the old one. Releases on GitHub need no such care, since each has a number of its own. A change to the fork changes the version by itself, through `.std.<rev>`.

## Scripts

- **`build-package.sh <stable|nightly>`** resolves the commit and makes sure it is bootstrapped. It then:
  0. prepares the fork: the library to ship, a rebuilt compiler if the fork changes the logic, and the tree to copy from (see [The library fork](#the-library-fork));
  1. builds `rattle-format` in the checkout (`--symlink_prefix=/`, so upstream's tree gets no `bazel-*` links);
  2. builds coil, `//crates/coil:coil_release`, in this repository with `build_static`, and checks that its `--version` is `coil <VERSION>` (the constant in `crates/coil/src/main.rt`). It is built with the pinned compiler for every channel, nightly's too: coil is a static program of its own, and it runs the `bin/rattle` of the toolchain that it ships in, whichever compiler built coil itself. The package's `VERSION` file gets `coil-version=`;
  3. stages the files;
  4. records the proof results and builds the library's code in `out/work/<package>/record`;
  5. unpacks those results into `lib/rattle/`, adds what else a build without Bazel needs, checks the logic's hashes, and makes the shared entries ([Plain proof results](#plain-proof-results));
  6. checks that no link leaves the package and that no text file names the store or the repository;
  7. writes the archive, its `.sha256` and the manifest to `out/dist/`.

  It writes the times of each step and the sizes to `out/work/<package>/report.txt`.
- **`publish-local.sh <dir | file:///dir>`** copies `out/dist/` into a dist root. It copies archives first and manifests last, each manifest by an atomic rename. It refuses to replace a published archive that differs from the new one. Each manifest also goes to `dist/<date>/channel-rattle-<channel>.toml` and, once, to `rattle/<version>/channel-rattle.toml`, where spool finds pinned toolchains such as `stable-2026-12-22` and `0.1.1+3237c1496` ([SCHEMA.md](SCHEMA.md#dist-root)).
- **`test-package.sh [archive]`** works in a temporary folder, with `SPOOL_STORE` pointing at an empty folder. It:
  1. checks the sha256, unpacks the archive, and checks its links;
  2. builds and runs hello with `bin/rattle build --unproved`;
  3. proves, links and runs hello with bare `rattle` steps, with no Bazel, an empty `PATH` and only the package's files. It builds and runs hello's test with both harnesses the same way. It then checks that a function which returns 2 is proved to return 2, and refused when its contract says 3;
  4. checks that the package's `checked.sh` takes a shared result and refuses a damaged one, and that the package shares its large results. If a nightly kept upstream's `checked.sh`, it checks instead that every entry is whole;
  5. builds hello as a proved Bazel crate against `share/rattle`, runs it, and runs its `rattle_test`;
  6. checks that `@rattle` resolved to the package;
  7. runs `bin/rattle-format` and `bin/antt`, and checks that `bin/coil --version` is the `coil-version` in the package's `VERSION`.

  Before those, it checks that `VERSION` says `std=fork` with a `std-rev` that the version ends in, and that `share/licenses/std-fork/` has the fork's files, with a `changes.patch` whose sha256 starts with that rev. It also checks `lib/rattle/SHA256SUMS`, and that it lists every file there.

- **`build_static <label>`**, in `lib.sh`, builds a binary at O3 for the platform `//dist:linux_musl`, in the output base `out/work/release/bazel`, which spool's and coil's release builds share (it removes `out/work/spool/`, where `build-spool.sh` built before, if a checkout still has it), and refuses one with an `INTERP` header or `NEEDED` libraries, with no verdict, or whose verdict takes other axioms than [`crates/sys/axioms.txt`](../crates/sys/axioms.txt) lists. `build-spool.sh`, `build-package.sh` and `test-e2e.sh` use it.
- **`build-spool.sh`** builds `//crates/spool:spool_release`, spool at O3, for the platform `//dist:linux_musl`, with `build_static`. That platform has a `musl` constraint that only the musl Rust toolchain registered in `MODULE.bazel` matches, so rules_rust links the image against musl, statically. It refuses a binary that has an `INTERP` header or `NEEDED` libraries, or whose `--version` isn't `spool <VERSION>`, VERSION being the constant in `crates/spool/src/main.rt`. It then writes `spool/<version>/x86_64-unknown-linux-musl/spool` and `spool.sha256`, `spool-release.toml`, and a copy of `spool-init.sh` to `out/dist/` ([SCHEMA.md](SCHEMA.md#release-manifest)). `publish-local.sh` publishes the binary once, like an archive, then `spool-init.sh`, then the release manifest. The first build takes a few minutes, since the musl platform builds antt and the crates again; later ones about a minute.
- **`spool-init.sh`** is the installer, in POSIX sh. It checks for Linux on x86-64 with AVX2, reads `spool-release.toml` from `SPOOL_DIST_SERVER` (by `cp` for `file://`, curl or wget for `https://`), downloads spool, checks its size and its SHA-256 with `sha256sum`, and runs `spool self install` with its options. Without `-y`, under `curl | sh`, spool asks on `/dev/tty`.
- **`test-init.sh [spool]`** is the end-to-end test (`make e2e`). In a temporary folder, it publishes the binary and a fake toolchain package (its `bin/rattle` answers `--version`, which the real one doesn't have) with `publish-local.sh`, and runs `spool-init.sh -y` with a HOME of its own and nothing else in the environment. It checks the binary, the proxies, the env files and each profile line, and `rattle --version` through the proxy from sh, from `.profile` and from fish. It then checks a second install, `spool self update` (up to date, then to a newer release, which is the same binary with bytes added at its end, since VERSION is compiled in), and `spool self uninstall -y`, which must leave HOME as it was. It installs into empty HOMEs, with and without `--no-modify-path`, and checks that uninstalling leaves them empty. Last, it checks that the installer refuses another processor (through a fake `uname`) and an unknown option, and asks for `-y` with no terminal.

- **`test-e2e.sh`** (`make dist-e2e`) is the whole user flow with a real package. It builds spool, takes a package from the cache or builds one, publishes both to a `file://` root in `out/work/e2e/`, and runs `spool-init.sh -y` with a HOME of its own and nothing else in the environment. Then, through the proxies on PATH: `coil new hello && cd hello && coil build` with no network (`unshare -rn`; where the machine forbids that, it says that the check was skipped), then `coil run`, which must print `Hello, world!`, and `coil test`. It checks that no `bazel` is on the user's PATH (on a machine with Bazel in `/usr/bin`, set `SPOOL_TEST_PATH` to a PATH without it), and that coil left nothing of Bazel in `target/` or `~/.spool`. Last, it installs the same build again under its version name, pins that in hello's `rattle-toolchain.toml`, and checks that `spool which coil` and `spool which rattle`, and the toolchain that coil builds with are the pinned one's, and that `coil +stable` goes back to stable. The package is cached in `$SPOOL_STORE/packages/<key>/`, shared by every worktree; the key is the sha256 of the pin, `VERSION`, the packaging scripts, `package.filter`, the overlay, the record template, the static coil, the compiler and AnTT, every file of `std/` and the scripts that rebuild its compiler. So a change to coil or to the packaging builds a new package (about 6.5 minutes; it never bootstraps), and anything else reuses it. Each key has a lock: a build holds it alone, and a run that uses the package holds it shared until it has published it. The two newest packages stay; an older one is removed only if its lock is free, and a `<key>.tmp` (a build in progress, or one that failed) is never removed by another run. `SPOOL_E2E_REBUILD=1` builds it anyway. `SPOOL_KEEP=1` keeps the folder, hello's `target/` included. `SPOOL_E2E_PACKAGE=<dir>` tests a package that is built already instead; `release-build.sh` uses it.

- **`test-github.sh [spool]`** (part of `make e2e`) tests publishing to GitHub and installing from it, without GitHub: `publish-github.sh` runs with a fake `gh`, and `spool-init.sh` and spool with a fake `curl`, both over one folder. It covers a failed run and its repetition, a failed listing of the releases, a release that reuses the toolchain and one that changes it, pins, a release that comes out between a manifest and its archive, an older commit that finishes last, and pruning.
- **`stamp-version.sh`, `release-build.sh`, `publish-github.sh`, `test-public.sh`** and `github.sh`, which they share, make the [releases](#releases).

## Releases

Each push to `main` runs [`release.yml`](../.github/workflows/release.yml), which publishes a [release](https://github.com/uxsoft/rattle/releases). [SCHEMA.md](SCHEMA.md#github-releases) has the tags, their files and how spool finds them. The workflow has three jobs:

1. **build** may only read the repository. It fetches [the compiler](#the-compiler-artifact) and runs `make release-build` (`release-build.sh`): `make test` with the proofs checked, `make e2e`, `make dist` and `make dist-test` if the toolchain changed, and `make dist-e2e` with exactly the package that the release will name. No Bazel cache is kept between runs: upstream warns against trusting proofs from a shared one.
2. **publish** may write the repository's contents, and runs only `publish-github.sh`. It uploads everything to drafts, publishes the toolchain, its date and then spool's release, and marks that as the latest in the last step. Until then everyone gets the release before, and a run that fails can be run again.
3. **verify** runs `test-public.sh` on a clean machine: the public install command, `coil new hello`, `coil run`, `spool update` and `spool self update`.

Pushes that overlap take turns, and each gets a release. If an older commit still finishes last, its release is published but isn't made the latest.

### Versions of releases

A release is `MAJOR.MINOR.N`. `MAJOR.MINOR` is from [`VERSION`](VERSION), and `N` is the number of commits on `main`'s first-parent line (`stamp-version.sh number`). So it goes up with each push, needs no commit back to `main`, and is the same when a run is repeated. It relies on `main` never being force-pushed. To raise `MAJOR.MINOR`, change `VERSION` and the `VERSION` constants in `crates/spool/src/main.rt` and `crates/coil/src/main.rt` together, and leave their last number `0`.

`stamp-version.sh stamp` writes the version into those three files before the tests, so what is tested is what ships. `spool --version` is the release's version. The toolchain's version, `0.3.N+<commit>.std.<rev>`, and its `coil --version` have the N of the release that built it.

### A toolchain that didn't change

`release-build.sh` computes `package_key` (`lib.sh`), a hash of all that goes into the package, before it stamps the version. If the latest release's manifest has the same key in `[build]`, the new release names that toolchain again, so `spool update` has nothing to download. A push that changes neither coil, `std/`, the packaging nor the compiler therefore only gives `spool self update` something new.

### What is kept

- Every toolchain and every date, so that pins never stop working, and every compiler.
- The newest 30 `v` releases. `publish-github.sh` deletes older ones with their tags, since no pin reads them.

### Trying the workflow, and undoing a release

- A push to a branch below `ci-test/` does the same, but stops with drafts that only the repository's writers see. Delete them afterwards; a later run for the same number would do it too. `make release-build` runs the first job's work locally, and `dist/publish-github.sh --dry-run` prints what publishing would do.
- If **verify** fails, the release is out already. `gh release edit v0.3.<N-1> --latest` makes the one before the latest again, for new installs and for both update commands.

### The compiler artifact

CI doesn't bootstrap the compiler: a standard hosted runner has 4 cores, 16 GB of memory and 6 hours, and upstream asks for 12 cores, 32 GiB and up to 6 hours. It uses the one that [`tools/compiler-artifact.sh`](../tools/compiler-artifact.sh) packed on a machine of ours and published as a prerelease, `compiler-<key>`.

- **The key** (`tools/compiler-artifact.sh key`) has the first 9 digits of the upstream commit, those of the logic's hash if the fork changes the logic (`std/fork.sh logic-changed`), and a recipe number, which is raised by hand when the archive's layout or the way the compiler is built changes on purpose.
- **The archive** has `rattle`, `antt`, the generated call table, the compiler rebuilt for the fork's logic if there is one, `BUILD-INFO` with their SHA-256, and the licenses and notices. Everything else in a bootstrapped checkout is either upstream's sources, which `fetch` clones from upstream, or stages that nothing reads.
- **`make compiler-fetch`** checks the archive's SHA-256 and `BUILD-INFO`, and puts it in the store as if it had been bootstrapped there. The SHA-256 is published beside the archive, so it protects against damage, not against someone who can write to this repository.

**When the key changes** (a new pin in `tools/UPSTREAM_COMMIT`, or a change of `std/logic/`), the release workflow stops and says that the compiler is missing. On the machine that builds it, with the commit checked out:

```sh
make compiler-upload   # builds it if the store doesn't have it, publishes it, and starts the release on main
```

It needs `gh`, logged in with write access. It is safe to run it before the push, which then finds the compiler, and to run it again: with the compiler published, it only starts the release. A self-hosted runner could run the same command later. The repository is public, so such a runner must never run pull requests from forks.

## Sizes and timings

Measured on the dev machine: 24 cores, 30 GiB of memory, NVMe, with `SPOOL_JOBS` and `JOBS` at their defaults.

### Package

Before and after the plain proof results, with the same compiler and library, on 2026-12-25:

| | 0.2.0 | 0.3.0 |
|---|---|---|
| Archive (`.tar.zst`, zstd -19 --long=27) | 347 MB (347,317,442 bytes) | 411 MB (411,109,821 bytes) |
| Unpacked | 3,330 MB in 6,777 files | 3,630 MB in 13,104 files |
| `share/rattle/build/checked/` | 3,036 MB | 316 MB |
| `lib/rattle/` | 65 MB | 3,086 MB |
| … its checked logic, hashes, lists and call table (`logic/`) | – | 300 MB |
| `bin/rattle` | 107 MB | 107 MB |
| `bin/antt` | 59 MB | 59 MB |
| `bin/coil` | 6 MB | 6 MB |
| `share/rattle/library/` | 28 MB | 28 MB |
| `share/rattle/logic/` | 19 MB | 19 MB |
| `share/rattle/antt/` | 8 MB | 8 MB |
| `share/licenses/` | 5 MB | 5 MB |
| `bin/rattle-format`, `share/rattle/bazel/`, `share/x86-model/` | under 1 MB each | under 1 MB each |

All that grew is the checked logic, which ships as folders for `rattle` and as entries for Bazel, until the Bazel module goes. Holding the library's results twice too would add about 2.8 GB. For comparison, the upstream checkout after the bootstrap is over 10 GB. Without any proof results the package would be about 280 MB unpacked, but every user's first proved build would check the logic and the library again.

### Timings

On 2026-12-23 for `0.1.0+3237c1496`, except where a line says otherwise:

| Step | Time |
|---|---|
| Clone of anthropics/rattle into the store | 57 s |
| Bootstrap (`tools/toolchain.sh`, stages 0–5) | 2 h 43 m: stage 0 (AnTT) 11 m, stage 1 1 h 54 m, stage 2 29 m, stage 3 5 m, stage 4 2 m, stage 5 1.5 m |
| `dist/build-package.sh stable`, once bootstrapped | 6 m 27 s |
| … build `rattle-format` (cached in the store after the first run) | 4 s |
| … stage the files | 3 s |
| … record the proof results and build std's code | 3 m 39 s |
| … tar and zstd -19 | 2 m 41 s |
| … unpack the plain proof results, check the logic's hashes and make the shared entries (2026-12-25, 0.3.0) | 15 s |
| `dist/publish-local.sh` to a file:// root | 1 s |
| … build coil (`build_static`, cached after the first run) | see the table below |
| `dist/test-e2e.sh` with the package cached (2026-12-24, 0.1.2) | 1 m 17 s: install 7 s, `coil new`, `run` and `test` 48 s, the pinned toolchain 16 s |
| `dist/test-e2e.sh` building the package first | about 8 min, 6 m 40 s of it `build-package.sh` |
| `dist/test-package.sh` | 26 s |
| … check the sha256 and unpack | 3 s |
| … `rattle build --unproved` hello | under 1 s |
| … proved Bazel build of hello, taking the package's proof results | 16 s |
| … hello's `rattle_test` | 5 s |
| … hello, its test and the two claims with bare `rattle` steps (2026-12-25, 0.3.0) | 13 s |
| … check the sha256, unpack, and check `SHA256SUMS` (2026-12-25, 0.3.0) | 8 s |

`build_static` with the proofs, on 24 cores (2026-12-25). Both programs share an output base, `out/work/release/bazel`, so the first one also proves the library and our crates for musl, once:

| Binary | Before, unproved | With a verdict | Size |
|---|---|---|---|
| `spool_release`, first | 154 s, with a build of the compiler's tools and std | those 154 s and 217 s more | 5,121,200 → 5,142,608 bytes |
| `coil_release`, after it | not measured on its own | 29 s | 5,667,824 → 5,693,488 bytes |

So a release takes about 4 minutes more on such a machine, and longer on CI's, which has fewer cores. A change to one crate only proves that crate and those above it again.

A second `build-package.sh stable` (6 m 17 s) wrote a byte-identical archive (sha256 `f3d54c80…cbd2`), so the build is reproducible on one machine.

The proved build was also checked against a crate with an unanswered goal (`2 + 2` in a test): it takes the library's results ("Taking the theorem of @rattle//library/core:core") and fails on the crate's own goal, so the crate's proofs are checked.
