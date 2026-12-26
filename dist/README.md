# Rattle toolchain packages

The scripts in this folder turn a bootstrapped upstream checkout into a toolchain package and a channel manifest that spool installs from `SPOOL_DIST_SERVER`. We build every package ourselves, from source, at a known upstream commit. We never use prebuilt binaries from anyone else. Our CI reuses the compiler that [we built and published](#the-compiler-artifact). The library that a package ships is our fork of upstream's, in [`std/`](../std/FORK.md) (see [The library fork](#the-library-fork)).

**Packages are for `rattle`, coil and spool, not for Bazel.** Up to 0.4.0, a package's `share/rattle` was also a Bazel module that a project could name in `local_path_override`. From 0.5.0 on it isn't: the rules, the `BUILD.bazel` files and the proof results in the form that `--define checked=take` read are gone. A project that builds Rattle with Bazel needs [upstream's own module](https://github.com/anthropics/rattle), or stays on a 0.4 toolchain. No script here runs Bazel.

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
| `stable` | the pin in `tools/UPSTREAM_COMMIT` | `0.5.0+3237c1496.std.e3b0c4429` |
| `nightly` | upstream's `HEAD` at build time | `0.5.0-nightly.20261224+3237c1496.std.e3b0c4429` |

`0.5.0` is in [`VERSION`](VERSION), and is what local builds call themselves; a [release](#versions-of-releases) puts its own number in place of the `0`. It went up from 0.1.0 to 0.1.1 when the rename to spool changed the overlay, to 0.1.2 when packages started to ship coil, to 0.1.3 when they started to ship our fork of the library, to 0.2.0 with the first releases on GitHub, to 0.3.0 when packages started to ship the proof results as plain files, to 0.4.0 when they started to ship musl, and to 0.5.0 when they stopped being a Bazel module. `.std.<rev>` names the fork's changes (`std/fork.sh rev`; `e3b0c4429` is the unchanged fork). `build-package.sh` bootstraps a commit that isn't in the store yet through `tools/toolchain.sh`, which for nightly takes 4–6 hours. `SPOOL_DRY_RUN=1 dist/build-package.sh nightly` prints the commit and the version without building anything.

## The shared store

Bootstrapped checkouts live outside the repository, so every worktree shares them: `$SPOOL_STORE/upstream/<commit>/`, where `SPOOL_STORE` defaults to `~/.cache/spool`. `tools/toolchain.sh` clones and bootstraps a commit there under a lock. It marks the result with `<commit>.built` and logs to `<commit>.log`. For the pin, it links `.toolchain/rattle` to that checkout.

## What a toolchain needs at install time

An upstream checkout after the bootstrap is over 10 GB. Most of it is the compiler's sources and build stages, AnTT's mathlib, the x86 model and tests. A user's build needs much less. Here is each part and why it is needed, from reading upstream at 3237c1496 and checking with the smoke test.

| Part | Needed by | Where it comes from |
|---|---|---|
| `bin/rattle` | everything | `rattle/build/rattle` (bootstrap stage 5), or the compiler that `tools/std-compiler.sh` rebuilt when the fork changes the logic |
| `bin/antt` | people who check AnTT files by hand, through spool's `antt` proxy. `rattle` has AnTT linked in, and coil doesn't run this. | `rattle/build/cargo/release/antt`, the static musl build from bootstrap stage 0 of the upstream checkout, even when `bin/rattle` was rebuilt for the fork |
| `bin/coil` | `coil`, the project manager, through spool's `coil` proxy. It ships in the toolchain so that a project's pinned toolchain brings a matching coil, which always builds with the `bin/rattle` beside it. | `crates/coil` in this repository, at O3 and linked statically against musl (`build_static coil`, in `lib.sh`) |
| `bin/rattle-format` | `rattle-format FILE..`, upstream's `tools/format` | [`tools/format.sh`](../tools/format.sh): one `rattle build --unproved -O3` of the formatter's eight crates, in the checkout, over the package's own std. It reads from upstream's BUILD files which crates those are, and fails if one is missing. They are the compiler's (`compiler/`, 210 MB of sources), so we ship the binary, not the sources. |
| `lib/rattle/<crate>.rti`, with `.rtb`, `.rtc`, `.rtg`, `.rto` and `.rts` | `rattle build --unproved`, through `--library-crates core,os,access,heap,global,alloc,std <crate>=lib/rattle/<crate>.rti` | `coil internal-std` ([how](../crates/coil/README.md#the-standard-library)), run by `tools/dev-toolchain.sh` |
| The rest of `lib/rattle/` | `rattle`'s proving steps, which coil runs | the same: see [Proof results](#proof-results) |
| `lib/rattle/musl/`: `crt1.o`, `crti.o`, `crtn.o` and `libc.a` | coil, to link a program that calls C statically (`[profile.release] static`) | the musl target of the Rust that `mise.toml` pins (`lib/rustlib/x86_64-unknown-linux-musl/lib/self-contained/`), musl 1.2.5, which `bin/rattle` is linked with too. Its license is `share/licenses/compiler/rattle/bootstrap/LICENSE-MUSL`. |
| `share/rattle/logic/` | every proving step: the AnTT libraries that every proof imports (`--logic`) | upstream (sources and proofs), except `logic/linux/signatures/`, which is the fork's (`std/`) |
| `share/rattle/antt/` | the same: `std`, `native`, `text`, `collections`, `seplogic` and `reals`, AnTT's own libraries | `lib/` and `port/`, copied from the files that their symlinks reach in upstream's `../antt` |
| `share/rattle/library/` | people: the library's sources, with specs and proofs | our fork, `std/library/`, except each crate's `tests/` folder of test programs |
| `share/rattle/docs/`, `README.md` | people: the language's documentation. It speaks of upstream's Bazel rules, which a package doesn't have. | upstream |
| `share/licenses/`, `LICENSE`, `NOTICE` | redistribution | upstream's, the compiler's (musl, libunwind), AnTT's and its third parties', and those of the model of x86, which the call table comes from; `share/licenses/compiler/` has the notices of all that is linked into `bin/rattle` and `bin/antt`, as upstream's `bootstrap/notices.sh` collects them; `share/licenses/std-fork/` has the fork's `FORK.md`, its LICENSE and NOTICE, and `changes.patch` (`std/fork.sh diff`), the notice of our changes |
| `VERSION` | spool, people | written by `build-package.sh`: the version, channel, target, upstream commit and date, `coil-version`, and the fork's `std=fork`, `std-base`, `std-rev` and `compiler=upstream\|rebuilt` |

What doesn't ship: every file that only Bazel reads (`*.bazel`, `*.bzl`, `bazel/`), `compiler/`, `bootstrap/`, `examples/`, `tests/`, `reference/`, `third_party/` at the top of `rattle/`, `tools/` other than the formatter's binary, the build stages, AnTT's Rust sources and `mathlib/`, and the x86 model.

[`package.filter`](package.filter) is the exact list for `share/rattle/`, as rsync filter rules. `build-package.sh` applies it to the tree that `std/fork.sh tree` makes, upstream's checkout with the fork in it, and adds the rest.

### The library fork

The package's library is ours: [`std/`](../std/FORK.md) vendors upstream's `rattle/library/` and `rattle/logic/linux/signatures/` at the pin, and we add to it there. `build-package.sh`:

1. computes `std/fork.sh rev` for the version;
2. takes `std/` itself for stable. For nightly it runs `std/fork.sh apply`, which applies the fork's patch to `HEAD`'s library with three ways, and stops if that fails. It also stops if that library's crates are built with other options than `std/crates.toml` has (`std/fork.sh check --source`), or if `HEAD`'s Bazel rules, which coil's steps follow, aren't the pin's (`--checkout`);
3. if that library's logic differs from the checkout's (`std/fork.sh logic-changed`), runs `tools/std-compiler.sh`. The compiler has the hashes of the logic built in and proves with no other. That script rebuilds the compiler with upstream's `./bootstrap.sh <compiler>` (about 45 minutes, kept in `$SPOOL_STORE/std/`, never a full bootstrap), and the package takes `bin/rattle` from there. `bin/antt` stays upstream's: AnTT has no logic built in, and the rebuild's own AnTT is built with less optimization. `SPOOL_STD_REBUILD=1` forces the rebuild, and adds `.rebuilt` to the version;
4. makes the tree (`std/fork.sh tree`) in `out/work/<package>/tree`, and copies `share/rattle/` from it;
5. takes `lib/rattle/` from `tools/dev-toolchain.sh`, which proves and compiles the fork's files ([below](#proof-results)).

A change to `library/` alone needs no new compiler. `std/FORK.md` has the findings, the workflow, rebasing and the timings. `make std-test` proves and tests the fork on its own.

### Proof results

A package has the proof results of the logic and the library in `lib/rattle/`, so that a user's build proves only the user's own crates. [`tools/dev-toolchain.sh`](../tools/dev-toolchain.sh) makes them with no Bazel: a first coil runs `rattle`'s own steps, those of upstream's rules ([`crates/coil_plans`](../crates/coil_plans/README.md)). It is the script that makes this repository's development toolchain.

- **stable** takes that toolchain. Its steps are cached in `$SPOOL_STORE/dev/`, each keyed on the SHA-256 of the compiler, of the arguments and of every input ([the engine](../docs/bazel-removal.md#coils-own-engine)). So a package that follows `make test` proves nothing twice, in CI too, whose store starts empty for each release. A local package trusts your own store.
- **`SPOOL_DIST_FRESH=1`** proves everything from nothing instead, in the package's work folder. The archive is the same, byte for byte.
- **nightly**, and a forced rebuild of the compiler, always do so, since they have another compiler or library.

| In `lib/rattle/` | What it is |
|---|---|
| `<crate>.contracts`, `.contracts.below`, `.contracts.layouts`, `.contracts.records` | A std crate's contracts, and what `rattle` looks for beside them |
| `<crate>.theorem` | What a verdict takes of the crate |
| `<crate>.typing` | `passed`: its types were checked. Upstream's rules write no more for a `sliced` crate, and all seven are. |
| `logic/logic.libraries`, `logic/linux_logic.libraries` | A line `NAME<TAB>FOLDER` for each library, in the order of the `--logic` options. Folders are relative to the package. |
| `logic/logic.hashes`, `logic/linux_logic.hashes` | For `--logic-hashes` |
| `logic/checked/`, `logic/checked-linux/` | For `--checked-logic` |
| `logic/call-table/src/` | The sources of `RattleCallTable`, which upstream's bootstrap makes from its model of x86 (`write_call_table` in `bootstrap/steps.sh`) and leaves in the checkout's `build/call-table/`. `HEADERS` beside it has the license headers that the generated files leave out. |
| `harness/` | The programs that run a crate's tests, `plain.rt` and `with_io.rt`, with the module and the proof that they need |
| `SHA256SUMS` | The SHA-256 of every other file in `lib/rattle/`, and of the `bin/rattle` that made them. `sha256sum --check lib/rattle/SHA256SUMS` reads it from the package's folder. |

`verdict` takes the Linux logic, and every other step the ordinary one, as in upstream's rules. The Linux logic is the ordinary one and `RattleLinuxHost`. We ship both, since the library is proved with the ordinary one, as upstream does.

`build-package.sh` computes both hashes files again from the shipped folders, with the `hash_library.sh` of upstream's checkout, and stops if they differ from those that the proofs were made with.

## Package layout

```
rattle-<version>-x86_64-unknown-linux-musl/
  bin/rattle  bin/antt  bin/rattle-format  bin/coil
  lib/rattle/
    {core,os,access,heap,global,alloc,std}.{rti,rtb,rtc,rtg,rto,rts}
    {core,os,access,heap,global,alloc,std}.{contracts,contracts.below,contracts.layouts,contracts.records,theorem,typing}
    logic/ harness/ musl/ SHA256SUMS
  share/rattle/            sources and documentation: logic/ antt/ library/ docs/
  share/licenses/
  VERSION  LICENSE  NOTICE
```

The archive is a reproducible tar: sorted names, owner 0, and the upstream commit's time as every file's mtime. It is compressed with `zstd -19 --long=27`. `VERSION` holds the commit's date, not the build's, so rebuilding a version on another day gives the same contents.

A version names one archive for good, and `publish-local.sh` refuses to replace a published archive with different bytes. When the packaging changes (this folder's scripts or `package.filter`), or coil does (`crates/coil` and the crates it uses), raise [`VERSION`](VERSION) (and the `VERSION` constants of spool and coil, which have to be the same) before you publish to a dist root that has the old one. Releases on GitHub need no such care, since each has a number of its own. A change to the fork changes the version by itself, through `.std.<rev>`.

## Scripts

- **`build-package.sh <stable|nightly>`** resolves the commit and makes sure it is bootstrapped. It then:
  0. prepares the fork: the library to ship, a rebuilt compiler if the fork changes the logic, and the tree to copy from (see [The library fork](#the-library-fork));
  1. makes the library, its proof results and `rattle-format` with `tools/dev-toolchain.sh`, or takes them from the store ([Proof results](#proof-results)), copies them, and checks the copy against its `SHA256SUMS`, and the formatter against the `rattle-format.sha256` beside it;
  2. builds coil in this repository with `build_static`, and checks that its `--version` is `coil <VERSION>` (the constant in `crates/coil/src/main.rt`). It is built with the pinned compiler for every channel, nightly's too: coil is a static program of its own, and it runs the `bin/rattle` of the toolchain that it ships in, whichever compiler built coil itself. The package's `VERSION` file gets `coil-version=`;
  3. stages the other files;
  4. checks that each crate has all of its files, that the logic that ships has the hashes that the proofs were made with, and that `std/` still is what the version says;
  5. checks that no link leaves the package and that no text file names the store or the repository;
  6. writes the archive, its `.sha256` and the manifest to `out/dist/`.

  It writes the times of each step and the sizes to `out/work/<package>/report.txt`.
- **`publish-local.sh <dir | file:///dir>`** copies `out/dist/` into a dist root. It copies archives first and manifests last, each manifest by an atomic rename. It refuses to replace a published archive that differs from the new one. Each manifest also goes to `dist/<date>/channel-rattle-<channel>.toml` and, once, to `rattle/<version>/channel-rattle.toml`, where spool finds pinned toolchains such as `stable-2026-12-22` and `0.1.1+3237c1496` ([SCHEMA.md](SCHEMA.md#dist-root)).
- **`test-package.sh [archive]`** works in a temporary folder, with `SPOOL_STORE` pointing at an empty folder. It:
  1. checks the sha256, unpacks the archive, and checks its links;
  2. builds and runs hello ([`smoke/main.rt`](smoke/main.rt)) with `bin/rattle build --unproved`;
  3. proves, links and runs hello with bare `rattle` steps, with an empty `PATH` and only the package's files. It builds hello's test with both harnesses the same way, and runs it. It then checks that a function which returns 2 is proved to return 2, and refused when its contract says 3;
  4. links a C program with the package's musl;
  5. runs the package's own coil as a user would, with a HOME of its own and no network (`unshare -rn`; where the machine forbids that, it says that it was skipped): `coil new hello`, then `build`, `run`, `test` and `fmt --check`. A file with its indentation spoiled fails `fmt --check`, and `coil fmt` puts it back. A false claim must fail `coil build`;
  6. runs `bin/rattle-format` and `bin/antt`, and checks that `bin/coil --version` is the `coil-version` in the package's `VERSION`.

  Before those, it checks that `VERSION` says `std=fork` with a `std-rev` that the version ends in, and that `share/licenses/std-fork/` has the fork's files, with a `changes.patch` whose sha256 starts with that rev. It also checks `lib/rattle/SHA256SUMS`, and that it lists every file there, and that the package has nothing of a Bazel module.

- **`build_static <name>`**, in `lib.sh`, builds a program of ours as it ships, with `tools/coil.sh build --release -p <name>`: at O3, proved, and linked by `cc` with the pinned Rust's musl, statically (`[profile.release] static = true` in its `Coil.toml`). It refuses one with an `INTERP` header or `NEEDED` libraries, with no verdict, or whose verdict takes other axioms than [`crates/sys/axioms.txt`](../crates/sys/axioms.txt) lists. The coil that builds it is the first one ([how](../docs/bazel-removal.md#how-this-repository-builds-itself)), and never ships itself. `build-spool.sh`, `build-package.sh` and `test-e2e.sh` use it.
- **`build-spool.sh`** builds spool with `build_static`. It refuses a binary whose `--version` isn't `spool <VERSION>`, VERSION being the constant in `crates/spool/src/main.rt`. It then writes `spool/<version>/x86_64-unknown-linux-musl/spool` and `spool.sha256`, `spool-release.toml`, and a copy of `spool-init.sh` to `out/dist/` ([SCHEMA.md](SCHEMA.md#release-manifest)). `publish-local.sh` publishes the binary once, like an archive, then `spool-init.sh`, then the release manifest. It takes seconds after `make build`, since the proofs are the same ones.
- **`spool-init.sh`** is the installer, in POSIX sh. It checks for Linux on x86-64 with AVX2, reads `spool-release.toml` from `SPOOL_DIST_SERVER` (by `cp` for `file://`, curl or wget for `https://`), downloads spool, checks its size and its SHA-256 with `sha256sum`, and runs `spool self install` with its options. Without `-y`, under `curl | sh`, spool asks on `/dev/tty`.
- **`test-init.sh [spool]`** is the end-to-end test (`make e2e`). In a temporary folder, it publishes the binary and a fake toolchain package (its `bin/rattle` answers `--version`, which the real one doesn't have) with `publish-local.sh`, and runs `spool-init.sh -y` with a HOME of its own and nothing else in the environment. It checks the binary, the proxies, the env files and each profile line, and `rattle --version` through the proxy from sh, from `.profile` and from fish. It then checks a second install, `spool self update` (up to date, then to a newer release, which is the same binary with bytes added at its end, since VERSION is compiled in), and `spool self uninstall -y`, which must leave HOME as it was. It installs into empty HOMEs, with and without `--no-modify-path`, and checks that uninstalling leaves them empty. Last, it checks that the installer refuses another processor (through a fake `uname`) and an unknown option, and asks for `-y` with no terminal.

- **`test-e2e.sh`** (`make dist-e2e`) is the whole user flow with a real package. It builds spool, takes a package from the cache or builds one, publishes both to a `file://` root in `out/work/e2e/`, and runs `spool-init.sh -y` with a HOME of its own and nothing else in the environment. Then, through the proxies on PATH: `coil new hello && cd hello && coil build` with no network (`unshare -rn`; where the machine forbids that, it says that the check was skipped), then `coil run`, which must print `Hello, world!`, and `coil test`. It checks that no `bazel` is on the user's PATH (on a machine with Bazel in `/usr/bin`, set `SPOOL_TEST_PATH` to a PATH without it), and that coil left nothing of Bazel in `target/` or `~/.spool`. Last, it installs the same build again under its version name, pins that in hello's `rattle-toolchain.toml`, and checks that `spool which coil` and `spool which rattle`, and the toolchain that coil builds with are the pinned one's, and that `coil +stable` goes back to stable. The package is cached in `$SPOOL_STORE/packages/<key>/`, shared by every worktree; the key is the sha256 of the pin, `VERSION`, the packaging scripts, `package.filter`, the static coil, the compiler and AnTT, musl, every file of `std/`, the scripts that rebuild its compiler and prove it, and the coil that `COIL` names, if it is set. So a change to coil or to the packaging builds a new package (about 4 minutes; it never bootstraps), and anything else reuses it. Each key has a lock: a build holds it alone, and a run that uses the package holds it shared until it has published it. The two newest packages stay; an older one is removed only if its lock is free, and a `<key>.tmp` (a build in progress, or one that failed) is never removed by another run. `SPOOL_E2E_REBUILD=1` builds it anyway. `SPOOL_KEEP=1` keeps the folder, hello's `target/` included. `SPOOL_E2E_PACKAGE=<dir>` tests a package that is built already instead; `release-build.sh` uses it.

- **`test-github.sh [spool]`** (part of `make e2e`) tests publishing to GitHub and installing from it, without GitHub: `publish-github.sh` runs with a fake `gh`, and `spool-init.sh` and spool with a fake `curl`, both over one folder. It covers a failed run and its repetition, a failed listing of the releases, a release that reuses the toolchain and one that changes it, pins, a release that comes out between a manifest and its archive, an older commit that finishes last, and pruning.
- **`stamp-version.sh`, `release-build.sh`, `publish-github.sh`, `test-public.sh`** and `github.sh`, which they share, make the [releases](#releases).

## Releases

Each push to `main` runs [`release.yml`](../.github/workflows/release.yml), which publishes a [release](https://github.com/uxsoft/rattle/releases). [SCHEMA.md](SCHEMA.md#github-releases) has the tags, their files and how spool finds them. The workflow has three jobs:

1. **build** may only read the repository. It fetches [the compiler](#the-compiler-artifact) and runs `make release-build` (`release-build.sh`): `make test` with the proofs checked, `make e2e`, `make dist` and `make dist-test` if the toolchain changed, and `make dist-e2e` with exactly the package that the release will name. No proof result is kept between runs: upstream warns against trusting proofs from a shared cache.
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

On 2026-12-26, from the same compiler and library. Bazel built the 0.4.0 one:

| | 0.4.0 | 0.5.0 |
|---|---|---|
| Archive (`.tar.zst`, zstd -19 --long=27) | 411 MB (411,446,675 bytes) | 342 MB (341,569,887 bytes) |
| Unpacked | 3,633 MB in 13,108 files | 3,318 MB in 12,945 files |
| `share/rattle/build/checked/` | 316 MB | – |
| `lib/rattle/` | 3,092 MB | 3,092 MB |
| … its checked logic, hashes, lists and call table (`logic/`) | 300 MB | 300 MB |
| `bin/rattle` | 107 MB | 107 MB |
| `bin/antt` | 59 MB | 59 MB |
| `bin/coil` | 3 MB | 3 MB |
| `share/rattle/library/` | 28 MB | 28 MB |
| `share/rattle/logic/` | 19 MB | 19 MB |
| `share/rattle/antt/` | 8 MB | 8 MB |
| `share/licenses/` | 5 MB | 5 MB |
| `bin/rattle-format` | under 1 MB | under 1 MB (509,416 bytes) |

What went is the Bazel module, with its second copy of the checked logic. `lib/rattle/` is the same, byte for byte ([the comparison](../docs/bazel-removal.md#packages-without-bazel)). For comparison, the upstream checkout after the bootstrap is over 10 GB. Without any proof results the package would be about 280 MB unpacked, but every user's first proved build would check the logic and the library again.

### Timings

On 2026-12-26 for 0.5.0, except the first two lines, which are of 2026-12-23:

| Step | Time |
|---|---|
| Clone of anthropics/rattle into the store | 57 s |
| Bootstrap (`tools/toolchain.sh`, stages 0–5) | 2 h 43 m: stage 0 (AnTT) 11 m, stage 1 1 h 54 m, stage 2 29 m, stage 3 5 m, stage 4 2 m, stage 5 1.5 m |
| `dist/build-package.sh stable`, once bootstrapped, with the library's steps in the store but no coil built | 4 m 13 s |
| … the library and the formatter, from the store | 19 s |
| … build coil (`build_static`), every crate proved. 4 s when they are already | 1 m 00 s |
| … stage the files, and check the library and the links | 6 s |
| … tar and zstd -19 | 2 m 48 s |
| … with `SPOOL_DIST_FRESH=1`: the logic and the library proved from nothing | 5 m 47 s, 3 m 13 s of it the proofs |
| `dist/publish-local.sh` to a file:// root | 1 s |
| `dist/test-e2e.sh`, building the package first, with its library and coil from the store | 3 m 17 s |
| `dist/test-e2e.sh`, with the package cached | 45 s |
| `dist/test-package.sh` | 24 s |
| … check the sha256, unpack, and check `SHA256SUMS` | 5 s |
| … `rattle build --unproved` hello | under 1 s |
| … hello, its test and the two claims with bare `rattle` steps | 9 s |
| … the package's coil: `new`, `build`, `run`, `test`, `fmt` and a false claim | 10 s |

`build_static`, on 24 cores (2026-12-26), with the development toolchain made: 4 s for spool, then 6 s for coil, of which nearly all is the verdict, since `make build` proved the crates. spool is 1,097,440 bytes and coil 2,196,544. As Bazel linked them, with Rust's musl target, they had 5.1 and 5.7 MB. A change to one crate only proves that crate and those above it again.

The build is reproducible on one machine (2026-12-26): a package from the store's cached steps and two that were proved from nothing are the same archive, byte for byte.
