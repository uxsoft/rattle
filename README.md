# spool

A toolchain manager, in the spirit of rustup, for Anthropic's [Rattle](https://github.com/anthropics/rattle) language. It will later grow a project manager, `coil`, in the spirit of Cargo. Rattle is a research preview: a Rust-like, dependently typed, verified language for x86-64 Linux.

**All of spool is written in Rattle.** Only packaging and install scripts are shell.

## Status

Scaffolding. `spool` prints its version, and the build and test setup is in place for the crates that come next.

spool used to be called rattleup. The environment variables are now `SPOOL_*`. The old `RATTLEUP_*` names are not read, and the scripts stop if one is set, naming its replacement. The shared store moved from `~/.cache/rattleup` to `~/.cache/spool`. Unless `SPOOL_STORE` is set, `make toolchain` moves an existing store, or a link to one, there once and leaves a link to it at the old path. So nothing has to be bootstrapped again, and checkouts still on the old scripts keep working. It won't move the store while another run holds one of its locks. If `~/.cache/spool` already exists without the pinned compiler that the old store has, it stops and says what to do.

[`crates/sys`](crates/sys/README.md) gives the crates what Rattle's std lacks: starting and waiting for processes, and `exec`. It calls libc, so it isn't proved.

[`crates/toml`](crates/toml/README.md) reads and writes the TOML of the channel manifest, the settings and coil's files. It is proved never to panic, whatever its input.

[`crates/sha256`](crates/sha256/README.md) hashes files to check toolchain packages against the manifest. It is proved total, and proved to compute SHA-256 as FIPS 180-4 states it.

## Requirements

- x86-64 Linux, on a processor with AVX2
- About 32 GiB of memory for the bootstrap (16 GiB afterwards). See [Parallelism](#parallelism) for smaller machines.
- About 20 GB of disk for the shared store (`~/.cache/spool`) and Bazel's cache, and network access
- gcc, git, GNU make, bash 4.4 or later
- [rustup](https://rustup.rs) and [mise](https://mise.jdx.dev). mise installs the rest: the Rust nightly that upstream pins (`nightly-2026-08-15` with the `x86_64-unknown-linux-musl` target) and Bazelisk, as `bazel`.

We build the Rattle compiler from source at a pinned upstream commit. No prebuilt binaries are used.

## Quick start

```sh
make toolchain   # once: mise tools, clone upstream, bootstrap the compiler (4-6 hours)
make run         # bazel run //crates/spool  ->  spool 0.1.0
make test        # bazel test //...  (proves every crate, then runs its #[test]s)
make build       # bazel build //...
make fmt         # upstream's formatter, in place, on crates/**/*.rt (if there are any)
```

The Makefile runs every command under `mise exec`. To call `bazel` directly, activate mise in your shell (`mise activate`), or prefix the command with `mise exec --`.

## The toolchain

`tools/toolchain.sh`, which `make toolchain` runs, is idempotent:

1. `mise install` installs the pinned Rust nightly and Bazelisk (see `mise.toml`).
2. It links the pinned Bazelisk as `.toolchain/bin/bazel`, which `mise.toml` puts first on PATH, so `.bazelversion` (9.3.1) always holds.
3. It clones [anthropics/rattle](https://github.com/anthropics/rattle) at the commit in [`tools/UPSTREAM_COMMIT`](tools/UPSTREAM_COMMIT), the only place the pin lives, into the **shared store**: `$SPOOL_STORE/upstream/<commit>/`, by default under `~/.cache/spool`. `.toolchain/rattle` is a link to it. The store lies outside the repository, so every worktree and clone of spool shares one bootstrapped compiler for each commit, and a lock keeps two runs from building the same one. To move the pin, edit that file and rerun; the script fetches the commit, even one that is on no branch. A `.toolchain/rattle` left over from before the store moves into it.
4. It runs upstream's `rattle/bootstrap.sh`, which builds AnTT with Cargo, a first compiler with AnTT, and then rebuilds the compiler with itself until two O3 builds match byte for byte. The result is `rattle/build/rattle` in the checkout, and `$SPOOL_STORE/upstream/<commit>.built` marks it as complete. The step is skipped when that is there, and reruns otherwise. `SPOOL_COMMIT=<sha>` bootstraps another commit without touching `.toolchain/rattle`; [`dist/`](dist/README.md) uses this for the nightly channel. A failed bootstrap ends with its status, elapsed time and the log's path.

The bootstrap is silent for long stretches. Its output, with timestamps, goes to `$SPOOL_STORE/upstream/<commit>.log`. To run it detached:

```sh
nohup setsid make toolchain > .toolchain/toolchain.out 2>&1 < /dev/null &
tail -f ~/.cache/spool/upstream/*.log
```

Our `MODULE.bazel` depends on `rattle` through a `local_path_override` into `.toolchain/rattle/rattle`, as upstream's `tests/outside` does. It also registers the Rust toolchain that Bazel builds AnTT with: rules_rust reads only the root module's settings.

### Parallelism

Upstream asks for 12 cores and 32 GiB. On machines with less memory, cap the parallelism:

| Variable | Effect | Default |
|---|---|---|
| `SPOOL_JOBS` | Caps `nproc` (through `OMP_NUM_THREADS`), which the optimizing stages use for their job count, and Cargo's jobs | 12 |
| `JOBS` | Upstream's stage-1 job count, each up to 4 GiB | fits `MemAvailable` at 4.3 GiB a job |

For example: `SPOOL_JOBS=8 JOBS=4 make toolchain`.

For Bazel, put local limits in the gitignored `user.bazelrc`, which `.bazelrc` imports:

```
build --local_resources=memory=HOST_RAM*.7
build --jobs=12
```

## Toolchain packages

[`dist/`](dist/README.md) turns a bootstrapped checkout into the packages that spool installs: `rattle-<version>-x86_64-unknown-linux-musl.tar.zst`, 341 MB (3.3 GB unpacked, most of it proof results) with the compiler, AnTT, the prebuilt standard library and the proof results, and a channel manifest ([`dist/SCHEMA.md`](dist/SCHEMA.md)). Use `make dist`, `make dist-test` and `make dist-publish DIR=...`.

## Build conventions and proof policy

- Each crate lives in `crates/<name>/`, with `src/` (`.rt` code with contracts), `specs/` and `proofs/` (AnTT), and a `BUILD.bazel` that has a `rattle_library` or `rattle_binary` from `@rattle//bazel:rules.bzl`. Add `specs/` and `proofs/` only when a crate needs them. See upstream's [guide](https://github.com/anthropics/rattle/blob/main/rattle/docs/GUIDE.md).
- **Pure crates are proved**, which is the default. Building one checks every proof, its tests' included, and the build fails otherwise.
- **Crates that call foreign code (FFI) set `proved = False`**. Rattle gives no guarantees for those, and **a proved crate can't depend on one**. Keep FFI in small leaf crates at the edge of the program.
- Tests are `#[test]` functions in the crate, run by a `rattle_test` rule (see upstream's `rattle/tests/runner`). `bazel test //...` runs them all.

## Timings

Measured on this project's dev machine: 24 cores, 30 GiB of memory, NVMe.

| Step | Time |
|---|---|
| `mise install` (nightly and Bazelisk) | 27 s |
| Clone of anthropics/rattle (into the store) | ~1 min |
| Bootstrap (`bootstrap.sh`) | 2 h 43 m (stage 1 alone 1 h 54 m) |
| First `bazel build --nobuild //...` (fetches rules_rust and AnTT's crates) | 1.5 min |
| First `make test` (builds AnTT, checks the logic and std, proves and tests the crate) | 3.5 min |
| `make run`, after that | under 1 s |
| `make dist` (stable), then `make dist-test` | 6.5 min, then 26 s |

## License

spool is under the Apache License 2.0. Where we copy from upstream Rattle (parts of `MODULE.bazel` and `.bazelrc`), the files keep upstream's copyright and SPDX notices.
