# sys

The calls that spool and coil need and that our std fork can't make: starting a process, waiting for it, signalling it, and replacing the current one with `exec`. Everything else comes from std. Our fork has Rust's `std::process` types (`Command`, `Child`, `ExitStatus`, `Output`, `Stdio`, `ChildStdin`/`ChildStdout`/`ChildStderr`) and `os::unix::process::ExitStatusExt`, and it prepares a command in proved code (`Command::prepare`, see [`std/FORK.md`](../../std/FORK.md#process)). This crate adds the methods that need the calls, over libc: musl in the binaries that we ship, glibc in dev builds. It is proved, but for the contracts of [19 C functions](#the-axioms), which every program above it takes as axioms.

## Why it isn't in std

[`std/GAPS.md`](../../std/GAPS.md) ranks everything that the fork still lacks of Rust's std. Starting processes is the top of that list, and the only part that reel and coil need, which this crate serves.

Upstream's trusted list of system calls, `logic/linux/calls/src/Calls.antt`, leaves out `fork`, `vfork`, `execve` and `execveat` ("The theorem is about one process that runs one program"), `wait4` and `waitid` ("A program starts no child"), and `kill` and its kin. The compiler's runtime is generated from that list (`compiler/backend/runtime/src/calls.rt`), so no Rattle code can make those calls, proved or not, without a change to the compiler and its theorem's assumptions. This crate calls libc instead, and upstream lets a verdict take foreign contracts as axioms.

## What it has

| Item | What | How |
|---|---|---|
| `sys::process::Spawn` | `spawn`, `status` and `output` on `std::process::Command` | std's `Command::prepare`, then libc's `posix_spawn` with file actions and attributes; pipes from std's `io::pipe` |
| `sys::process::ChildExt` | `wait`, `try_wait`, `kill` and `wait_with_output` on `std::process::Child` | `waitpid` and `kill`; the status is kept in the `Child` (`set_status`) |
| `sys::os::unix::process::CommandExt` | `exec` on `std::process::Command` | `prepare`, then `open`, `dup2` and `chdir` from std, and libc's `pthread_sigmask`, `sigaction` and `execve` |

Import the traits to call their methods: `use sys::process::{ChildExt, Spawn};`. The names, signatures and defaults are Rust's. std can't take a trait's impl from another crate for its own type, so `exec` is `sys`'s `CommandExt` and not std's.

Defaults follow Rust's. `spawn` and `status` inherit the streams that weren't set. `output` pipes stdout and stderr, gives stdin `/dev/null`, and reads both pipes at once (on two threads) so that a child can't block on a full one. `wait` twice gives the same status, and `kill` after a wait does nothing, since the id may belong to another process by then. The program's look-up in `PATH`, the environment and the C strings are std's `prepare`: a program without a `/` is looked up in the child's `PATH`, or else in `/usr/local/bin:/bin:/usr/bin`, must be a regular file with an execute bit, and a relative entry is taken from this program's directory.

## Processes and signals

`posix_spawn` runs the child in C until its `exec`, so the child never returns to Rattle code. The FFI README forbids that after a `fork` when another thread may hold a lock or be in the allocator. The runtime ignores `SIGPIPE`, and `Signals::new` blocks signals, and a child would inherit both across `exec`. So the spawn attributes reset `SIGPIPE` to its default and empty the signal mask. `exec` does the same in this process before replacing it, and restores both if the exec fails, with one exception: a function that foreign code installed for `SIGPIPE` isn't put back, since the contract of `sigaction` allows none, and the disposition stays at its default. Rattle's runtime ignores `SIGPIPE`, and spool and coil install no function. A disposition belongs to the whole process, so until the exec, another thread's write to a closed pipe would kill the process instead of failing with `EPIPE`, and unblocking delivers any signal that was pending. **Call `exec` while no other thread runs.** The old disposition, `SIG_DFL` or `SIG_IGN`, is restored with `sigaction`, so its flags and mask survive.

`CommandExt::exec` replaces a `Stdio::null()` stream with `/dev/null`, refuses `Stdio::piped()`, and changes to the command's directory first. If the exec then fails, those changes stay.

**Limits.** A command takes at most 262,143 arguments, its program's name included, and as many variables. That is more than Linux itself takes at the usual stack limit of 8 MiB: the strings and their addresses may fill a quarter of it, which is 233,015 strings if all are empty. Only with a higher `ulimit -s` would Linux take more, up to 699,049. The list isn't longer since it is filled up for each child: next to a list of 65,536, this size adds 0.7 ms to a child's start, and one of 1,048,576 added 4 ms. The longest argument or variable is Linux's own limit, 131,071 bytes. Too much of either fails with `E2BIG`, and too long a path of a program or a directory with `ENAMETOOLONG`, whether Linux says so or `sys`. [Strings](#strings-with-no-raw-pointer) says how it works.

## What is proved, and what is trusted

`sys`, its tests, and `spool`, `coil`, `coil_e2e` and `sha256_sumcheck` above it are proved, so each program gets a verdict: whatever the C functions do, if each keeps its contract, the program has no undefined behavior. It may still panic. The verdict is conditional, and [`axioms.txt`](axioms.txt) is what it assumes: the list of axioms, as the compiler prints it, and then our [`specs/`](specs), as the list only names the definitions that its clauses cite.

A proved binary above this crate says so in its rule, and gets `NAME.verdict.axioms` beside it:

```starlark
rattle_binary(name = "app", axioms = ["sys::libc::*"], cc_deps = [], deps = ["//crates/sys", ..])
```

`//crates/sys:axioms_test`, a part of `make test`, checks that spool and coil each have a verdict, and compares its list and the specs with `axioms.txt`. `dist/`'s `build_static` does that for the binaries that we ship. So nobody changes an import, its contract or a definition of ours that it cites without a change to that file. It doesn't cover what our specs import from the library's logic, such as `length`, nor the code that keeps the [two private structs](#the-axioms) sound.

### The axioms

No proof checks these. They are all in [`src/libc.rt`](src/libc.rt), and what they cite is in [`specs/Lib.antt`](specs/Lib.antt). **Read those two files to know what is trusted.** Each axiom also says that the function returns valid values of its types, writes only through its `&mut`s, and never exits the process unless it is `#[unconfined]`. It says nothing of the system calls that the function makes, as they aren't in the model's trace ([upstream's threat model](https://github.com/anthropics/rattle/blob/main/rattle/docs/THREAT_MODEL_DETAILS.md#with-foreign-code)). None has an `ensures`: the code tests what C answers, and assumes nothing else of it.

| Function | What the contract asks of a caller | Why it holds in musl and glibc |
|---|---|---|
| `posix_spawn` | `path` ends inside its window, and `argv` and `envp` are lists that end inside theirs, of strings that do (`Ends`, `Listed`) | It reads the strings and lists up to their ends. The child runs C until its exec, on a stack of its own, so it never returns to Rattle |
| `posix_spawn_file_actions_init`, `posix_spawnattr_init` | Nothing | They write the struct, which is larger than C's |
| `posix_spawn_file_actions_adddup2`, `_destroy`, `posix_spawnattr_setflags`, `_setsigmask`, `_setsigdefault`, `_destroy` | Nothing, **see below** | They check the numbers that they are given |
| `posix_spawn_file_actions_addopen`, `_addchdir_np` | The path ends inside its bytes; **see below** | They keep a copy of the path, so the argument may go |
| `sigemptyset`, `sigaddset` | Nothing | They write the set. `sigaddset` refuses a number that is no signal |
| `pthread_sigmask` | Nothing. `#[unconfined]`, as a signal that it unblocks may end the process | It reads one set and writes another. It fails if `how` is unknown |
| `sigaction` | The new handler, the struct's first word, is `SIG_DFL` or `SIG_IGN` (`IsNoFunction`). `#[unconfined]` | With no function installed, none of ours can be called from a signal. Linux checks the signal's number |
| `waitpid` | `0 < pid` | It writes only `status`. The rule keeps out groups and "any process", which are safe but never meant |
| `kill` | `0 < pid`. `#[unconfined]`, as the process may be this one | It touches no memory |
| `execve` | As for `posix_spawn`. `#[unconfined]`, as this program ends if it works | It reads the strings and returns only on failure |
| `__errno_location` | Nothing | It gives the address of this thread's `errno`. The result is an atomic, so the axiom claims no fixed value, and it borrows from a local of the caller, so it can't outlive the thread. C has no parameter there, and ignores the register |

**Two structs are trusted by privacy.** `posix_spawn_file_actions_t` and `posix_spawnattr_t` belong to C: musl's file actions hold a list from `malloc`, for one. Of arbitrary bytes, "`adddup2` is safe" is false, and an axiom can't say "bytes that `init` wrote and `destroy` hasn't freed". So these axioms hold of every call that our programs can make, and not of every value of the type:

- `FileActions`, `SpawnAttr` and the imports are private to `libc.rt`;
- only `Actions::new` and `Attributes::new` make one, zeroed and then initialized;
- only the `drop` of `Actions` and `Attributes` destroys one, and that runs once.

No proof checks these three points, so check them by eye when you change that file. Rattle also moves a struct after `init`, which copies its bytes. That is fine in musl and glibc, whose structs hold numbers and pointers to `malloc`ed memory, and never a pointer into themselves. In the same way, only `errno` calls `__errno_location`, and reads the value at once.

### Strings with no raw pointer

C takes a string as an address, and reads to the first NUL. With raw pointers, that would take proofs by hand in separation logic for each caller. [`src/text.rt`](src/text.rt) uses references to arrays instead. A string is the 128 KiB from its start on, a window into one buffer that holds all of the command's strings and then zeros. `argv` and `envp` are lists of 262,144 addresses, filled up with nulls. `ends` and `listed` test at run time that the end is inside the window, and are proved to test just that, which is what the contracts ask for.

### What no verdict covers

- **The executable.** The verdict is about the program's MIR. Libc, the linker, the compiler's adapters between the calling conventions, and everything else in the image are trusted. See upstream's [FFI README](https://github.com/anthropics/rattle/blob/main/rattle/compiler/backend/abi/ffi/README.md#with-a-verdict).
- **What children do**, and what the C functions themselves ask of Linux. The model has one process and doesn't see their calls. It also assumes that no signal arrives but those that the program subscribed to. Each child that ends sends a `SIGCHLD`, which Linux ignores by default, and nothing here installs a handler for it.
- **That the programs do the right thing.** spool and coil are proved safe, not correct. What `*_core` and `sha256` prove is in their READMEs.

## Tests

`bazel test //crates/sys/...` runs real programs: `/bin/true`, `echo`, `env`, `sh -c 'exit 3'`, `cat` and `sleep`. The tests mirror Rust's process tests where they start a child. They check exit codes and signals, captured stdout and stderr (300 KB on each at once), piped stdin, `/dev/null`, setting, removing and clearing variables, the environment captured at spawn, the working directory, a missing program, `kill`, `try_wait`, waiting twice, `wait_with_output`, and that a child starts with no ignored `SIGPIPE` and no blocked signals (from `/proc/self/status`). They also check that a failed `exec` returns its error, `execve`'s own included, and the longest string, a long list, one of each that is too long, and paths that are, and that a failed `exec` leaves the streams and the directory as the command set them. A test can't check a successful `exec`, since it would replace the test runner. What std does without a child (a command's parts, statuses, `prepare`) is tested in the fork, in `std/library/std/tests/process`.
