# .NET's standard library against ours

.NET has one of the fullest standard libraries there is. This compares it with what Rattle programs have, and says which of its features we add to our [fork of the library](../std/FORK.md), in which ticket, and how. Checked on 2026-12-27 against the library folders of [dotnet/runtime](https://github.com/dotnet/runtime/tree/main/src/libraries) (`System.*` and `Microsoft.Extensions.*`), the notes on what .NET 10 and 11 added, and the fork at its base [`3237c1496`](../std/BASE). [`std/GAPS.md`](../std/GAPS.md) does the same against Rust's std.

## Decisions

The user decided on 2026-12-27:

- **Scope:** the features of priority 1 and 2 [below](#candidates). Those of priority 3 have no ticket.
- **Where:** in `std` itself, as modules of the fork, and not in crates beside it.
- **Proofs:** full functional correctness, and not just freedom from panics.
- **API:** Rust's style. .NET gives the features; names and shapes follow Rust's std and its well-known crates.

## Rules for each ticket

- **New files only.** A feature is a module of its own under `std/library/std/src/`, with its own files in `specs/`, `proofs/` and `tests/`. Upstream's files get little more than a `mod` line, so that rebases stay easy. Never rename library paths or lang items that the compiler names. Commits that touch `std/` touch nothing else, and `std/FORK.md` gets a section.
- **Meaning first.** Specify the format or algorithm in AnTT, or as a small reference implementation that contracts use through `twin`, as upstream's `examples/zlib` does. State the contracts against that.
- **IO stays thin.** Write a protocol as a pure state machine, proved in full, below a thin layer that makes the calls. No contract can say what a socket receives, how threads are scheduled or how long code takes. There, "full correctness" covers the pure part, and the docs say what is left to tests.
- **No foreign code in `std`**, no new axioms, and no `unproved` modules.
- **Don't weaken a proof silently.** If a property turns out too costly, propose a split, or ask.
- **Done when** `make std-test` and `make test` pass.

**The risk is `std`'s size.** Upstream says that a crate of 3,000 generated functions uses over half of AnTT's step limit (`docs/REFERENCE.md`, "What is missing"), and every module makes `std` slower to prove. The modules can't be crates below `std` that it exports again, as `alloc` is, if they use `String`, which `std` itself defines. So ticket 26 measures this before the others start, and asks the user if `std` can't hold them all.

**`crates/sys` is the exception to "in `std`".** It calls C, so in `std` its linking and its axioms could reach projects that never start a process. Ticket 27 recommends to ship it as a crate of its own.

## Already covered

| .NET | Rattle today |
|---|---|
| `String`, `StringBuilder`, `Span`, `Memory`, `Array`, formatting, parsing, UTF-8 and UTF-16 | `core` and `std` |
| `List`, `Dictionary`, `HashSet`, `SortedDictionary`, `SortedSet`, `Queue`, `Stack`, `LinkedList`, `PriorityQueue` | `Vec`, `HashMap`, `HashSet`, `BTreeMap`, `BTreeSet`, `VecDeque`, `LinkedList`, `BinaryHeap` |
| The core of LINQ (`Select`, `Where`, `Zip`, `Aggregate`) | `Iterator` |
| `File`, `Directory`, `Path`, `Stream`, `FileStream`, `BufferedStream`, anonymous pipes, `Environment` | `fs`, `path`, `io`, `env` |
| `Socket`, `TcpClient`, `UdpClient`, `IPAddress`, `Dns`, Unix sockets | `net`, `os::unix::net` |
| `Thread`, `Monitor`, `ReaderWriterLockSlim`, `Barrier`, `Lazy`, `ThreadLocal`, `Interlocked` | `thread`, `sync` |
| `TimeSpan`, `Stopwatch` | `Duration`, `Instant` |
| `Math`, `BitOperations`, `Int128`, `Vector<T>` | `num`, `simd` |
| `PosixSignalRegistration` | `signal::Signals` |
| `Process` | `std::process` with [`crates/sys`](../crates/sys/README.md), which only this repository can use so far |
| `SHA256`, `MemoryMappedFile` | [`crates/sha256`](../crates/sha256/README.md), and [`crates/mmap`](../crates/mmap/README.md), which isn't proved |

Not in .NET's library, but here: SemVer ([`crates/semver`](../crates/semver/README.md)) and TOML ([`crates/toml`](../crates/toml/README.md)).

## Candidates

**P** is the priority, 1 first. **Size** is S, M, L or XL, which means several tickets.

| # | Feature (.NET) | P | Size | Ticket | Notes |
|---|---|---|---|---|---|
| | **Foundation** | | | | |
| 1 | Libraries that users can reach, and starting processes (`Process.Start`) | 1 | M | 26, 27 | coil can't depend on a member of a git workspace, and packages ship only the library |
| | **Text and data** | | | | |
| 2 | JSON (`Text.Json`) | 1 | L | 33, 34 | `macro_rules!` can write derives, so it needs no reflection |
| 3 | Base64, Base64Url, hex (`Convert`, `Buffers.Text`) | 1 | S | 28 | |
| 4 | URIs, and percent, query and HTML encoding (`Uri`, `WebUtility`) | 1 | M | 35 | HTTP needs it |
| 5 | Regular expressions (`Text.RegularExpressions`) | 1 | L | 36, 37 | Linear time, like `RegexOptions.NonBacktracking`. No backreferences |
| 6 | Globs and directory walks (`FileSystemGlobbing`, `EnumerateFiles`), temporary files | 2 | S | 45 | |
| 7 | XML (`Xml.ReaderWriter`, `Xml.XDocument`) | 3 | L | | |
| 8 | Unicode normalization, graphemes, legacy encodings (`Normalize`, `StringInfo`, `CodePages`) | 3 | M | | |
| 9 | CBOR (`Formats.Cbor`) | 3 | M | | |
| | **Time, identity, numbers** | | | | |
| 10 | Dates and times (`DateOnly`, `TimeOnly`, `DateTimeOffset`) | 1 | M | 31 | std has only `SystemTime` |
| 11 | Time zones (`TimeZoneInfo`) | 2 | M | 46 | |
| 12 | Random numbers (`Random`, `RandomNumberGenerator`) | 1 | S | 29 | `getrandom` is allowed |
| 13 | UUIDs (`Guid`) | 1 | S | 30 | |
| 14 | `BigInteger` | 2 | L | 47 | |
| 15 | `Decimal` | 2 | M | 48 | |
| 16 | `Complex`, matrices, quaternions, tensor primitives | 3 | M | | |
| | **Collections and LINQ** | | | | |
| 17 | The rest of LINQ (`GroupBy`, `Join`, `OrderBy`, `DistinctBy`) | 2 | M | 49 | |
| 18 | `OrderedDictionary`, `BitArray`, a priority queue with updates, an LRU cache (`MemoryCache`) | 2 | M | 50 | |
| 19 | Concurrent collections (`ConcurrentDictionary`, `ConcurrentQueue`) | 2 | M | 51 | |
| 20 | Immutable and frozen collections | 3 | L | | |
| | **Concurrency** | | | | |
| 21 | Thread pool, `Parallel.For`, PLINQ | 2 | M | 52 | |
| 22 | Async runtime (`Task`, `Timer`, `CancellationToken`, `Channel`, `SemaphoreSlim`, async sockets) | 1 | XL | 41, 42, 43 | The language has `async`, but no library runs it. `epoll`, `timerfd` and `eventfd` are allowed, `io_uring` isn't |
| 23 | Rate limiting, Dataflow, `IO.Pipelines` | 3 | M | | |
| | **Compression, archives, files** | | | | |
| 24 | Deflate, zlib, gzip (`IO.Compression`), CRC-32 | 1 | M | 38 | Upstream's `examples/zlib` is already proved correct. gzip is new |
| 25 | Tar and zip (`Formats.Tar`, `ZipArchive`) | 2 | M | 53 | |
| 26 | Zstandard decompression | 2 | L | 54 | spool runs the `zstd` program today |
| 27 | File watching (`FileSystemWatcher`) | 2 | S | 55 | `inotify` is allowed |
| 28 | Brotli | 3 | L | | |
| | **Cryptography** | | | | |
| 29 | More hashes, HMAC, HKDF, PBKDF2; XxHash (`IO.Hashing`) | 1 | M | 32 | |
| 30 | AES-GCM, ChaCha20-Poly1305 | 2 | L | 59 | No contract speaks of constant time |
| 31 | X25519, Ed25519, ECDSA, RSA | 2 | XL | 60, 61 | The same |
| 32 | ASN.1, PEM, X.509 | 2 | L | 62 | |
| | **Networking** | | | | |
| 33 | HTTP/1.1 client (`HttpClient`) | 1 | L | 44 | Without TLS at first |
| 34 | HTTP/1.1 server (`HttpListener`) | 2 | L | 58 | |
| 35 | TLS (`SslStream`), and so HTTPS | 2 | XL | 63, 64 | [`std/GAPS.md`](../std/GAPS.md#what-an-https-client-needs-next) lists the parts |
| 36 | WebSockets, server-sent events | 3 | M | | |
| 37 | HTTP/2, HTTP/3, QUIC, SMTP, ping | 3 | XL | | |
| | **Applications** | | | | |
| 38 | Command-line parser (`System.CommandLine`, a package beside the library) | 1 | M | 39 | spool and coil each have one written by hand |
| 39 | Logging (`Extensions.Logging`) | 1 | M | 40 | |
| 40 | Console colors, width, progress (`Console`) | 2 | S | 56 | Raw keys need `tcsetattr`, which `os::linux` doesn't have, so they go to `sys` |
| 41 | Layered configuration (`Extensions.Configuration`) | 2 | M | 57 | |
| 42 | Metrics and tracing (`Meter`, `ActivitySource`) | 3 | L | | |
| 43 | SQLite (`Data.Common` in spirit) | 3 | L | | A C library, so never in `std` |

## Poor fits

- **They need a runtime or reflection:** `Reflection` and its `Emit`, `Linq.Expressions`, `Runtime.Loader`, `dynamic`, dependency injection, `Composition`, `CodeDom`, `Runtime.Serialization.Formatters`, `GC`.
- **They are Windows's:** the registry, `EventLog`, `Management`, `DirectoryServices`, `ServiceController`, COM, `ProtectedData`, `Speech`, `Drawing`, Windows Forms and WPF.
- **They are obsolete or niche:** `WebClient`, `DataSet`, ODBC and OLE DB, `Transactions`, `IsolatedStorage`, `IO.Packaging`.
- **Cultures** (`Globalization`): much data, for little use so far.
