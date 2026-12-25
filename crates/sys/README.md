# sys

The calls that spool and coil need and that our std fork can't make: starting a process, waiting for it, signalling it, and replacing the current one with `exec`. Everything else comes from std. Our fork has Rust's `std::process` types (`Command`, `Child`, `ExitStatus`, `Output`, `Stdio`, `ChildStdin`/`ChildStdout`/`ChildStderr`) and `os::unix::process::ExitStatusExt`, and it prepares a command in proved code (`Command::prepare`, see [`std/FORK.md`](../../std/FORK.md#process)). This crate adds the methods that need the calls, over musl.

## Why it isn't in std

[`std/GAPS.md`](../../std/GAPS.md) ranks everything that the fork still lacks of Rust's std. Starting processes is the top of that list, and the only part that reel and coil need, which this crate serves.

Upstream's trusted list of system calls, `logic/linux/calls/src/Calls.antt`, leaves out `fork`, `vfork`, `execve` and `execveat` ("The theorem is about one process that runs one program"), `wait4` and `waitid` ("A program starts no child"), and `kill` and its kin. The compiler's runtime is generated from that list (`compiler/backend/runtime/src/calls.rt`), so no Rattle code can make those calls, proved or not, without a change to the compiler and its theorem's assumptions. This crate calls libc instead.

## What it has

| Item | What | How |
|---|---|---|
| `sys::process::Spawn` | `spawn`, `status` and `output` on `std::process::Command` | std's `Command::prepare`, then musl's `posix_spawn` with file actions and attributes; pipes from std's `io::pipe` |
| `sys::process::ChildExt` | `wait`, `try_wait`, `kill` and `wait_with_output` on `std::process::Child` | `waitpid` and `kill`; the status is kept in the `Child` (`set_status`) |
| `sys::os::unix::process::CommandExt` | `exec` on `std::process::Command` | `prepare`, then `open`, `dup2`, `chdir`, `pthread_sigmask`, `sigaction` and `execve` |

Import the traits to call their methods: `use sys::process::{ChildExt, Spawn};`. The names, signatures and defaults are Rust's. std can't take a trait's impl from another crate for its own type, so `exec` is `sys`'s `CommandExt` and not std's.

Defaults follow Rust's. `spawn` and `status` inherit the streams that weren't set. `output` pipes stdout and stderr, gives stdin `/dev/null`, and reads both pipes at once (on two threads) so that a child can't block on a full one. `wait` twice gives the same status, and `kill` after a wait does nothing, since the id may belong to another process by then. The program's look-up in `PATH`, the environment and the C strings are std's `prepare`: a program without a `/` is looked up in the child's `PATH`, or else in `/usr/local/bin:/bin:/usr/bin`, must be a regular file with an execute bit, and a relative entry is taken from this program's directory.

## Processes and signals

`posix_spawn` runs the child in C until its `exec`, so the child never returns to Rattle code. The FFI README forbids that after a `fork` when another thread may hold a lock or be in the allocator. The runtime ignores `SIGPIPE`, and `Signals::new` blocks signals, and a child would inherit both across `exec`. So the spawn attributes reset `SIGPIPE` to its default and empty the signal mask. `exec` does the same in this process before replacing it, and restores both if the exec fails. A disposition belongs to the whole process, so until the exec, another thread's write to a closed pipe would kill the process instead of failing with `EPIPE`, and unblocking delivers any signal that was pending. **Call `exec` while no other thread runs.** The old disposition is restored with `sigaction`, so its flags and mask survive.

`CommandExt::exec` replaces a `Stdio::null()` stream with `/dev/null`, refuses `Stdio::piped()`, and changes to the command's directory first. If the exec then fails, those changes stay.

## Why it isn't proved

The crate calls foreign code, whose contracts are axioms that no proof checks. So it is `proved = False` and has `cc_deps = []`. **No proved crate may depend on it**, and a binary that uses it needs `cc_deps = []` and `proved = False`. Keep it at the leaves. The structs that C keeps opaque (`posix_spawn_file_actions_t`, `posix_spawnattr_t`, `sigset_t`, `struct sigaction`) are declared as buffers larger than musl's and glibc's (80, 336, 128 and 152 bytes in musl), so their exact sizes don't matter. Rattle only zeroes them and passes them to C.

## Tests

`bazel test //crates/sys/...` runs real programs: `/bin/true`, `echo`, `env`, `sh -c 'exit 3'`, `cat` and `sleep`. The tests mirror Rust's process tests where they start a child. They check exit codes and signals, captured stdout and stderr (300 KB on each at once), piped stdin, `/dev/null`, setting, removing and clearing variables, the environment captured at spawn, the working directory, a missing program, `kill`, `try_wait`, waiting twice, `wait_with_output`, and that a child starts with no ignored `SIGPIPE` and no blocked signals (from `/proc/self/status`). They also check that a failed `exec` returns its error. A test can't check a successful `exec`, since it would replace the test runner. What std does without a child (a command's parts, statuses, `prepare`) is tested in the fork, in `std/library/std/tests/process`.
