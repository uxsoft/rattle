# sys

What spool and coil need from the operating system that Rattle's std lacks. std has files, IO, the environment and threads, but **it can't start a process**: there is no `Command`, since its logic doesn't allow the calls, and `os::linux` has no `fork`, `execve`, `wait4` or `kill`. This crate fills that gap by calling libc. A program that uses it is linked by rules_rust's Rust toolchain: by default the host's gnu one, which links glibc dynamically, and for `//dist:linux_musl` (what `dist/build-spool.sh` builds) the musl one, which links musl statically.

Its API is Rust's `std::process` and `std::os::unix::process`, path for path. A later ticket adds `std::process` to our std fork, and then callers move by renaming `sys::` to `std::`.

## What it has

| Module | What | How |
|---|---|---|
| `sys::process` | `Command` (program, args, `env`/`envs`/`env_remove`/`env_clear`, `current_dir`, stdin/stdout/stderr), `Stdio::{inherit, null, piped}`, `status`, `output`, `spawn`; `Child` with `wait`, `try_wait`, `kill`, `id`, `wait_with_output`; `ExitStatus`, `Output`, `ChildStdin`/`ChildStdout`/`ChildStderr` | libc's `posix_spawn` and its file actions and attributes, `waitpid`, `kill`; pipes from std's `io::pipe` |
| `sys::os::unix::process` | `CommandExt::exec`, `ExitStatusExt` (`signal`, `from_raw`, `into_raw`), `execvp` | libc's `execve`, `execvp`, `open`, `dup2`, `chdir`, `pthread_sigmask`, `signal` |
| `sys::process` (re-exported) | `exit`, `abort`, `id`, `ExitCode`, `Termination` | std |
| `sys::env` (re-exported) | all of `std::env`: `args`, `var`, `vars`, `home_dir`, `current_dir`, `temp_dir`, `split_paths`…, and `exit` | std |
| `sys::fs` (re-exported) | all of `std::fs` and `std::os::unix::fs`: `symlink`, `hard_link`, `set_permissions` with `PermissionsExt`, `rename`, `remove_dir_all`… | std |

Defaults follow Rust's. `spawn` and `status` inherit the streams that weren't set. `output` pipes stdout and stderr, gives stdin `/dev/null`, and reads both pipes at once (on two threads) so that a child can't block on a full one. A program without a `/` is looked up in the child's `PATH`: the one that `env` gave it, or else this program's, or else `/usr/local/bin:/bin:/usr/bin`. It must be a regular file with an execute bit. A file without one gives `PermissionDenied` if nothing else matches, as `execvp` does. A relative entry, or an empty one, is taken from this program's working directory and made absolute, so `current_dir` can't change which file runs. If the inherited environment has a name twice, the child gets the first, as `env::var` does. The environment that a child gets is the one this program started with plus the command's changes, since nothing in Rattle changes the environment.

## Processes and signals

`posix_spawn` runs the child in C until its `exec`, so the child never returns to Rattle code. The FFI README forbids that after a `fork` when another thread may hold a lock or be in the allocator. The runtime ignores `SIGPIPE`, and `Signals::new` blocks signals, and a child would inherit both across `exec`. So the spawn attributes reset `SIGPIPE` to its default and empty the signal mask. `exec` and `execvp` do the same in this process before replacing it, and restore both if the exec fails. A disposition belongs to the whole process, so until the exec, another thread's write to a closed pipe would kill the process instead of failing with `EPIPE`, and unblocking delivers any signal that was pending. **Call `exec` and `execvp` while no other thread runs.** The old disposition is restored with `sigaction`, so its flags and mask survive.

`CommandExt::exec` replaces a `Stdio::null()` stream with `/dev/null`, refuses `Stdio::piped()`, and changes to the command's directory first. If the exec then fails, those changes stay.

## Why it isn't proved

The crate calls foreign code, whose contracts are axioms that no proof checks. So it is `proved = False` and has `cc_deps = []`. **No proved crate may depend on it**, and a binary that uses it needs `cc_deps = []` and `proved = False`. Keep it at the leaves. The structs that C keeps opaque (`posix_spawn_file_actions_t`, `posix_spawnattr_t`, `sigset_t`, `struct sigaction`) are declared as buffers larger than musl's and glibc's (80, 336, 128 and 152 bytes in musl), so their exact sizes don't matter. Rattle only zeroes them and passes them to C.

## Tests

`bazel test //crates/sys/...` runs real programs: `/bin/true`, `echo`, `sh -c 'exit 3'`, `cat` and `sleep`. The tests check exit codes and signals, captured stdout and stderr (300 KB on each at once), piped stdin, `/dev/null`, setting, removing and clearing variables, the working directory, a missing program, `kill` and `try_wait`, and that a child starts with no ignored `SIGPIPE` and no blocked signals (from `/proc/self/status`). They also check that a failed `exec` returns its error. A test can't check a successful `exec`, since it would replace the test runner.
