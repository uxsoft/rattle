# Our fork of Rattle's library

`std/` is our fork of upstream Rattle's library ([anthropics/rattle](https://github.com/anthropics/rattle), `rattle/library/`): `core`, `alloc`, `std`, `os` and the crates beside them, with their specs and proofs. Our toolchain packages ship it in place of upstream's, and this repository's own crates build against it. The fork exists so that we can add what the library lacks (process, more of `fs` and `env`, `net`; tickets 15–17). Until then it is upstream's library, unchanged.

| | |
|---|---|
| Base | upstream [`3237c1496bb7566637d2bacf51c67d8c984d4e56`](https://github.com/anthropics/rattle/commit/3237c1496bb7566637d2bacf51c67d8c984d4e56), in [`BASE`](BASE); always the same as [`tools/UPSTREAM_COMMIT`](../tools/UPSTREAM_COMMIT) |
| Vendored | the paths in [`PATHS`](PATHS), relative to upstream's `rattle/`: `library` and `logic/linux/signatures` |
| License | upstream's Apache-2.0, in [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE); third-party code keeps its own, under `library/third_party/` |
| Tool | [`fork.sh`](fork.sh) |

Everything under `library/` and `logic/` is upstream's, file for file, except where `std/fork.sh diff` shows otherwise. Upstream's relative links inside the library stay links. They all point inside `std/`. Each package carries this file, upstream's license and notice, and `fork.sh diff` as `share/licenses/std-fork/changes.patch`, which is the notice of our changes that Apache-2.0 §4(b) asks for. Mark a file that we change in its header, as upstream marks the files that it adapts.

## How it fits together

- **This repository.** `make toolchain` (`tools/toolchain.sh`) bootstraps upstream at the pin as before, then makes `.toolchain/rattle-std` with `std/fork.sh tree`. That is a tree of links to the upstream checkout in the store, in which `rattle/library` and `rattle/logic/linux/signatures` link to `std/`. `MODULE.bazel` points `@rattle` there, so `make build` and `make test` build our crates against the fork. Upstream's own checkout stays where it was, `.toolchain/rattle`, and is never edited. `.bazelignore` keeps `std/` out of this module: its BUILD files belong to upstream's. `make std-tree` makes the tree again on its own.
- **Packages.** `dist/build-package.sh` makes the same tree in `out/work/<package>/tree` and copies the module root from it, so `share/rattle/library/` and `share/rattle/logic/linux/signatures/` are the fork's. It builds the prebuilt library (`lib/rattle/*.rti` and the rest) and records the proof results from those files. See [Versions](#versions) for how the package is marked.
- **Tests.** `make std-test` (`tools/std-test.sh`) proves and tests the fork as upstream does its own library: `bazel test --define checked=off //library/... //bazel:checked_logic //bazel:checked_linux_logic`, in the tree in `out/std-test/root`. See [Timings](#timings).

## The compiler and the library

The compiler is the one that the bootstrap built at the pin, as long as the fork leaves the logic alone. We checked this in upstream at the base. It holds:

- **Hashes of the logic.** Upstream's `bootstrap/steps.sh` (`hash_logic`) writes the hash of every library of the logic in `compiler_logic` and `stated_logic` (`rattle/bazel/BUILD.bazel`) into the compiler (`build/compiler/proving/logic-hashes`). That includes `logic/linux/signatures` and the call table. `compiler/proving/known-logic` refuses any other logic (`NotAsBuilt`). So **a change to `library/` needs no new compiler**. A change to a vendored path of the logic, such as a new system call's signature, needs a compiler built with that logic.
- **Some library paths, by name**, besides the `#[lang = "…"]` items that it reads from the library: for example `core::marker::Sized`, `core::mem::drop`, `core::mem::maybe_uninit::MaybeUninit`, `core::panicking::Location`, `alloc::alloc::`, `std::lang::rust::prelude`, `std::prelude::unconfined`, `std::string`, `std::rc::object::RcDyn`, `std::sync::arc::object::ArcDyn` and `os::thread_local::{lend,destroy,destroy_all}`. `grep -rhoE '"(core|alloc|std|os)::[A-Za-z_:]+"' compiler` in upstream lists them. **Never rename or move these, or a lang item.** Doing so would need a change to the compiler, which this fork doesn't make.
- Nothing else of the library. The compiler is itself a Rattle program built with upstream's `std`, but that doesn't matter to the programs that it builds.

When the fork's logic differs from upstream's (`std/fork.sh logic-changed`), `tools/std-compiler.sh` builds a compiler for it. It takes a shared clone of the bootstrapped checkout, puts the fork's vendored logic over it, and runs upstream's `./bootstrap.sh <upstream's build/rattle>`, which starts from the compiler that it is given. That takes about 45 minutes, not the 4–6 hours of a full bootstrap. The result stays in the store, `$SPOOL_STORE/std/<commit>-<key>/`, keyed on the sha256 of the vendored logic, so each change of the logic is built once. `make toolchain`, `make std-test` and `dist/build-package.sh` all call it when needed, and then use its `rattle/build`. The package's `VERSION` says `compiler=rebuilt`. The package still ships upstream's `bin/antt`, never the rebuild's. AnTT has no logic built in, and a bootstrap that is given a compiler builds AnTT without LTO and with 16 codegen units, which would slow every proof. The proof results that it ships are keyed on that compiler, as `checked.sh` keys every result on the compiler's sha256. `SPOOL_STD_REBUILD=1` forces the rebuild with the unchanged logic, to test this path (see [Timings](#timings)). A package built that way gets `.rebuilt` at the end of its version, so it never takes the name of the usual package, and `dist/test-e2e.sh` keys its cache on the variable too.

## Working on the fork

1. Edit `std/library/` (or `std/logic/linux/signatures/`). A new system call goes in the signatures, and then `std/library/std/generate-linux.sh` writes its wrapper, as upstream's README explains. That script finds the signatures at `../../logic/linux/signatures`, which is `std/logic/linux/signatures`. Run it with antt on the PATH: `PATH=$PWD/.toolchain/rattle/rattle/build/cargo/release:$PATH std/library/std/generate-linux.sh`.
2. To vendor another upstream path, add it to `PATHS` and copy it from the checkout at `BASE` unchanged. Commit that alone, so that its diff stays empty. A path under `logic/` that the compiler hashes makes every change to it cost a rebuilt compiler.
3. Run `make std-tree` if a new path was added, then `make std-test` and `make test`.
4. Build a package with `make dist` and test it (`make dist-test`, `make dist-e2e`). Keep each change of the fork in commits of its own that touch only `std/`, with a message that says what it adds, since those commits are the patch series that a rebase replays.

`std/fork.sh diff` shows everything that we changed, as one patch against upstream at `BASE`. `std/fork.sh rev` is the first 9 hex digits of its sha256, which the package's version carries. `std/fork.sh check` checks that `BASE` is the pin and that every vendored path is there.

## Rebasing onto a newer upstream

```sh
std/fork.sh rebase <upstream commit>     # replays our commits onto it
#   on a conflict: fix the files in out/std-rebase/repo, then
#   git -C out/std-rebase/repo add <files> && git -C out/std-rebase/repo am --continue
#   std/fork.sh rebase --continue
make toolchain                           # bootstraps the new pin (4–6 hours, once per commit, in the store)
make std-test && make test               # then commit std/ and tools/UPSTREAM_COMMIT together
```

`make toolchain` refuses a pin that `std/BASE` doesn't match before it bootstraps anything, so move the pin only this way. `rebase` needs a clean `std/`. It writes our commits to `std/` since the last change of `BASE` (the import, or the last rebase) as a patch series, with `std/fork.sh series DIR`. That is `git format-patch --relative=std` over the vendored paths, so the patches apply to upstream's tree with `git am --directory=rattle`. It makes a sparse clone of upstream in `out/std-rebase/repo`, which borrows the store's objects and fetches the new commit if needed, and replays the series there with `git am -3`. When the series has applied, it copies the vendored paths back into `std/`, with upstream's LICENSE and NOTICE at that commit, and writes the commit to both `BASE` and `tools/UPSTREAM_COMMIT`. It never commits. To give up a rebase, delete `out/std-rebase/`. After a rebase, check the list of library paths that the compiler names (above) against the new upstream, and whether upstream now has something that we added.

The commit that moves `BASE` becomes the start of the next series. If a rebase squashes or drops our changes, that commit's diff is where they went.

## Nightly

The nightly channel builds upstream's `HEAD`, while the fork is based on the pin. `dist/build-package.sh nightly` runs `std/fork.sh apply <HEAD's checkout> <dir>`. It takes `HEAD`'s vendored paths and applies `std/fork.sh diff` to them with `git apply -3`, in a sparse clone that has the base's blobs, so a change that upstream also touched can merge with three ways. If the patch doesn't apply, the nightly build stops and says so, which is the sign that the fork needs a rebase. With an unchanged fork the patch is empty and nightly is upstream's library. If the result changes `HEAD`'s logic, nightly gets its own rebuilt compiler.

## Versions

A package's version ends in `.std.<rev>`, `rev` being `std/fork.sh rev`:

- stable: `0.1.3+3237c1496.std.e3b0c4429`;
- nightly: `0.1.3-nightly.20261224+<commit>.std.e3b0c4429`;
- a forced rebuild of the compiler (`SPOOL_STD_REBUILD=1`): either of those, then `.rebuilt`.

`std/fork.sh rev` needs upstream's files at `BASE`. When the store doesn't have them, it clones them there (not bootstrapped), the way `tools/toolchain.sh` would. `SPOOL_DRY_RUN=1 dist/build-package.sh` never clones, and prints `.std.unknown` instead.

`e3b0c4429` is the sha256 of an empty patch, the unchanged fork. The rev depends only on what we changed: the same changes on the same base always give the same rev, whatever else changed in this repository. The package's `VERSION` file has `std=fork`, `std-base=<BASE>`, `std-rev=<rev>` and `compiler=upstream|rebuilt`. The compiler has no `--version`, so `VERSION`, which `spool` shows, is the place to look. `dist/test-package.sh` checks all of this.

## Timings

Not measured yet. The first `make std-test` (2026-12-24, from an empty output base) ran out of disk after 1.9 GB of its own output, with 53 of 233 tests done, so its full time is still to be recorded here, together with a forced rebuild (`SPOOL_STD_REBUILD=1 tools/std-compiler.sh`; upstream's bootstrap given a compiler takes about 45 minutes) and its compiler's sha256 compared with upstream's. For scale: `dist/build-package.sh` proves the logic and the library (no `tests/` programs) in about 4 minutes on the dev machine (24 cores, 30 GiB). `make std-test` also builds and runs every crate's tests, so expect more. `std/fork.sh diff`, `rev` and `tree` take about a second each.
