# coil_plans

What coil's plans ([`coil_core`'s build graph](../coil_core/README.md#the-build-graph)) are compared with: seven sample packages, and the steps that upstream's Bazel rules ran for each of coil's commands on them. The library's own crates are compared too, and some of its tests. It is pure, proved Rattle, and only its own tests use it.

| Module | What |
|---|---|
| `fixtures` | The samples: `coil new`'s hello, a library, a library with two binaries and every setting of `[proofs]`, a workspace with a dependency outside it, a package with `proved = false`, and two that call C, one proved with axioms and one not. Also the seven commands compared. |
| `text` | A step as text: its arguments, reservation and outputs, and the inputs that no argument names. A recording has each step once, with the commands that need it. |
| `planned` | coil's plans in that form. |
| `standard` | coil's steps for the library's crates ([`coil internal-std`](../coil/README.md#the-standard-library)), from the settings in `std/crates.toml`, which `recordings/std/crates.toml` links to. |
| `fork` | coil's steps for the tests of the library's fork ([`coil internal-std test`](../coil/README.md#the-standard-library)): of six tests, at least one of each kind, which `recordings/fork/tests.toml` describes. |
| `recordings/` | The recordings, one for each sample, in `std/` one for each crate of the library, and in `fork/` one for each of the six tests, made from Bazel's answers and never from coil's plans. |

`make test` compares coil's plans with the recordings, declared inputs included, and needs no toolchain package.

**The samples' recordings** were made from what `bazel aquery` said of modules that stood for the samples, last at upstream `3237c1496`. Up to 0.4.0, `make coil-e2e` asked real Bazel again. Packages are no Bazel module any more, so nothing does now. After a rebase of upstream that changes `rattle/bazel/`, or a change to the samples, change the recordings by hand from what the rules say, then `coil_core` to match. Never copy coil's own plans into them.

**The library's recordings** were made once, on 2026-12-26, from what `bazel aquery` said of `@rattle//library/...` in this repository's last Bazel build. If a rebase changes how upstream proves its library, change them by hand, with `std/crates.toml`. They have each crate's `Lib.antt` and `lib.rt` alone, since all of its files would be over the limit below. That coil's list of files was Bazel's, for each of the nine crates, was checked once.

**The recordings of the fork's tests** were made the same day from what `bazel aquery` said when `make std-test` still ran Bazel. They have all of each test's files. Upstream proves a program once for each of its variants, from the same inputs, and coil once for all, so the recordings have those steps once. The test `allocator` asks upstream's rules for 4 threads, which changes how it is scheduled but not what is checked. coil doesn't read that setting, so its recording has what the rules give without it.

**What coil leaves out** is in no recording: MIR (`.rtm`) and the crates' baseline objects (`.rto`), but where a test of the library needs them, the `-O3` and whole-program objects of a program that calls no C, and Bazel's copy of a finished executable. Nor is the step that links an image of C: upstream does that with rustc and coil with `cc`, so `crates/coil_e2e` tests it instead. The steps that read the image are compared.

**A recording has to stay under 64 KiB**, since no proof can be generated yet for so long a string. The sample `foreign` asks for its program alone for that reason.
