# CLAUDE.md

spool is a toolchain manager for Anthropic's Rattle (later with `coil`, a project manager). See README.md.

## Rules
- **All project code is Rattle** (`.rt`). Only packaging and install scripts may be POSIX sh or bash. The tests of packaging and installation in `dist/` (`test-package.sh`, `test-init.sh`, `test-e2e.sh`) count as packaging scripts: they build, publish and install packages, and run the installed programs as a user would. So do the scripts that set up and maintain the toolchain that the packages are built from: `tools/` (`toolchain.sh`, `lib.sh`, `std-compiler.sh`, `std-test.sh`, which runs upstream's own Bazel tests of the library fork, and `test-axioms.sh`, which compares the axioms of our verdicts with the reviewed list) and `std/fork.sh`, which vendors upstream's library and rebases it, much as `git` would. None of them is part of a program that we ship. The one exception is `dist/overlay/checked.sh`: upstream's own Bazel script with a small change of ours, which ships in the package's Bazel module and runs in users' builds, where it checks and takes the package's proof results. It goes with that module (`docs/bazel-removal.md`, ticket 24); add no other. Anything that spool or coil does stays in Rattle. The release workflow in `.github/workflows/` may be YAML; it calls `make` targets and the scripts in `dist/` and `tools/`, never Bazel directly. The scripts that publish (`dist/publish-github.sh`, `dist/github.sh`, `dist/release-build.sh`, `dist/stamp-version.sh`, `dist/test-github.sh`, `dist/test-public.sh`, `tools/compiler-artifact.sh`) are packaging scripts too.
- Upstream Rattle is in `.toolchain/rattle`, checked out at `tools/UPSTREAM_COMMIT`. Read it for the docs (`rattle/docs/GUIDE.md`, `rattle/docs/REFERENCE.md`), the rules (`rattle/bazel/rules.bzl`) and examples (`rattle/tests`). Never edit it.
- The library is our fork, in `std/` (upstream's `library/` and `logic/linux/signatures`), which `@rattle` uses through `.toolchain/rattle-std` and the packages ship. Change it there, following `std/FORK.md`: keep fork changes in commits of their own, never rename the library paths or lang items that the compiler names, and run `make std-test` (long) as well as `make test`. Changing the vendored logic costs a rebuilt compiler.
- Never use prebuilt Rattle binaries; the compiler comes from `make toolchain`. The one exception is the compiler artifact that our own `tools/compiler-artifact.sh` built from source and published in this repository's releases: CI, and `make compiler-fetch`, may use it, and the script checks its SHA-256 first. Prebuilts from anyone else, upstream's included, stay forbidden.
- Never commit a stamped version (`dist/stamp-version.sh`): in git, `dist/VERSION` and the `VERSION` constants of spool and coil are the same `MAJOR.MINOR.0`. Never force-push `main`: release numbers count its commits.

## Layout and build
- One crate per `crates/<name>/`: `src/` (code and contracts), `specs/` and `proofs/` (AnTT, only if needed), and `BUILD.bazel` with `rattle_library` or `rattle_binary` from `@rattle//bazel:rules.bzl`, depending on `@rattle//library/std`.
- Tests are `#[test]` functions in the crate, plus a `rattle_test(crate = ":<name>")` rule.
- `bazel` comes from mise: use `make build|run|test|fmt`, or `mise exec -- bazel ...`.
- Before finishing a change, run `make test`. It must pass with proofs checked.

## Proof policy
- Pure crates are **proved** (the default). Never add `proved = False` or `unproved` modules to get past a failing proof; fix the code, the contract or the proof.
- A crate that uses FFI (`extern` blocks, `cc_deps`, `rust_deps`; `[ffi]` in a `Coil.toml`) is one of two kinds. Keep both small, at the leaves.
  - **Proved, with axioms**, as `crates/sys` is: every import's contract is written as an axiom that holds for every call our programs can make, and its README says why. Each binary and `rattle_test` above it lists them (`axioms = ["sys::libc::*"]`, which is `[proofs] axioms` in a `Coil.toml`). `crates/sys/axioms.txt` is the reviewed list, with the specs that it cites, which `make test` checks; never update it without explaining the change in the README. Prefer a missing `ensures` to a doubtful one.
  - **Not proved**, as `crates/mmap` is: `proved = False`, and **no proved crate may depend on it**.
- A `main` that uses `println!` must be `#[unconfined]`. Tests inside a proved crate are proved too, so keep them confined; a test that returns a `u8` passes when it returns 0.
