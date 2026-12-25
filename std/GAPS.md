# Gaps in the library, against Rust's std

What our fork of the library ([`FORK.md`](FORK.md)) lacks of Rust's stable `std::{env, fs, path, time, os::unix}`, as real command-line tools meet it, ranked by need. reel (the toolchain manager, still `crates/spool` until its rename) and coil are the yardstick. Audited on 2026-12-24, against the fork at its base [`3237c1496`](BASE) with `process`, `chroot`, `mkfifo` and `parent_id` added.

**Most of it is there.** Upstream's library has far more than its GUIDE's "lacks their rarer methods" suggests, and all of it is proved (safe, and partial where it calls Linux). Where a contract is weaker than it could be, `library/std/README.md` says so, and the limits below cite it.

## What a gap can be

- **Missing**: Linux allows it and the logic has its calls, so it can be written in `library/` and proved, as `process` was.
- **Blocked by the logic**: no Rattle program may make the calls. Upstream's trusted list, `logic/linux/calls/src/Calls.antt`, puts them in `left_out`, each group with a reason, and `logic/linux/generate.sh` writes the calls that remain allowed into the compiler's own runtime (`compiler/backend/runtime/src/calls.rt`). So no `#[system_call]` can name a left-out call, proved or not, an `asm fn` can't make a system call, and a new signature in `logic/linux/signatures` doesn't help. Lifting a ban means vendoring `logic/linux/calls` and `calls.rt`, which changes the compiler (this fork doesn't), arguing with no proof that the compiler's theorem still holds, and a rebuilt compiler (see FORK.md). The alternative is foreign code: a small crate that calls musl, is `proved = False`, and sits at the leaves.
- **By design**: possible, but it would break a contract that the rest of the library relies on.

## Ranked

| # | Item | Kind | Where it stands |
|---|---|---|---|
| 1 | Starting, waiting for, signalling a child; `exec` (`Command::spawn`/`status`/`output`, `Child::wait`/`try_wait`/`kill`, `os::unix::process::CommandExt::exec`) | Blocked: `fork`, `vfork`, `execve`, `execveat` ("The theorem is about one process that runs one program"), `wait4`, `waitid` ("A program starts no child"), `kill` and its kin | std has the types and `Command::prepare` (FORK.md, [process](FORK.md#process)). [`crates/sys`](../crates/sys/README.md) makes the calls through musl. reel and coil use it for every child and for reel's proxies, and lack nothing. A follow-up ticket looks at giving their binaries verdicts that take only `sys`'s foreign contracts as axioms (upstream's `compiler/backend/abi/ffi/README.md`, "With a verdict"). |
| 2 | `env::set_var`, `env::remove_var` | By design | `var`, `var_os`, `vars`, `vars_os` and `var_bytes` (which lends `&'static [u8]`) are proved against the environment that the process started with (`specs/System/Env.antt`, `Started`). A process-wide change would make those contracts false, or turn every reader of a variable into an unproved module. Rust 2024 makes both `unsafe` for a like reason. Change a child's environment with `Command::env`, `envs`, `env_remove` and `env_clear`, which `prepare` hands to the backend. Left open. |
| 3 | `mmap`, `munmap`, `mprotect`, `msync`, `madvise` (memory maps) | Blocked: "The runtime or Linux makes these, for MIR's own operations" and "These name or change the process's pages" | [`crates/mmap`](../crates/mmap/README.md) has `Mmap` and `MmapMut` over musl, unproved. Nothing uses it yet. |
| 4 | `io_uring_setup`, `io_uring_enter`, `io_uring_register` | Blocked: not in the model's list at all | Left open. `epoll`, `poll` and threads are allowed. |
| 5 | `os::unix::fs::chroot`, `os::unix::fs::mkfifo`, `os::unix::process::parent_id` | Missing | **Added** in this fork (`library/std/src/fs/nodes.rt`, `os/unix.rt`), proved, tested by `library/std/tests/unix_additions`. |
| 6 | `File::open_buffered`, `create_buffered`, `Path::normalize_lexically`, `os::unix::fs::DirEntryExt2::file_name_ref`, `thread::sleep_until` | Missing | Unstable in Rust. Left open. |
| 7 | `fs::soft_link` | Missing | Deprecated in Rust for `os::unix::fs::symlink`, which the library has. Left open. |
| 8 | `FileTimes::set_created` | Missing | Only Apple and Windows have it in Rust. Linux can't set a creation time. Left open. |

## Module by module

What Rust's stable API has, and what the library makes of it. "Limits" points to the line of `library/std/README.md` (README) that says more.

### `env`

| Present | Limits |
|---|---|
| `args`, `args_os`, `Args`, `ArgsOs`, `var`, `var_os`, `vars`, `vars_os`, `Vars`, `VarsOs`, `VarError`, `split_paths`, `join_paths`, `SplitPaths`, `JoinPathsError`, `temp_dir`, `consts` | `Args::next` and `Vars::next` may panic on text that isn't UTF-8, so a program that never panics uses `next_bytes` or the `_os` forms (README, IO). A proof can't assume that there is an argument |
| `current_dir`, `set_current_dir`, `current_exe` | A claim on files never allows changing the working directory |
| `home_dir` | Looks a user up only in `/etc/passwd`, and may panic by its contract |
| **Missing**: `set_var`, `remove_var` | Item 2 |

### `fs`

| Present | Limits |
|---|---|
| `read`, `read_to_string`, `write`, `copy` (in the kernel by `copy_file_range`, else by reads; keeps the permissions), `rename`, `remove_file`, `remove_dir`, `remove_dir_all` (follows no link below the path), `create_dir`, `create_dir_all`, `read_dir`, `ReadDir`, `DirEntry`, `exists`, `metadata`, `symlink_metadata`, `read_link`, `hard_link`, `canonicalize`, `set_permissions` | Only unconfined code can drop a `ReadDir` or `DirEntry`. Under a claim, use `File::rename`, `File::create_dir` and their kin (README, "What isn't proved") |
| `File` (`open`, `create`, `create_new`, `options`, `metadata`, `set_len`, `set_permissions`, `sync_all`, `sync_data`, `lock`, `lock_shared`, `try_lock`, `try_lock_shared`, `unlock`, `set_times`, `set_modified`, `try_clone`), `OpenOptions`, `TryLockError` | `open` refuses `O_ASYNC` and `O_DIRECT` in `custom_flags`. `set_times` needs Linux 5.8 |
| `Metadata` (`file_type`, `is_file`, `is_dir`, `is_symlink`, `len`, `permissions`, `modified`, `accessed`, `created`), `FileType`, `Permissions` (`readonly`, `set_readonly`), `FileTimes`, `DirBuilder` | What `File::metadata_of` and `Logged` give, under a claim, has no time of creation |
| **Missing**: `soft_link`, `open_buffered`, `create_buffered`, `FileTimes::set_created` | Items 6–8 |

### `path`

| Present | Limits |
|---|---|
| `Path`, `PathBuf`, `Component`, `Components`, `Ancestors`, `Iter`, `Prefix`, `PrefixComponent`, `Display`, `StripPrefixError`, `MAIN_SEPARATOR`, `MAIN_SEPARATOR_STR`, `is_separator`, `absolute` | `&Path` is the struct `RefPath`, and `AsRef<Path>` the trait `AsPath` (README, IO). Contracts speak of components, but for `file_prefix` |
| Every method of `Path` and `PathBuf`, the file system's included (`exists`, `try_exists`, `is_file`, `is_dir`, `is_symlink`, `metadata`, `symlink_metadata`, `read_dir`, `read_link`, `canonicalize`), and `add_extension`, `with_added_extension` | Nothing says what a `PathBuf` derefs to, so a proof calls `as_path` |
| **Missing**: `normalize_lexically` | Item 6. reel's `spool_core::paths::normalize` does a lexical fold of its own, for paths that may not exist yet |

### `os::unix`

| Present | Limits |
|---|---|
| `fs`: `PermissionsExt`, `MetadataExt` (every field), `FileTypeExt`, `DirEntryExt`, `FileExt` (`read_at`, `write_at`, `read_exact_at`, `write_all_at`), `OpenOptionsExt`, `DirBuilderExt`, `symlink`, `chown`, `fchown`, `lchown`, and the fork's `chroot` and `mkfifo` | Only an unconfined function can call `write_all_at`, and no contract says what it writes |
| `ffi`: `OsStrExt`, `OsStringExt`; `io` (= `os::fd`): `AsFd`, `AsRawFd`, `FromRawFd`, `IntoRawFd`, `OwnedFd`, `BorrowedFd`, `RawFd`; `net`: `UnixStream`, `UnixListener`, `UnixDatagram`, `SocketAddr`, `Incoming`; `prelude` | Dropping an `OwnedFd` or a socket needs an unconfined function |
| `process`: `ExitStatusExt` (the fork's) and `parent_id` (the fork's) | |
| **Blocked**: `process::CommandExt` (`exec`, `pre_exec`, `uid`, `gid`, `process_group`, `arg0`) | Item 1. `sys::os::unix::process::CommandExt` has `exec` |

### `time`

| Present | Limits |
|---|---|
| `Instant`, `SystemTime`, `SystemTimeError`, `UNIX_EPOCH`, `Duration`, `TryFromFloatSecsError`, with every method and the `Add`/`Sub` impls with a `Duration` | `now`, `elapsed` and `sleep` panic if Linux refuses the call, so a program that never panics uses `Instant::try_now`, `SystemTime::try_elapsed` and `try_sleep`. That an `Instant` never goes back is a premise, `NeverGoesBack` |
| Nothing missing | |

## Keeping this up to date

When a rebase moves `BASE`, check upstream's `docs/GUIDE.md` and `docs/REFERENCE.md` ("What is missing") and `Calls.antt`'s `left_out` against this list, and drop what upstream now has. When the fork adds something, move it to the module's table.
