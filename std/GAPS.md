# Gaps in the library, against Rust's std

What our fork of the library ([`FORK.md`](FORK.md)) lacks of Rust's stable `std::{env, fs, path, net, time, os::unix}`, as real command-line tools meet it, ranked by need. reel (the toolchain manager, still `crates/spool` until its rename) and coil are the yardstick. Audited on 2026-12-24, against the fork at its base [`3237c1496`](BASE) with `process`, `chroot`, `mkfifo` and `parent_id` added; `net` on 2026-12-25. What an HTTPS client would need beyond std is [at the end](#what-an-https-client-needs-next).

**Most of it is there.** Upstream's library has far more than its GUIDE's "lacks their rarer methods" suggests, and all of it is proved (safe, and partial where it calls Linux). Where a contract is weaker than it could be, `library/std/README.md` says so, and the limits below cite it.

## What a gap can be

- **Missing**: Linux allows it and the logic has its calls, so it can be written in `library/` and proved, as `process` was.
- **Blocked by the logic**: no Rattle program may make the calls. Upstream's trusted list, `logic/linux/calls/src/Calls.antt`, puts them in `left_out`, each group with a reason, and `logic/linux/generate.sh` writes the calls that remain allowed into the compiler's own runtime (`compiler/backend/runtime/src/calls.rt`). So no `#[system_call]` can name a left-out call, proved or not, an `asm fn` can't make a system call, and a new signature in `logic/linux/signatures` doesn't help. Lifting a ban means vendoring `logic/linux/calls` and `calls.rt`, which changes the compiler (this fork doesn't), arguing with no proof that the compiler's theorem still holds, and a rebuilt compiler (see FORK.md). The alternative is foreign code: a small crate that calls libc and sits at the leaves. It is either proved, with its imports' contracts as axioms of every program above it, as `crates/sys` is, or `proved = False`.
- **By design**: possible, but it would break a contract that the rest of the library relies on.

## Ranked

| # | Item | Kind | Where it stands |
|---|---|---|---|
| 1 | Starting, waiting for, signalling a child; `exec` (`Command::spawn`/`status`/`output`, `Child::wait`/`try_wait`/`kill`, `os::unix::process::CommandExt::exec`) | Blocked: `fork`, `vfork`, `execve`, `execveat` ("The theorem is about one process that runs one program"), `wait4`, `waitid` ("A program starts no child"), `kill` and its kin | std has the types and `Command::prepare` (FORK.md, [process](FORK.md#process)). [`crates/sys`](../crates/sys/README.md) makes the calls through libc. reel and coil use it for every child and for reel's proxies, and lack nothing. It is proved, and so are their binaries, whose verdicts take only the contracts of its 19 C functions as axioms ([the list, and why each holds](../crates/sys/README.md#the-axioms)). |
| 2 | `env::set_var`, `env::remove_var` | By design | `var`, `var_os`, `vars`, `vars_os` and `var_bytes` (which lends `&'static [u8]`) are proved against the environment that the process started with (`specs/System/Env.antt`, `Started`). A process-wide change would make those contracts false, or turn every reader of a variable into an unproved module. Rust 2024 makes both `unsafe` for a like reason. Change a child's environment with `Command::env`, `envs`, `env_remove` and `env_clear`, which `prepare` hands to the backend. Left open. |
| 3 | `mmap`, `munmap`, `mprotect`, `msync`, `madvise` (memory maps) | Blocked: "The runtime or Linux makes these, for MIR's own operations" and "These name or change the process's pages" | [`crates/mmap`](../crates/mmap/README.md) has `Mmap` and `MmapMut` over musl, unproved. Nothing uses it yet. |
| 4 | `io_uring_setup`, `io_uring_enter`, `io_uring_register` | Blocked: not in the model's list at all | Left open. `epoll`, `poll` and threads are allowed. |
| 5 | `os::unix::fs::chroot`, `os::unix::fs::mkfifo`, `os::unix::process::parent_id` | Missing | **Added** in this fork (`library/std/src/fs/nodes.rt`, `os/unix.rt`), proved, tested by `library/std/tests/unix_additions`. |
| 6 | `File::open_buffered`, `create_buffered`, `Path::normalize_lexically`, `os::unix::fs::DirEntryExt2::file_name_ref`, `thread::sleep_until` | Missing | Unstable in Rust. Left open. |
| 7 | `fs::soft_link` | Missing | Deprecated in Rust for `os::unix::fs::symlink`, which the library has. Left open. |
| 8 | `FileTimes::set_created` | Missing | Only Apple and Windows have it in Rust. Linux can't set a creation time. Left open. |
| 9 | `IpAddr` against `Ipv4Addr` and `Ipv6Addr` (`==`, `<`), `&`, `\|` and `!` on references to addresses, `&=`, `\|=`, `os::linux::net::TcpStreamExt` (`quickack`, `set_quickack`) | Missing | **Added** in this fork (`library/std/src/net/operators.rt`, `lang/rust/addresses.rt`, `os/linux/net.rt`), tested by `library/std/tests/net`. |
| 10 | `TcpListener::only_v6`, `set_only_v6` | Missing | Deprecated in Rust, where they do nothing useful once a socket is bound. Left open. |
| 11 | `TcpStream::linger`, `set_linger`, `TcpListener::into_incoming`, `TcpStreamExt::set_deferaccept`, `UnixStream::peer_cred`, `IpAddr::is_global` and its kin | Missing | Unstable in Rust. The logic has the calls for `linger`, keep-alive and `peercred`, so a tool that needs one can have it. Left open. |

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

### `net`

The module is upstream's, resolver included. The fork specified and proved its DNS messages ([FORK.md](FORK.md#net)).

| Present | Limits |
|---|---|
| `IpAddr`, `Ipv4Addr`, `Ipv6Addr`, `SocketAddr`, `SocketAddrV4`, `SocketAddrV6`, `AddrParseError`, with every stable method and conversion | Proved: what each type parses and shows, and that what is shown reads back. `IpAddr` is compared with an address of one version only in the Rust dialect, since the laws of `cmp`'s own traits need one type on both sides |
| `TcpStream`, `TcpListener`, `Incoming`, `UdpSocket`, `Shutdown`, with multicast, timeouts, `nodelay`, `ttl` and the conversions to and from descriptors | Only an unconfined function can use a socket, or drop one. No contract says what is sent or received. `connect` tries the addresses one after the other, each until Linux gives up on it, so a host with a dead address is slow: `connect_timeout` takes one address |
| `ToSocketAddrs`, for every type that has it in Rust | A host's name comes from `/etc/hosts`, else from the servers in `/etc/resolv.conf`, `A` and `AAAA` together. IPv4 addresses come first, and aren't sorted as RFC 6724 has it. No `nsswitch.conf`, so no mDNS or LDAP, no cache, no EDNS (an answer over 512 bytes is asked for again over TCP) and no DNSSEC |
| `net::dns` (not in Rust): `Resolver` and its messages, for a program that chooses its own servers | The messages are proved against RFC 1035's format. The exchange with a server, and the reading of `resolv.conf` and `/etc/hosts`, are only proved safe |
| **Missing**: `only_v6`, `set_only_v6` | Item 10 |

The path of `/etc/hosts` is fixed, so a test meets only the test machine's own file: `library/std/tests/system/dns/server.rt` looks up `localhost`, says that it has some address, and nothing else. The servers can be set, and that test makes up its own.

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

## What an HTTPS client needs next

reel and coil download through `curl`, a child process. To replace it, a client needs all of the following on top of std. None of it belongs in std, so each would be a crate of ours.

**What there is**: TCP with timeouts and the resolver (`net`), random bytes for keys and nonces (`HashMap`'s keys and the resolver take theirs from `getrandom`, through `os::linux`), the clock that a certificate's dates are checked against (`SystemTime`), and SHA-256, proved ([`crates/sha256`](../crates/sha256/README.md)).

**What is missing**, in the order in which it would be built:

1. **HMAC, HKDF and SHA-384.** HKDF over SHA-256 is all that the one mandatory cipher suite of TLS 1.3 needs. SHA-384 is for `TLS_AES_256_GCM_SHA384`, and for many CAs' signatures.
2. **An AEAD**: AES-128-GCM, which every TLS 1.3 server must have, and ChaCha20-Poly1305, which is easier to write in constant time without the CPU's AES instructions.
3. **Key exchange**: X25519, and P-256, which servers must have.
4. **Checking signatures**: ECDSA over P-256 and P-384, and RSA (PKCS#1 v1.5 in certificates, PSS in the handshake). A client never signs, so only public values are involved.
5. **X.509**: a DER reader, then certificates, and their checks: the chain up to a trusted root, the dates, the host's name against the alternative names (wildcards included), basic constraints, key usage and name constraints. Revocation would come later.
6. **The trust store**: the system's bundle of roots (`/etc/ssl/certs/ca-certificates.crt` and the other places where distributions keep it, `SSL_CERT_FILE`), in PEM, so base64 too.
7. **TLS 1.3**: the record layer and the client's handshake, with SNI and ALPN. TLS 1.2 only if a server that we need lacks 1.3.
8. **HTTP/1.1**: requests, chunked bodies and lengths, redirects, proxies (`https_proxy`, `CONNECT`), resuming with ranges, and timeouts for the whole transfer.

Two things make this more than its size. Code that handles secrets (2 and 3) must take the same time whatever they are, and nothing in Rattle's contracts speaks of time, so a proof that the result is right doesn't cover it. And a mistake in 5 leaves everything working while it checks nothing, so its contracts matter most: they would say what an accepted chain is.

**The alternative** is a leaf crate over a C library (such as BearSSL, mbedTLS or OpenSSL), like `crates/sys`: small, quick to write, with contracts that nothing checks, and as trusted as `curl` is now. It would drop the need for a `curl` on the machine, but it would link the C library into our binaries and prove nothing about it. As long as downloads are checked against the manifest's sha256 with proved code, TLS protects the manifest, and `curl` serves that as well.

## Keeping this up to date

When a rebase moves `BASE`, check upstream's `docs/GUIDE.md` and `docs/REFERENCE.md` ("What is missing") and `Calls.antt`'s `left_out` against this list, and drop what upstream now has. When the fork adds something, move it to the module's table.
