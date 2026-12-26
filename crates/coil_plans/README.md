# coil_plans

What coil's plans ([`coil_core`'s build graph](../coil_core/README.md#the-build-graph)) are compared with: seven sample packages, and the steps that upstream's Bazel rules run for each of coil's commands on them. The library's own crates are compared too. It is pure, proved Rattle, and only tests use it. What asks Bazel goes with ticket 24 of [Bazel's removal](../../docs/bazel-removal.md#tickets).

| Module | What |
|---|---|
| `fixtures` | The samples: `coil new`'s hello, a library, a library with two binaries and every setting of `[proofs]`, a workspace with a dependency outside it, a package with `proved = false`, and two that call C, one proved with axioms and one not. Also the seven commands compared. |
| `text` | A step as text: its arguments, reservation and outputs, and the inputs that no argument names. A recording has each step once, with the commands that need it. |
| `planned` | coil's plans in that form. |
| `standard` | coil's steps for the library's crates ([`coil internal-std`](../coil/README.md#the-standard-library)), from the settings in `std/crates.toml`, which `recordings/std/crates.toml` links to. |
| `aquery` | What `bazel aquery` prints in that form, with Bazel's paths turned into coil's. |
| `generator` | The Bazel module of a sample: its `MODULE.bazel`, `.bazelrc`, `BUILD.bazel` files and links. coil itself built with such a module up to 0.3.0. |
| `recordings/` | The recordings, one for each sample and, in `std/`, one for each crate of the library, made from Bazel's answers and never from coil's plans. |

**Two tests share the recordings.** `make test` compares coil's plans with them, declared inputs included, and needs no toolchain package. `make coil-e2e` asks real Bazel again, and fails if upstream's rules now do something else.

**To record again**, after a rebase of upstream or a change to the samples:

```sh
COIL_E2E_RECORDINGS=$PWD/crates/coil_plans/src/recordings make coil-e2e TOOLCHAIN=<unpacked toolchain package>
```

It fails for each recording that it writes. Read the difference before you keep it, then change `coil_core` to match.

**The library's recordings** were made once, on 2026-12-26, from what `bazel aquery` said of `@rattle//library/...` in this repository's last Bazel build, and nothing asks Bazel for them again. If a rebase changes how upstream proves its library, change them by hand, with `std/crates.toml`. They have each crate's `Lib.antt` and `lib.rt` alone, since all of its files would be over the limit below. That coil's list of files was Bazel's, for each of the nine crates, was checked once.

**What coil leaves out** is in no recording: MIR (`.rtm`), the crates' baseline objects (`.rto`), the `-O3` and whole-program objects of a program that calls no C, and Bazel's copy of a finished executable. Nor is the step that links an image of C: upstream does that with rustc and coil with `cc`, so `crates/coil_e2e` tests it instead. The steps that read the image are compared.

**A recording has to stay under 64 KiB**, since no proof can be generated yet for so long a string. The sample `foreign` asks for its program alone for that reason.
