# spool

A toolchain manager, in the spirit of rustup, for Anthropic's [Rattle](https://github.com/anthropics/rattle) language. It is growing a project manager, `coil`, in the spirit of Cargo. Rattle is a research preview: a Rust-like, dependently typed, verified language for x86-64 Linux.

**All of spool is written in Rattle.** Only packaging and install scripts are shell.

## Status

spool installs, lists, updates and uninstalls toolchains from a dist server, and keeps a default (see [Using spool](#using-spool)). Its proxies make `rattle` on PATH run the right toolchain for the folder you are in, picked by `+<name>`, `SPOOL_TOOLCHAIN`, a directory override, a `rattle-toolchain.toml` or the default (see [Proxies and toolchain selection](#proxies-and-toolchain-selection)). `spool-init.sh` installs spool from scratch, and `spool self update` and `spool self uninstall` look after it (see [Install](#install)). coil makes packages, with a `Coil.toml` manifest, and builds, runs, checks and tests them without a Bazel file in sight: it writes the Bazel module itself, or skips Bazel with `--unproved` (see [coil](#coil)). It also formats a package's sources and cleans up after it. coil ships in every toolchain package, as cargo does with rustup, so `coil` on PATH is spool's proxy and a project's pinned toolchain brings its own coil, which builds with that toolchain's rattle (see [Quickstart](#quickstart)).

spool used to be called rattleup. The environment variables are now `SPOOL_*`. The old `RATTLEUP_*` names are not read, and the scripts stop if one is set, naming its replacement. The shared store moved from `~/.cache/rattleup` to `~/.cache/spool`. Unless `SPOOL_STORE` is set, `make toolchain` moves an existing store, or a link to one, there once and leaves a link to it at the old path. So nothing has to be bootstrapped again, and checkouts still on the old scripts keep working. It won't move the store while another run holds one of its locks. If `~/.cache/spool` already exists without the pinned compiler that the old store has, it stops and says what to do.

Our [fork of Rattle's library](std/FORK.md) has Rust's `std::process`: `Command`, `Child`, `ExitStatus`, `Output`, `Stdio`, the pipes' ends and `ExitStatusExt`, and it prepares a command (the child's environment, the program's look-up in `PATH`, the strings for `execve`) in proved code. It can't start a child, since upstream's logic leaves out `fork`, `execve`, `wait4` and `kill` ([why](std/FORK.md#process)). [`crates/sys`](crates/sys/README.md) adds those methods (`spawn`, `status`, `output`, `wait`, `kill`, `exec`) to std's types by calling libc. It is proved too, with the contracts of the 19 C functions that it calls as [axioms](crates/sys/README.md#the-axioms).

[`crates/toml`](crates/toml/README.md) reads and writes the TOML of the channel manifest, the settings and coil's files. It is proved never to panic, whatever its input.

[`crates/spool_core`](crates/spool_core/README.md) is spool's logic: toolchain names, the channel manifest, the dist root, settings, install plans, toolchain selection, the command line and the check of a package's tar archive. It is proved never to panic. [`crates/spool`](crates/spool) is the binary, a thin layer that does the IO and starts programs through `sys`. It is proved free of undefined behavior, given `sys`'s axioms.

[`crates/sha256`](crates/sha256/README.md) hashes files to check toolchain packages against the manifest. It is proved total, and proved to compute SHA-256 as FIPS 180-4 states it.

[`crates/semver`](crates/semver/README.md) parses and orders versions as SemVer 2.0.0 defines them. It is proved never to panic, and proved to accept exactly the texts that SemVer's grammar allows, so a version's text parses back to it.

[`crates/coil_core`](crates/coil_core/README.md) is coil's logic: the `Coil.toml` manifest ([`docs/coil-manifest.md`](docs/coil-manifest.md)), crate names, the command line, what `coil new` writes, the Bazel module that coil generates, the command line of an unproved build, and how `coil test` reads the test list and the tests' exit statuses. It is proved never to panic. [`crates/coil`](crates/coil/README.md) is the binary, a thin layer that does the IO and starts programs through `sys`. It is proved free of undefined behavior, given `sys`'s axioms.

## Requirements

- x86-64 Linux, on a processor with AVX2
- About 32 GiB of memory for the bootstrap (16 GiB afterwards). See [Parallelism](#parallelism) for smaller machines.
- About 20 GB of disk for the shared store (`~/.cache/spool`) and Bazel's cache, and network access
- gcc, git, GNU make, bash 4.4 or later
- [rustup](https://rustup.rs) and [mise](https://mise.jdx.dev). mise installs the rest: the Rust nightly that upstream pins (`nightly-2026-08-15` with the `x86_64-unknown-linux-musl` target) and Bazelisk, as `bazel`.

These are for working on this repository. To use spool, see [Install](#install).

We build the Rattle compiler from source at a pinned upstream commit. No prebuilt binaries are used, except that CI reuses the compiler that [we built and published ourselves](dist/README.md#the-compiler-artifact).

## Quick start

```sh
make toolchain   # once: mise tools, clone upstream, bootstrap the compiler (4-6 hours)
make run         # bazel run //crates/spool  ->  spool's help (bazel run //crates/spool -- --version)
make test        # bazel test //...  (proves every crate, then runs its #[test]s)
make build       # bazel build //...
make fmt         # upstream's formatter, in place, on crates/**/*.rt (if there are any)
make e2e         # build the static spool, then install, update and uninstall it with spool-init.sh in a temp HOME; also from a fake GitHub
make coil-e2e TOOLCHAIN=<dir>  # coil new, build, run, check, test, fmt and clean, and a workspace with path and git deps, with real Bazel and coil's own engine
make compiler-fetch    # instead of the bootstrap: the compiler that we built and published for CI, checked (then make toolchain)
make compiler-upload   # publish this machine's compiler for CI, and start the release that waits for it (dist/README.md)
make dist-e2e    # the whole user flow: a real package (cached), spool-init.sh -y, coil new/run/test, a pinned second toolchain
```

The Makefile runs every command under `mise exec`. To call `bazel` directly, activate mise in your shell (`mise activate`), or prefix the command with `mise exec --`.

## Install

On x86-64 Linux with AVX2, with `sha256sum` and curl or wget:

```sh
curl --proto '=https' --tlsv1.2 -sSfL https://github.com/uxsoft/rattle/releases/latest/download/spool-init.sh | sh
```

This installs spool and the latest toolchain (a download of about 345 MB, 3.3 GB unpacked) from this repository's [releases](https://github.com/uxsoft/rattle/releases). Each push to `main` makes one, and `spool self update` and `spool update` pick it up. They are unofficial builds of a research preview, not affiliated with Anthropic.

To install what you built yourself, use a local dist root that `make dist`, `make dist-spool` and `make dist-publish` filled (see [Toolchain packages](#toolchain-packages)):

```sh
SPOOL_DIST_SERVER=file://$HOME/rattle-dist sh ~/rattle-dist/spool-init.sh
```

[`spool-init.sh`](dist/spool-init.sh) checks the machine, reads `spool-release.toml` from the [dist server](#using-spool), downloads spool, checks its size and SHA-256, and runs `spool self install`, which shows what it will do and asks first:

- It copies spool to `$SPOOL_HOME/bin/spool` (`~/.spool` by default) and makes the proxies next to it.
- It writes `$SPOOL_HOME/env` (sh, bash, zsh) and `$SPOOL_HOME/env.fish`, which put that folder first on PATH once.
- It adds `. "$HOME/.spool/env"` to `~/.profile`, and to `~/.bashrc` and `${ZDOTDIR:-~}/.zshenv` when bash or zsh is there, and `source "$HOME/.spool/env.fish"` to `${XDG_CONFIG_HOME:-~/.config}/fish/config.fish` when fish is. Each line goes in once, and a profile that is a link stays one.
- It keeps `SPOOL_DIST_SERVER` as `dist-server` in `settings.toml`, if none is set there, so later commands find the same server.
- It installs `stable` and makes it the default, unless a default is set already.

Then open a new shell, or run `. "$HOME/.spool/env"` (fish: `source "$HOME/.spool/env.fish"`).

| Option of `spool-init.sh` and `spool self install` | |
|---|---|
| `-y`, `--yes` | Don't ask. Without a terminal to ask on, it is required. Under `curl \| sh`, spool asks on `/dev/tty`. |
| `--default-toolchain <name\|none>` | The toolchain to install and make the default, or none. |
| `--no-modify-path` | Leave the profiles alone. The env files are still written. |

`SPOOL_DIST_SERVER` and `SPOOL_HOME` are read by both. The published spool is built at O3 and linked statically against musl, so it runs whatever the machine's libc ([`dist/README.md`](dist/README.md#scripts)).

`spool self update` reads `spool-release.toml` again. If its version differs from spool's own, it downloads the binary, checks its size, SHA-256 and that it runs, and puts it in place of `bin/spool` in one rename. `spool self uninstall` removes `$SPOOL_HOME`, with every toolchain, and the profile lines, after asking (`-y` doesn't ask). It also removes the profiles and folders that install created, if they are empty again.

## Using spool

```sh
export SPOOL_DIST_SERVER=file://$HOME/rattle-dist   # a dist root, from dist/publish-local.sh
spool toolchain install stable     # fetch, check and unpack the latest stable
spool default stable               # make it the default (installs it first if needed)
spool toolchain list               # stable 0.1.2+3237c1496 (default)
spool show                         # home, dist server, default, active toolchain, installed toolchains
spool update                       # reinstall each installed channel whose build changed
spool toolchain uninstall stable
```

| Command | What it does |
|---|---|
| `spool toolchain install <name>` | Installs a toolchain. For a channel that is installed already, it updates it if its build changed. A pin that is installed already is left alone. |
| `spool toolchain list` | Lists the installed toolchains with their versions, and marks the default. |
| `spool toolchain uninstall <name>` | Removes a toolchain. |
| `spool default [<name>]` | With a name, installs the toolchain if it is missing and makes it the default. Without one, prints the default. |
| `spool update` | For each installed channel, fetches its manifest and reinstalls it if the version or the archive changed. Pins never change. |
| `spool show` | Shows the home, the dist server and where it was set, the default, the toolchain that is active in this folder and why, and the installed toolchains. |
| `spool which <tool> [--toolchain <name>]` | Prints the path of the program that the proxy `<tool>` runs here, or in the toolchain given. It installs nothing: for a toolchain that a `rattle-toolchain.toml` names and that isn't installed yet, it prints the path that the proxy will run once it has installed it. |
| `spool run <name> <command> [<arg>...]` | Runs a command with the toolchain's `bin/` first on PATH and the proxies' variables set. The toolchain must be installed. |
| `spool override set <name> [--path <dir>]` | Makes the toolchain the one to use in the folder (by default this one) and below it, installing it first if needed. |
| `spool override unset [--path <dir>]` | Removes the override of exactly that folder. |
| `spool override list` | Lists the overrides. |
| `spool self install [-y] [--default-toolchain <name\|none>] [--no-modify-path]` | Installs the running spool in `$SPOOL_HOME/bin` with its proxies, writes the env files, sources them from the profiles and installs the default toolchain (see [Install](#install)). |
| `spool self update` | Replaces `bin/spool` with the dist server's release, if its version differs. |
| `spool self uninstall [-y]` | Removes `$SPOOL_HOME` and the profile lines. |
| `spool help [<command>]`, `--help`, `--version` | Help, and `spool 0.2.21`. |

The exit status is 0 on success, 1 when a command fails and 2 when the command line is wrong.

**Toolchain names** are `stable` and `nightly`, which track their channel's latest build; `stable-YYYY-MM-DD` and `nightly-YYYY-MM-DD`, the build of that date; and a version such as `0.1.2+3237c1496`. The last two are pins. [`crates/spool_core`](crates/spool_core/README.md#toolchain-names) has the grammar.

**`SPOOL_HOME`**, by default `~/.spool`, holds:

```
settings.toml          default-toolchain = "stable"
                       dist-server = "file:///srv/rattle-dist"
                       [overrides] "/home/me/project" = "nightly"
bin/                   spool itself (spool self install), and the proxies: rattle, coil, rattle-format
                       and antt, links to spool
env, env.fish          put bin/ on PATH; the profiles source them
created-paths          the profiles and folders that self install created, for self uninstall
toolchains/<name>/     an unpacked package, with its install record .spool-toolchain.toml
downloads/             archives while they are downloaded and checked
tmp/                   unpacking, and toolchains on their way out
lock                   held by each command that changes the home, so two spools take turns
```

spool writes `settings.toml` through a rename, and keeps the keys it doesn't know. An invalid `default-toolchain` only gets a warning, and `spool default <name>` replaces it.

**The dist server** comes from `SPOOL_DIST_SERVER`, then `dist-server` in `settings.toml`, then the built-in default, `https://github.com/uxsoft/rattle/releases`. It is a `file://` folder, read directly, or an `https://` URL, fetched with `curl -fsSL --proto '=https'`, because TLS in Rattle is out of scope. [`dist/SCHEMA.md`](dist/SCHEMA.md) describes what it serves. A channel's manifest is `channel-rattle-<channel>.toml`, a dated pin's is `dist/<date>/channel-rattle-<channel>.toml`, and a version's is `rattle/<version>/channel-rattle.toml`. Under a root of the form `https://github.com/<owner>/<repo>/releases`, spool looks for the same files where [GitHub's releases](dist/SCHEMA.md#github-releases) have them. Only `stable` is published there, with its dates and versions; `nightly` is for dist roots of your own.

**An install** fetches the manifest and checks it against the schema and the name asked for. It picks the `x86_64-unknown-linux-musl` package and downloads it to `downloads/`, stopping if more than its size arrives. spool counts the bytes itself, also over `https://`, since curl's `--max-filesize` trusts a server's Content-Length before curl 8.4. It checks the exact size and the SHA-256 with `crates/sha256`. It streams `zstd -dc` through the proved archive check, which refuses absolute paths, `..`, links that leave the package, folders or links whose header claims data, and anything but files, folders and symlinks. Only then does it unpack with `tar --zstd` into `tmp/`, write the install record, and rename the toolchain into `toolchains/<name>`. A toolchain that it replaces moves to `tmp/` first, and comes back if the rename fails. Any failure leaves `toolchains/` as it was, and removes what the attempt left in `downloads/` and `tmp/`. spool needs `tar` and `zstd`, and `curl` for `https://`.

## Proxies and toolchain selection

`spool toolchain install`, `spool default <name>`, `spool override set` and `spool update` keep a link to spool in `$SPOOL_HOME/bin/` for each of `rattle`, `coil`, `rattle-format` and `antt`. Put that folder first on PATH:

```sh
export PATH="$HOME/.spool/bin:$PATH"            # sh, bash, zsh
fish_add_path --prepend ~/.spool/bin            # fish
```

spool started under one of those names is a proxy. It picks a toolchain and replaces itself (`execve`) with that toolchain's `bin/<tool>`, passing on every argument but a leading `+<name>`, as bytes (so they needn't be UTF-8; only `+<name>` must be), and the whole environment. The links point at `bin/spool` once it is there (`spool self install` puts it there), and otherwise at the spool that made them. A link is replaced only if it points at a spool: one named `spool`, or the spool that runs. Anything else at a proxy's path, such as your own link to a local build of rattle, is left alone, with a warning.

The toolchain is the first of these that is set:

1. `+<name>` as the first argument: `rattle +nightly build ...`;
2. `SPOOL_TOOLCHAIN`;
3. walking up from the working directory, the first folder that has a **directory override** or a **`rattle-toolchain.toml`**. If one folder has both, the override wins. So a project's file beats an override on a folder above it, as with rustup;
4. the default toolchain (`spool default`).

The first source that is set decides, even when its name is invalid: spool reports that, and doesn't fall back. That includes an invalid `default-toolchain`. With none, it says how to set a default. The working directory is read only for the walk, so `+<name>` and `SPOOL_TOOLCHAIN` work in a folder that was removed or whose path isn't UTF-8. There the walk is skipped and the default decides.

**Directory overrides** are kept in `settings.toml`, under `[overrides]`, keyed by the absolute folder. `spool override set nightly` sets one for the working directory, and `--path <dir>` for another. The path is made absolute and `.` and `..` are folded, but links aren't resolved (Rattle's std can't yet). The working directory that the kernel gives has none.

**`rattle-toolchain.toml`** pins a project's toolchain. `channel` is any toolchain name, a pin such as `stable-2026-12-22` included. Other keys are ignored:

```toml
[toolchain]
channel = "stable-2026-12-22"
```

**A missing toolchain** is installed only when a `rattle-toolchain.toml` names it, as rustup does. The proxy takes the home's lock, installs it unless another proxy did so while it waited, and then runs it. `spool which` prints the path that the proxy will run there, and notes that the toolchain isn't installed yet. Otherwise it stops with a message such as ``toolchain `nightly` (set by SPOOL_TOOLCHAIN) is not installed; install it with `spool toolchain install nightly` ``. A tool that the toolchain doesn't have is an error too, such as `coil` in a toolchain from before 0.1.2, the first packages that ship it (spool suggests `spool update`).

**Child tools** get these variables, set by the proxies and by `spool run`:

| Variable | Value |
|---|---|
| `SPOOL_TOOLCHAIN` | the toolchain's name, so that the proxies the tool starts (coil running `rattle`) use the same one |
| `SPOOL_HOME` | spool's home |
| `SPOOL_TOOLCHAIN_DIR` | the toolchain's folder, `$SPOOL_HOME/toolchains/<name>`, where `share/rattle` is the Bazel module root |

`spool run` also puts the toolchain's `bin/` first on PATH. `spool show` has a line such as `active toolchain: nightly (directory override for /home/me/project)`.

## The toolchain

`tools/toolchain.sh`, which `make toolchain` runs, is idempotent:

1. `mise install` installs the pinned Rust nightly and Bazelisk (see `mise.toml`).
2. It links the pinned Bazelisk as `.toolchain/bin/bazel`, which `mise.toml` puts first on PATH, so `.bazelversion` (9.3.1) always holds.
3. It clones [anthropics/rattle](https://github.com/anthropics/rattle) at the commit in [`tools/UPSTREAM_COMMIT`](tools/UPSTREAM_COMMIT), the only place the pin lives, into the **shared store**: `$SPOOL_STORE/upstream/<commit>/`, by default under `~/.cache/spool`. `.toolchain/rattle` is a link to it. The store lies outside the repository, so every worktree and clone of spool shares one bootstrapped compiler for each commit, and a lock keeps two runs from building the same one. To move the pin, run `std/fork.sh rebase <commit>`, which rebases our fork of the library ([`std/`](std/FORK.md)) onto that commit and writes it to both `std/BASE` and that file, and then rerun; the script fetches the commit, even one that is on no branch. A pin that `std/BASE` doesn't match stops the script before it bootstraps anything. `SPOOL_COMMIT` (below) is not held to this. A `.toolchain/rattle` left over from before the store moves into it.
4. It runs upstream's `rattle/bootstrap.sh`, which builds AnTT with Cargo, a first compiler with AnTT, and then rebuilds the compiler with itself until two O3 builds match byte for byte. The result is `rattle/build/rattle` in the checkout, and `$SPOOL_STORE/upstream/<commit>.built` marks it as complete. The step is skipped when that is there, and reruns otherwise. `SPOOL_COMMIT=<sha>` bootstraps another commit without touching `.toolchain/rattle`; [`dist/`](dist/README.md) uses this for the nightly channel. A failed bootstrap ends with its status, elapsed time and the log's path.
5. It makes `.toolchain/rattle-std` with `std/fork.sh tree`: links to the upstream checkout, except that the library and `logic/linux/signatures` link to [`std/`](std/FORK.md), our fork of upstream's library. If `std/` changes the logic, the compiler there is one that `tools/std-compiler.sh` rebuilt for it (about 45 minutes, once, in the store). `make std-tree` does only this step.

The bootstrap is silent for long stretches. Its output, with timestamps, goes to `$SPOOL_STORE/upstream/<commit>.log`. To run it detached:

```sh
nohup setsid make toolchain > .toolchain/toolchain.out 2>&1 < /dev/null &
tail -f ~/.cache/spool/upstream/*.log
```

Our `MODULE.bazel` depends on `rattle` through a `local_path_override` into `.toolchain/rattle-std/rattle`, as upstream's `tests/outside` does, so our crates build against the fork's library. `.bazelignore` keeps `std/` itself out of our module. `make std-test` proves and tests the fork (see [`std/FORK.md`](std/FORK.md)). It also registers the Rust toolchain that Bazel builds AnTT with: rules_rust reads only the root module's settings.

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

## coil

coil is the project manager, in the spirit of Cargo. A package is a folder with a `Coil.toml` ([`docs/coil-manifest.md`](docs/coil-manifest.md)), crate roots under `src/`, and `specs/` and `proofs/`. It needs no Bazel files: coil writes the Bazel module that builds it. [`docs/bazel-removal.md`](docs/bazel-removal.md) says how coil is to do without Bazel.

### Quickstart

From nothing to a running program:

```sh
curl --proto '=https' --tlsv1.2 -sSfL https://github.com/uxsoft/rattle/releases/latest/download/spool-init.sh | sh
. "$HOME/.spool/env"                      # or open a new shell; fish: source ~/.spool/env.fish

coil new hello && cd hello                # coil is spool's proxy: it runs the selected toolchain's bin/coil
coil run                                  # Hello, world!
coil test                                 # test has_a_greeting ... ok

printf '[toolchain]\nchannel = "stable-2026-12-24"\n' > rattle-toolchain.toml
coil build                                # spool installs that toolchain if needed; its own coil and rattle build
coil +nightly build                       # another toolchain, just this once
```

Every command:

```sh
coil new hello && cd hello   # Coil.toml, src/main.rt, specs/, proofs/, .gitignore, git init
coil build                   # proves and builds it: target/debug/hello
coil run                     # builds, then runs it: Hello, world!
coil run --release -- args   # at O3, into target/release/hello, with arguments
coil check                   # checks the proofs, its tests' included, and links nothing
coil build --unproved        # rattle build --unproved: no Bazel, no proof, no guarantee
coil build --watch           # the same, again each time a file changes
coil test                    # proves the tests with the crate, then runs each: test tests::adds ... ok
coil test adds --unproved    # only the tests whose path has `adds`, with no proof
coil fmt --check             # names each file in src/ that rattle-format would change
coil fmt                     # formats them in place
coil clean                   # stops the package's Bazel server and removes target/
coil add util --path ../util # a path dependency, written in Coil.toml with its comments kept
coil add bar --git https://example.com/bar.git --tag v1   # a git dependency, locked in Coil.lock
coil update                  # moves the git dependencies to their newest commits
coil build -p app --locked   # one member of a workspace; fail if Coil.lock would change
```

```text
   Compiling hello v0.1.0 (/home/me/hello)
     Proving hello
    Finished `dev` profile [proved] target(s) in 64.31s
```

The coil that you run through spool is the toolchain's `bin/coil`, built at O3 and linked statically by `dist/build-package.sh`. To try a change to coil without packaging it, run it from this repository with `bazel run //crates/coil -- <command>` (paths are taken from the folder where you run it), or build it with `make build` and put `bazel-bin/crates/coil/coil` on PATH. That coil isn't in a toolchain, so it builds with the one that `SPOOL_TOOLCHAIN_DIR` or `spool which rattle` names. [`crates/coil`](crates/coil/README.md) has every command and option, `-v` and `-q`. A project can be a workspace of several packages (`[workspace] members`), with one `target/` and one `Coil.lock`; packages depend on each other by `path` or `git`. Git dependencies are cached in `$SPOOL_HOME/git/` and locked at a commit ([`docs/coil-manifest.md`](docs/coil-manifest.md#dependencies)).

### How coil builds

- **The toolchain** is the package that coil's own executable is in, so that a toolchain's coil always runs that toolchain's `bin/rattle` and never one from PATH. Else it is `SPOOL_TOOLCHAIN_DIR`, which spool's proxies and `spool run` set (a relative one is taken from the working directory), else the one that `spool which rattle` names for the folder. Under the `coil` proxy the first two are the same package; if `SPOOL_TOOLCHAIN_DIR` names another one, coil warns and keeps its own. It must have `bin/rattle`, `lib/rattle/*.rti` and the Bazel module root `share/rattle`. If spool names one that isn't installed, as it does for a `rattle-toolchain.toml`, coil says so and suggests `spool toolchain install <name>`.
- **The Bazel module** goes to `target/bazel/`: a `MODULE.bazel` with `bazel_dep(name = "rattle")` and a `local_path_override` to the toolchain's `share/rattle`, a `.bazelrc` that takes the toolchain's proof results for the library (`--define checked=take`), the toolchain's `.bazelversion`, and a Bazel package for each crate, `<crate>/BUILD.bazel` with its `rattle_library` or `rattle_binary`. Each has its own specs and proofs, since they name the crate's modules: the main crate (the library, else the binary named after the package) has `specs/`, `proofs/` and `lemmas/`, and any other binary `<name>` has `proofs/bin/<name>/` and the like ([`docs/coil-manifest.md`](docs/coil-manifest.md#targets-lib-and-bin)). Each crate's `src`, `specs`, `proofs` and `lemmas` are links to the package's folders, so nothing is copied. coil writes a file only when its text changes, so an unchanged package gives Bazel nothing new. `--release` only adds `o3 = True`, so a release build reuses the proofs that a dev build checked.
- **Bazel** is `bazel` on PATH, else Bazelisk 1.31.0, which coil downloads once to `$SPOOL_HOME/tools/` and checks against its pinned size and SHA-256 (with `crates/sha256`). Each download goes to a temporary file of its own, so two coils can download at once. Bazelisk then fetches the Bazel that `.bazelversion` names. `SPOOL_HOME` (or `HOME`) must be absolute, as spool asks; coil refuses a relative one, since Bazel runs in `target/bazel/`.
- **Bazel's output base** is `target/bazel-base`, one for each project (at a workspace's root), so that its server and outputs go with `target/` (and `coil clean` can stop and remove them). Only the repository cache, the modules from the Bazel Central Registry, is shared, in `$SPOOL_HOME/cache/bazel/repos`. There is no shared disk cache: proof results are large, and Bazel doesn't trim one. A package's Bazel server stays up for Bazel's default three idle hours.
- **Output** is Cargo's: `Compiling`, `Proving`, `Finished` and `Running`. `Finished` says `[proved]`, `[partly proved]` when `unproved-modules` leaves modules out, or `[unproved]`. Bazel's own output is shown only with `-v`. When a build fails, coil shows the compiler's and the prover's messages, with paths such as `src/main.rt:13:1`, under `error: could not prove `hello`` or `error: could not compile `hello``.
- **Tests** are each crate's `#[test]` functions. Every crate's `BUILD.bazel` also has upstream's `rattle_test`, `<crate>_test`, and `coil test` builds it: that proves the crate with its tests, and makes their two harnesses (one for tests with `io` clauses) and their list. coil then runs each test itself, as upstream's `bazel/run_tests.sh` does: `HARNESS <id>` in a process of its own, with no input, in the package's folder, for at most 60 seconds, then the other harness if the first lacks the test. It reads the exit status as that script does (50 passed, 51 returned an error, a `SIGILL` panicked, a `SIGTRAP` ran out of room), and checks `#[should_panic(expected = ...)]`'s text on standard error only, as that script does. It reads both streams while the test runs. Once the test's process has ended it waits at most 2 seconds for them to close, so a process that the test left running can't keep coil waiting. Running the tests itself is what lets the filter work: upstream's runner has none, and runs every test. A filter picks the tests whose path, without the crate's name, has its text, as Cargo's does. The output is Cargo's (`running 2 tests`, `test tests::adds ... ok`, the failures with what each wrote on each stream, and `test result: ...`), and the exit status is 1 if a test failed. With `unproved-modules`, the tests' harnesses must say `proved = False` and get no verdict, so coil says so, and builds each crate's `NAME.tests` as `coil check` does, so that the crate's own proofs are still checked. `--release` builds the harnesses at O3 too. `--unproved` can't skip Bazel here, since `rattle build` doesn't take `--tests`. So it builds `_unproved/<crate>/` instead, a copy of each crate's package with `proved = False`, which proves nothing. It is a package of its own, so switching between the two never throws away the proved crates' results.
- **Formatting** is the toolchain's `bin/rattle-format`, upstream's `tools/format`, which every toolchain package ships. `coil fmt` runs it over every `.rt` file in `src/`, in place. It has no check mode, so `coil fmt --check` formats copies in `target/fmt-check/`, removes them afterwards (and `target/` too, if the check made it), and prints `Diff in src/x.rt at line N:` with that line before and after, for each file that would change. It exits with 1 if any would. The sources are never touched.
- **`coil clean`** stops the package's Bazel server with `bazel shutdown`, if its pid file says that one is up, with `bazel` on PATH or coil's Bazelisk (it never downloads one). It gives Bazelisk the Bazel version from `target/bazel/.bazelversion`, else the toolchain's, so that Bazelisk never fetches another; with neither, it leaves the server running and says so. It then makes Bazel's read-only folders writable and removes `target/`, following no link, and prints `Removed N files`. A `target` that is itself a link, say to another disk, is removed as a link, with a warning, and what it leads to is left as it was.
- **Unproved builds** run `rattle build --unproved` from the package's folder, with the toolchain's prebuilt library (`--library-crates core,os,access,heap,global,alloc,std` and their `.rti` files), and write to a temporary file in `target/{debug,release}/` that replaces `<name>` only once the build succeeded. On failure coil shows everything rattle said, on both streams. coil warns loudly that nothing is guaranteed. A one-off build doesn't pass `--incremental`, whose cache lives only as long as the process. `--watch` is that incremental session.

```
target/
  bazel/          the generated module (MODULE.bazel, .bazelrc, .bazelversion, and <crate>/ with BUILD.bazel and links to src/ ...;
                  _unproved/<crate>/ the same with proved = False, for coil test --unproved)
  bazel-base/     Bazel's output base for this package
  debug/<name>    coil build, coil build --unproved
  release/<name>  coil build --release
  fmt-check/      coil fmt --check's copies, only while it runs
```

## Toolchain packages

[`dist/`](dist/README.md) turns a bootstrapped checkout into the packages that spool installs: `rattle-<version>-x86_64-unknown-linux-musl.tar.zst`, 341 MB (3.3 GB unpacked, most of it proof results) with the compiler, AnTT, coil, the prebuilt standard library and the proof results, and a channel manifest ([`dist/SCHEMA.md`](dist/SCHEMA.md)). Use `make dist`, `make dist-test` and `make dist-publish DIR=...`. `make dist-spool` builds spool itself for the dist root: a static O3 binary, its `spool-release.toml` and `spool-init.sh`. `make e2e` builds it and runs [`dist/test-init.sh`](dist/test-init.sh), which installs it with `spool-init.sh -y` from a temporary dist root into a temporary HOME. It checks `rattle --version` through the proxy, `spool self update` and `spool self uninstall`, which must leave HOME as it was. `make dist-e2e` runs [`dist/test-e2e.sh`](dist/test-e2e.sh), the whole user flow with a real package: `spool-init.sh -y`, `coil new hello`, `coil run` and `coil test` through the proxy, and a build pinned by `rattle-toolchain.toml` to a second installed toolchain. It caches the package in `$SPOOL_STORE/packages/`, keyed by what goes into it, so it builds one only when coil or the packaging changed.

## Build conventions and proof policy

**What is proved.** Every crate but `mmap`, which nothing uses, and so is the fork's `std::process` (`std/library/std`). `spool` and `coil`, the binaries that we ship included, have verdicts that take only the contracts of `sys`'s 19 C functions as axioms: [the list](crates/sys/axioms.txt), and [why each holds](crates/sys/README.md#the-axioms). Those start, wait for, signal and exec processes, which stay outside std for as long as upstream's logic leaves them out ([`std/FORK.md`](std/FORK.md#process)). For `spool` and `coil`, the verdict says that they have no undefined behavior, whatever a file, a server or a child gives them. It doesn't say that they never panic or do what this README says. `spool_core` and `coil_core`, which hold their logic, are also proved never to panic. A verdict is about the program, and not about libc, the linker or what a child does.

- Each crate lives in `crates/<name>/`, with `src/` (`.rt` code with contracts), `specs/` and `proofs/` (AnTT), and a `BUILD.bazel` that has a `rattle_library` or `rattle_binary` from `@rattle//bazel:rules.bzl`. Add `specs/` and `proofs/` only when a crate needs them. See upstream's [guide](https://github.com/anthropics/rattle/blob/main/rattle/docs/GUIDE.md).
- **Pure crates are proved**, which is the default. Building one checks every proof, its tests' included, and the build fails otherwise.
- **Crates that call foreign code (FFI)** are small leaf crates, of two kinds. `sys` is proved, with each import's contract as an axiom, and every program above it lists those in its rule: `axioms = ["sys::libc::*"]`. `mmap` sets `proved = False`, and **a proved crate can't depend on it**.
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
| `spool toolchain install stable` of `0.1.1+3237c1496` (341 MB, 3.3 GB unpacked) from a `file://` root: copy, size and SHA-256, archive check of 6,301 members, unpack, move | 5–14 s |
| `spool update` with nothing to update, `spool toolchain uninstall` | under 0.1 s |
| `make dist-spool` (static O3 spool, 5 MB), first run, then cached | about 6 min, most of it proofs for musl, then seconds |
| `dist/test-init.sh` (42 checks) | 3 s |
| `make dist-e2e` (20 checks), building the package first, then with it cached | 8 min (6 m 40 s of it the package), then 1 min 17 s |

## License

spool is under the Apache License 2.0. Where we copy from upstream Rattle (parts of `MODULE.bazel` and `.bazelrc`), the files keep upstream's copyright and SPDX notices.
