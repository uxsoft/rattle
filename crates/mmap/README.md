# mmap

Memory maps, as in Rust's `memmap2`: a file's bytes as a slice, or fresh zeroed pages. Nothing in reel or coil uses it yet. It exists because std can't have it (see [`std/GAPS.md`](../../std/GAPS.md)).

| Item | What |
|---|---|
| `Mmap::map(&File)` | `unsafe`. The whole file, read-only and shared, as a `&[u8]` (`*map`, `map.as_ref()`) |
| `MmapMut::map_mut(&File)` | `unsafe`. The whole file, to read and write, shared, so that writes reach it |
| `MmapMut::map_anon(len)` | `len` zeroed bytes of this process's own, backed by no file |
| `MmapMut::flush`, `flush_async` | `msync` with `MS_SYNC` or `MS_ASYNC`: write the changed pages back, and wait or not |

Both have `len` and `is_empty`, and unmap their pages when they are dropped. A map outlives the `File` that it was made from. An empty file gives an empty map without a call, since `mmap` refuses a length of 0, and a file longer than a `usize` is refused with `InvalidInput`. The file has to be open for reading, and for writing too for `map_mut`, or the call fails with Linux's `EACCES`.

## Safety

Mapping a file is `unsafe`, as it is in `memmap2`. The slice is sound only while nobody changes or shortens the file, in this process or another. A change shows through a `&[u8]` that Rattle assumes never changes, and a read past a new, shorter end faults with `SIGBUS`. Map only files that the program owns, or that nobody writes meanwhile. `map_anon` is safe.

## Why it isn't in std

Upstream's trusted list of system calls, `logic/linux/calls/src/Calls.antt`, leaves out `mmap` and `munmap` ("The runtime or Linux makes these, for MIR's own operations") and `mprotect`, `msync`, `madvise` and the rest ("These name or change the process's pages, which only MIR's own operations may do"). The compiler's runtime is generated from that list, so no Rattle code can make those calls. This crate calls musl instead.

## Why it isn't proved

The crate calls foreign code, whose contracts are axioms that no proof checks. So it is `proved = False` and has `cc_deps = []`. **No proved crate may depend on it**, and a binary that uses it needs `cc_deps = []` and `proved = False`. Keep it at the leaves.

## Tests

`bazel test //crates/mmap/...` maps files in the test's scratch directory. It checks reading, an empty file, writes through `map_mut` reaching the file after `flush` and `flush_async`, zeroed anonymous pages, and the errors for a file opened without the access that a map needs.
