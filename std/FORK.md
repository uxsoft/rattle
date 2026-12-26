# Our fork of Rattle's library

`std/` is our fork of upstream Rattle's library ([anthropics/rattle](https://github.com/anthropics/rattle), `rattle/library/`): `core`, `alloc`, `std`, `os` and the crates beside them, with their specs and proofs. Our toolchain packages ship it in place of upstream's, and this repository's own crates build against it. The fork exists so that we can add what the library lacks (tickets 15–17). It adds [`std::process`](#process) and [three of `os::unix`'s functions](#os-unix), and to [`net`](#net), which upstream has, proofs of the DNS messages and a few impls. It changes only `library/`, so the compiler is upstream's. [`GAPS.md`](GAPS.md) lists what the library still lacks of Rust's std, ranked, and why some of it can't be in std at all.

| | |
|---|---|
| Base | upstream [`3237c1496bb7566637d2bacf51c67d8c984d4e56`](https://github.com/anthropics/rattle/commit/3237c1496bb7566637d2bacf51c67d8c984d4e56), in [`BASE`](BASE); always the same as [`tools/UPSTREAM_COMMIT`](../tools/UPSTREAM_COMMIT) |
| Vendored | the paths in [`PATHS`](PATHS), relative to upstream's `rattle/`: `library` and `logic/linux/signatures` |
| License | upstream's Apache-2.0, in [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE); third-party code keeps its own, under `library/third_party/` |
| Tool | [`fork.sh`](fork.sh) |

Everything under `library/` and `logic/` is upstream's, file for file, except where `std/fork.sh diff` shows otherwise. Upstream's relative links inside the library stay links. They all point inside `std/`. Each package carries this file, upstream's license and notice, and `fork.sh diff` as `share/licenses/std-fork/changes.patch`, which is the notice of our changes that Apache-2.0 §4(b) asks for. Mark a file that we change in its header, as upstream marks the files that it adapts.

## How it fits together

- **This repository.** `make toolchain` (`tools/toolchain.sh`) bootstraps upstream at the pin as before, then makes `.toolchain/rattle-std` with `std/fork.sh tree`. That is a tree of links to the upstream checkout in the store, in which `rattle/library` and `rattle/logic/linux/signatures` link to `std/`. `tools/dev-toolchain.sh` then has coil prove the library there and makes a toolchain of it, `.toolchain/dev`, which `make build` and `make test` build our crates with. [`crates.toml`](crates.toml) says how each crate is proved. Upstream's own checkout stays where it was, `.toolchain/rattle`, and is never edited. The vendored `BUILD.bazel` files belong to upstream's module, which nothing here builds: `make std-test` and `fork.sh check` only read them. `make std-tree` makes the tree and the toolchain again, and `make build` and `make test` make the toolchain again when a file in `std/library/` changed. After a change to the vendored logic they stop until `make std-tree` has picked or built [its compiler](#the-compiler-and-the-library).
- **Packages.** `dist/build-package.sh` makes the same tree in `out/work/<package>/tree` and copies the sources from it, so `share/rattle/library/` and `share/rattle/logic/linux/signatures/` are the fork's. The compiled library and its proof results (`lib/rattle/`) come from `tools/dev-toolchain.sh`, which has coil prove those same files. See [Versions](#versions) for how the package is marked.
- **Tests.** `make std-test` (`tools/std-test.sh`) proves and tests the fork as upstream does its own library, without Bazel ([how](#the-tests)). `tools/std-test.sh library/std/tests/net` runs only the tests of a folder. See [Timings](#timings).

## The tests

`make std-test` takes nothing from a package or the store but the compiler. In the tree in `out/std-test/root`, it has coil (`coil internal-std test`) check both logics, prove each crate of the library with its `#[test]`s, and prove and build the crates and programs in `library/*/tests/` and upstream's own tests of `std::net`, `tests/library/net`. Then it runs them. There are 266 tests:

| Tests | Count | What |
|---|---|---|
| `NAME_test`, `NAME.baseline_test` | 98 each | a program as a dev build makes it, and from the baseline generator |
| `NAME.o3_test`, `NAME.o3_crates_test` | 3 each | the same at `-O3`, optimized as one program and crate by crate |
| `NAME_interpreter_test` | 63 | `rattle interpret` on the program |
| `still_read_test` | 1 | what the compiler says of a program that it refuses |

The 124 crates there that aren't programs are proved with their `#[test]`s and never run, as upstream has it.

- **What the tests are** comes from the `BUILD.bazel` files beside them, which `tools/std-tests.awk` reads. So a test that a rebase brings runs with no change of ours. The reader knows each rule and attribute by name, takes only literal values, and stops at anything else.
- **How a test runs** is upstream's `rattle/tests/defs.bzl`: the status, the exact output, the input, arguments, variables, `ulimit`s and signals. `tools/std-test.sh` follows it by hand, and stops if that file's hash isn't the one that was followed.
- **The network.** Each program runs in a network namespace of its own, with a loopback and nothing else, as you and with no rights over it. If the machine lets no user make one, or one for processes, the script says so and runs nothing. Unlike under Bazel, a program could write to your files.
- **Processes.** Each program has a namespace of its own for those too, so nothing that it started outlives it, or a run that you stop.
- **A failure** stops only what depends on it, and so do wrong files, such as one in `proofs/` that isn't an `.antt` file. A `BUILD.bazel` file that can't be read stops the run. All of them are listed at the end, with what the test said, which also stays in `out/std-test/results/`.

## The compiler and the library

The compiler is the one that the bootstrap built at the pin, as long as the fork leaves the logic alone. We checked this in upstream at the base. It holds:

- **Hashes of the logic.** Upstream's `bootstrap/steps.sh` (`hash_logic`) writes the hash of every library of the logic in `compiler_logic` and `stated_logic` (`rattle/bazel/BUILD.bazel`) into the compiler (`build/compiler/proving/logic-hashes`). That includes `logic/linux/signatures` and the call table. `compiler/proving/known-logic` refuses any other logic (`NotAsBuilt`). So **a change to `library/` needs no new compiler**. A change to a vendored path of the logic, such as a new system call's signature, needs a compiler built with that logic.
- **Some library paths, by name**, besides the `#[lang = "…"]` items that it reads from the library: for example `core::marker::Sized`, `core::mem::drop`, `core::mem::maybe_uninit::MaybeUninit`, `core::panicking::Location`, `alloc::alloc::`, `std::lang::rust::prelude`, `std::prelude::unconfined`, `std::string`, `std::rc::object::RcDyn`, `std::sync::arc::object::ArcDyn` and `os::thread_local::{lend,destroy,destroy_all}`. `grep -rhoE '"(core|alloc|std|os)::[A-Za-z_:]+"' compiler` in upstream lists them. **Never rename or move these, or a lang item.** Doing so would need a change to the compiler, which this fork doesn't make.
- Nothing else of the library. The compiler is itself a Rattle program built with upstream's `std`, but that doesn't matter to the programs that it builds.

When the fork's logic differs from upstream's (`std/fork.sh logic-changed`), `tools/std-compiler.sh` builds a compiler for it. It takes a shared clone of the bootstrapped checkout, puts the fork's vendored logic over it, and runs upstream's `./bootstrap.sh <upstream's build/rattle>`, which starts from the compiler that it is given. That takes about 45 minutes, not the 4–6 hours of a full bootstrap. The result stays in the store, `$SPOOL_STORE/std/<commit>-<key>/`, keyed on the sha256 of the vendored logic, so each change of the logic is built once. `make toolchain`, `make std-test` and `dist/build-package.sh` all call it when needed, and then use its `rattle/build`. The package's `VERSION` says `compiler=rebuilt`. The package still ships upstream's `bin/antt`, never the rebuild's. AnTT has no logic built in, and a bootstrap that is given a compiler builds AnTT without LTO and with 16 codegen units, which would slow every proof. The proof results that it ships are made with that compiler, whose sha256 is in every step's key. `SPOOL_STD_REBUILD=1` forces the rebuild with the unchanged logic, to test this path (see [Timings](#timings)). A package built that way gets `.rebuilt` at the end of its version, so it never takes the name of the usual package, and `dist/test-e2e.sh` keys its cache on the variable too.

## Working on the fork

1. Edit `std/library/` (or `std/logic/linux/signatures/`). A new system call goes in the signatures, and then `std/library/std/generate-linux.sh` writes its wrapper, as upstream's README explains. That script finds the signatures at `../../logic/linux/signatures`, which is `std/logic/linux/signatures`. Run it with antt on the PATH: `PATH=$PWD/.toolchain/rattle/rattle/build/cargo/release:$PATH std/library/std/generate-linux.sh`.
2. To vendor another upstream path, add it to `PATHS` and copy it from the checkout at `BASE` unchanged. Commit that alone, so that its diff stays empty. A path under `logic/` that the compiler hashes makes every change to it cost a rebuilt compiler.
3. Run `make std-tree` if a new path was added or the logic changed, then `make std-test` and `make test`. `make test` proves the library's crates with their tests too, but only `make std-test` runs those.
4. Build a package with `make dist` and test it (`make dist-test`, `make dist-e2e`). Keep each change of the fork in commits of its own that touch only `std/`, with a message that says what it adds, since those commits are the patch series that a rebase replays.

`std/fork.sh diff` shows everything that we changed, as one patch against upstream at `BASE`. `std/fork.sh rev` is the first 9 hex digits of its sha256, which the package's version carries. `std/fork.sh check` checks that `BASE` is the pin, that every vendored path is there, and that `std/crates.toml` says of each crate what its vendored `BUILD.bazel` does (or, with `--source DIR`, the one in `DIR/library/`). A rebase that changes one of those, such as a type depth, has to change `crates.toml` too.

## process

The fork adds Rust's `std::process` to upstream's `exit`, `abort`, `id`, `ExitCode` and `Termination`, in `library/std/src/process/`:

- `Command` (program, args, `env`/`envs`/`env_remove`/`env_clear`, `current_dir`, the three streams, and the getters `get_program`, `get_args`, `get_envs` and `get_current_dir`);
- `Stdio` (`inherit`, `null`, `piped`), `Child`, `ChildStdin`/`ChildStdout`/`ChildStderr` over `io`'s pipe ends, `ExitStatus` and `Output`;
- `os::unix::process::ExitStatusExt` (`from_raw`, `into_raw`, `signal`, `core_dumped`, `stopped_signal`, `continued`).

All of it is proved, as the rest of `std` is. `ExitStatus` and `ExitStatusExt` are total, with functional contracts over the raw status (`specs/System/Process.antt`). `specs/Allows.antt` says which calls each part may make. `Command::prepare` makes only `getcwd`, `newfstatat` and `statx`, the reads and writes of a child's pipes make only `read` and `write`, and dropping them makes only `close`. `library/std/tests/process` tests what needs no child, as Rust's `process/tests.rs` does.

**It can't start a child.** Upstream's trusted list of calls, `logic/linux/calls/src/Calls.antt`, puts these in `left_out`:

```
  -- The theorem is about one process that runs one program.
  [ Sysno.fork, Sysno.vfork, Sysno.execve, Sysno.execveat ],
  -- A program starts no child.
  [ Sysno.wait4, Sysno.waitid ],
  -- These can send the process a signal, or put it where a terminal will.
  [ Sysno.kill, Sysno.tkill, Sysno.tgkill, Sysno.rt_sigqueueinfo, Sysno.rt_tgsigqueueinfo,
      Sysno.pidfd_send_signal, Sysno.vhangup, Sysno.setpgid, Sysno.mq_notify ],
```

`clone3` is left out too ("The runtime owns each thread's state"). `logic/linux/generate.sh` writes the calls that a program may make into the compiler's own source, `compiler/backend/runtime/src/calls.rt` (`CALLS`), so no `#[system_call]` can name these, proved or not, and an `asm fn` can't make a system call either. A new signature in `logic/linux/signatures` doesn't help: the link checks it against that table. Lifting the ban would take vendoring `logic/linux/calls` and the runtime's `calls.rt` (a compiler change, which this fork doesn't make), moving the calls to `vetted` with an argument, checked by no proof, that the compiler's theorem still holds, and a rebuilt compiler. The child of a `vfork` runs in the parent's memory until its `exec`, which no theorem about one process covers, so that part would be an unproved module whatever happens, and every program that reaches it would get no verdict.

So the fork stops where the calls begin, and gives a backend what it needs (fork additions, marked so in their docs):

- `Command::prepare(stdin, output)` gives a `Prepared`: the program's path after the look-up in the child's `PATH`, `argv`, `envp` and the directory as NUL-terminated strings, and each stream's `StreamKind`, with the defaults for streams that weren't set. `c_string` and `resolve` are its parts. `Stdio::kind` reads a choice.
- `Child::from_parts(pid, stdin, stdout, stderr)`, `status_known` and `set_status`, so that a backend keeps Rust's rule that a child is waited for once.
- `From<PipeWriter> for ChildStdin` and `From<PipeReader>` for the other two.

spool's [`crates/sys`](../crates/sys/README.md) is that backend. It adds `spawn`, `status`, `output`, `wait`, `try_wait`, `kill`, `wait_with_output` and `exec` to std's types as extension traits, over libc. It is proved, with the contracts of the C functions as [axioms](../crates/sys/README.md#the-axioms). Rust's `CommandExt` is the backend's own trait, as std can't take another crate's impl of its trait for its type.

## os::unix

Rust's `os::unix::fs::chroot` and `mkfifo`, in `library/std/src/fs/nodes.rt`, and `os::unix::process::parent_id`, in `os/unix.rt`. They are written as upstream writes `chown` and `process::id`: unconfined, partial and never panicking, with their calls listed in `specs/Allows.antt` (`chroot`, `mknod` and `getppid`). Their calls were already vetted and wrapped in `os::linux`, so the logic and the compiler stay upstream's. `library/std/tests/unix_additions` tests them. It gives `chroot` only paths that it must refuse.

## net

`std::net` is upstream's: addresses, TCP, UDP, `ToSocketAddrs` and a resolver in Rattle, which asks the servers of `/etc/resolv.conf`. The fork adds:

- **What the DNS messages say.** Upstream proved `net/dns/message.rt` safe and free of panics, and that its loops end. The fork gives each of its functions a contract. `specs/System/Dns.antt` has RFC 1035's format: labels, names, compressed names as a relation, questions and records. `specs/System/DnsReading.antt` says what the reader computes, with its limits (8 pointers in a row, 255 bytes of name). `specs/System/Lemmas/Dns.antt` joins the two:
  - names that the reader calls the same are names of the format at those positions, and equal but for the case of ASCII letters (`same_names_are_same`);
  - a name that the reader steps over ends where the format says that it ends (`ends_where_read`), and the reader finds the end of each name of the format (`name_has_end`), so a record's bounds aren't just the reader's own;
  - the name in an answer is the one that was asked, but for the case of ASCII letters, and each address in it is the data of an Internet record of the kind asked for, whose name is that one or one that aliases lead to from it (`answer_is_sound`);
  - the name in a question reads back as the host's labels (`question_round_trip`), and a reply that lists addresses for that name, in full or by a pointer, reads back as just those, in order (`reply_round_trip`).

  The proofs are in `proofs/System/Dns/`, and the loops' invariants in `proofs/Invariants/Dns.antt`. In `message.rt`, `Name::new` now takes the labels one by one (`push_labels`, `first_label`) where it used `split`, with the same result. The fork also fixes two bugs of upstream's reader, for both of which `addresses` now gives `None`, so the answer is `Failed`:
  - An alias's name was read from where its data starts, but not held to end where the data ends. After an alias with no data, the next record's own name was taken for the alias, and its address returned for the name asked.
  - `after_name` stepped over a first byte from `0x40` to `0xbf` as if it were a pointer. RFC 1035 reserves these.
- **Small gaps** ([`GAPS.md`](GAPS.md), item 9): `net/operators.rt` (with contracts), `lang/rust/addresses.rt` and `os::linux::net::TcpStreamExt`. The logic already had the calls of `quickack`, so the compiler stays upstream's.
- **Tests**: `library/std/tests/net` (tables of addresses, TCP and UDP echo servers), `library/std/tests/system/dns/captured.rt` (what a public name server really said, kept as bytes, so the test needs no network) and `malformed.rt` beside it (replies that show the two bugs, and replies about another name), and the look-ups that need no server in `server.rt`.

## Gaps

[`GAPS.md`](GAPS.md) compares the fork with Rust's `env`, `fs`, `path`, `net`, `os::unix` and `time`, and says what an HTTPS client would need. Most of it is there. What is left is mainly what the logic bans: processes (served by `crates/sys`), memory maps (served by `crates/mmap`) and `io_uring`. `set_var` is left out by design. Keep it up to date when a rebase or a fork change moves an item.

## Rebasing onto a newer upstream

```sh
std/fork.sh rebase <upstream commit>     # replays our commits onto it
#   on a conflict: fix the files in out/std-rebase/repo, then
#   git -C out/std-rebase/repo add <files> && git -C out/std-rebase/repo am --continue
#   std/fork.sh rebase --continue
make toolchain                           # bootstraps the new pin (4–6 hours, once per commit, in the store)
make std-test && make test               # then commit std/ and tools/UPSTREAM_COMMIT together
```

`make toolchain` refuses a pin that `std/BASE` doesn't match before it bootstraps anything, so move the pin only this way. `rebase` needs a clean `std/`. It writes our commits to `std/` since the last change of `BASE` (the import, or the last rebase) as a patch series, with `std/fork.sh series DIR`. That is `git format-patch --relative=std` over the vendored paths, so the patches apply to upstream's tree with `git am --directory=rattle`. It makes a sparse clone of upstream in `out/std-rebase/repo`, which borrows the store's objects and fetches the new commit if needed, and replays the series there with `git am -3`. When the series has applied, it copies the vendored paths back into `std/`, with upstream's LICENSE and NOTICE at that commit, and writes the commit to both `BASE` and `tools/UPSTREAM_COMMIT`. It never commits. To give up a rebase, delete `out/std-rebase/`.

After a rebase, also check:

- **the library paths that the compiler names** (above) against the new upstream, and whether upstream now has something that we added;
- **upstream's Bazel rules**, by reading what changed: `git -C .toolchain/rattle diff <old pin> <new pin> -- rattle/bazel`. coil's steps follow them (`rules.bzl`, `proofs.bzl`, `malloc.bzl`, `run_tests.sh`), and nothing asks Bazel any more whether they still do. If a rule changed, change `coil_core` and the recordings in [`crates/coil_plans`](../crates/coil_plans/README.md) by hand;
- **upstream's rules of the tests**: `git -C .toolchain/rattle diff <old pin> <new pin> -- rattle/tests/defs.bzl`. If it changed, `make std-test` stops. Read what changed, make `tools/std-test.sh`, `tools/std-tests.awk` and `coil_core::fork_tests` do the same, and then put the new hash in `tools/std-test.sh`. The reader stops too if a `BUILD.bazel` file has something new, and names it;
- **the formatter**: `tools/format.sh`, which `make toolchain` runs, reads its crates from upstream's `BUILD.bazel` files by their form. It fails if a crate is missing. If that form changed, it has to change too;
- **what a package ships**, in `dist/package.filter`: it leaves out `*.bazel`, `*.bzl` and `model.lock`.

The commit that moves `BASE` becomes the start of the next series. If a rebase squashes or drops our changes, that commit's diff is where they went.

## Nightly

The nightly channel builds upstream's `HEAD`, while the fork is based on the pin. `dist/build-package.sh nightly` runs `std/fork.sh apply <HEAD's checkout> <dir>`. It takes `HEAD`'s vendored paths and applies `std/fork.sh diff` to them with `git apply -3`, in a sparse clone that has the base's blobs, so a change that upstream also touched can merge with three ways. If the patch doesn't apply, the nightly build stops and says so, which is the sign that the fork needs a rebase. It stops too if `HEAD` builds a crate with other options than `crates.toml` has (`std/fork.sh check --source`), or if its Bazel rules that coil's steps follow aren't the base's (`--checkout`), even by a comment: read what changed, as [after a rebase](#rebasing-onto-a-newer-upstream). The library is then proved from nothing, in the package's own work folder. With an unchanged fork the patch is empty and nightly is upstream's library. If the result changes `HEAD`'s logic, nightly gets its own rebuilt compiler.

## Versions

A package's version ends in `.std.<rev>`, `rev` being `std/fork.sh rev`:

- stable: `0.5.0+3237c1496.std.e3b0c4429`;
- nightly: `0.5.0-nightly.20261224+<commit>.std.e3b0c4429`;
- a forced rebuild of the compiler (`SPOOL_STD_REBUILD=1`): either of those, then `.rebuilt`.

`std/fork.sh rev` needs upstream's files at `BASE`. When the store doesn't have them, it clones them there (not bootstrapped), the way `tools/toolchain.sh` would. `SPOOL_DRY_RUN=1 dist/build-package.sh` never clones, and prints `.std.unknown` instead.

`e3b0c4429` is the sha256 of an empty patch, the unchanged fork. The rev depends only on what we changed: the same changes on the same base always give the same rev, whatever else changed in this repository. The package's `VERSION` file has `std=fork`, `std-base=<BASE>`, `std-rev=<rev>` and `compiler=upstream|rebuilt`. The compiler has no `--version`, so `VERSION`, which `spool` shows, is the place to look. `dist/test-package.sh` checks all of this.

## Timings

Measured on 2026-12-26 on the dev machine (24 cores, 30 GiB):

| `make std-test` | Time |
|---|---|
| from an empty `out/std-test` | 6 min 16 s |
| again, with nothing changed | 20 s |
| the same from an empty folder with Bazel, before it went | 8 min 13 s |

`out/std-test` takes 4.2 GB, where Bazel's took 12. A forced rebuild (`SPOOL_STD_REBUILD=1 tools/std-compiler.sh`; upstream's bootstrap given a compiler takes about 45 minutes) is still to be timed, with its compiler's sha256 compared with upstream's. For scale: `tools/dev-toolchain.sh` proves the logic and the library (no `tests/` programs) in about 4 minutes. `std/fork.sh diff`, `rev` and `tree` take about a second each.
