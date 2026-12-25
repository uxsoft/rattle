# sha256

SHA-256 ([FIPS 180-4](https://csrc.nist.gov/pubs/fips/180-4/upd1/final)) and hex, for checking toolchain packages against the `sha256` of the channel manifest ([`dist/SCHEMA.md`](../../dist/SCHEMA.md)). It is pure Rattle with no FFI. It is **proved total**, and **proved to compute SHA-256 as the standard states it**.

## API

```rattle
let hash: [u8; 32] = sha256::digest(b"abc");

let mut hasher = sha256::Sha256::new();
hasher.update(b"ab");
hasher.update(b"c");
let same = hasher.finalize();                        // == hash

let file = sha256::digest_file(Path::new(name))?;   // io::Result<[u8; 32]>
if !sha256::matches_hex(&file, expected) { ... }    // `expected` from the manifest
```

| Item | What |
|---|---|
| `Sha256` | The streaming hasher: `new`, `update(&[u8])`, `finalize(self) -> [u8; 32]`. It derives `Clone`, so a hash of a prefix costs a copy. |
| `digest(&[u8])` | The hash of a whole message |
| `digest_reader(&mut R)`, `digest_file(&Path)` | The hash of what a `Read` gives until it ends, or of a file. They read 256 KiB at a time and retry an interrupted read. |
| `encode(&[u8])`, `to_hex(&[u8; 32])` | Lowercase hex, as `sha256sum` and the manifest write it |
| `decode(&str)` | Bytes from hex of either case: an even number of digits and nothing else, not even spaces |
| `from_hex(&str)` | A digest from exactly 64 hex digits of either case |
| `matches_hex(&[u8; 32], &str)` | Whether a text is the hex of a digest. Once the text has the right form it compares every byte, so its time doesn't depend on where they differ. |
| `HexError` | `OddLength`, `Length { expected, found }` (counts of bytes, which are digits when the text is hex) or `InvalidChar { index }` (a byte offset), with a `message()` that never panics |

## What is proved

Building the crate checks every proof, its tests' included. No module is unproved, and no axiom is used. The rules on the contracts are in [`specs/`](specs), and that is all you need to read to know what is claimed. [`proofs/`](proofs) holds the proofs, which AnTT checks.

- **Totality.** The crate is `#![total]`, so no input makes a function panic, and every call ends. That holds for every operation, every index included. The file functions are the exception: they do IO, so they are `#[never_panics]` and may wait on the system.
- **SHA-256.** [`specs/Sha256.antt`](specs/Sha256.antt) follows FIPS 180-4 section by section. The constants are from 4.2.2 and 5.3.3, the padding from 5.1.1, the schedule and the rounds from 6.2.2, and the output from 6.2.2's last paragraph. The round functions (`ch`, `maj` and the four sigmas, section 4.1.2) are upstream's `RattleDenotation.Sha256`, which the compiler's own proofs of the x86 SHA instructions use too. The contracts are:
  - `digest`: `result ≡ specs.sha256 data`, and `length data < 2 ^ 61 → result ≡ specs.fips_sha256 data`. `fips_sha256` is the standard's own statement: pad the message, then compress its blocks in turn. 2^61 bytes is the standard's limit of 2^64 bits.
  - `Sha256::new`: `result ≡ specs.init`. `update`: `self.new ≡ specs.absorb self.old data`. `finalize`: `result ≡ specs.finish self`. Contracts see a hasher as the spec's `State`: the hash value of the whole blocks so far, the bytes after them, and the count of bytes modulo 2^64.
  - `absorb` takes bytes one at a time, so how a message is split into `update`s can't change the hash. `absorb s (xs ++ ys) ≡ absorb (absorb s xs) ys` is a two-line lemma (`proofs/Absorb.antt`).
  - The compression function itself, `compress`: `state.new ≡ specs.compress state.old block`.
- **Hex.** `matches_hex(digest, text)` returns true only if `text` is 64 hex digits that spell `digest` (`specs.IsHexOf`), and `from_hex` returns only such a digest. These are the claims that a check against the manifest relies on. `encode` and `decode` are proved total but have no functional contract. The tests check them.

`Display` for `HexError` isn't implemented, as in `toml`, since a proved caller couldn't use `to_string` anyway. Use `message()`.

### How the proof goes

The code is written so that its shape follows the spec, and almost every goal about memory, bounds and overflow is proved by the default tactic. The rest is about 900 lines of handwritten AnTT:

- `proofs/Bridge.antt`: the library's `u32::rotate_right` adds the two halves, and the standard or-s them. One lemma shows that these agree. With it the four sigmas are proved, and `ch` and `maj` need nothing.
- `proofs/Compress.antt`: three loop invariants. The first loop reads the block's 16 words, big-endian. The second builds the schedule. The third keeps the working variables equal to the spec's `rounds` after `r` rounds.
- `proofs/Update.antt`: one loop, whose invariant says that the hasher holds `absorb` of the bytes so far. A step either compresses a whole block straight from the input or buffers one byte, which may fill the buffer.
- `proofs/Finalize.antt`: `finalize` pads with three `update`s, so its proof is `update`'s contract three times, then the 32 bytes of output.
- `proofs/Fips.antt`: the streaming spec equals the all-at-once statement for messages of fewer than 2^61 bytes.
- `proofs/Hex.antt`: the digits of each pair, and the loops of `from_hex` and `matches_hex`.

## Tests

Two test targets cover it:

- `//crates/sha256:sha256_test` (`src/tests/`, proved like the crate, so its tests do no IO):
  - NIST's vectors: the empty message, `abc`, the 448- and 896-bit messages, and one million `a`s, at once and 1,000 at a time;
  - updates cut at every point of a 200-byte message, one byte at a time, and at the edges of a block and of the padding (55, 56, 63, 64, 65, 119, 120 bytes and so on);
  - hex in either case, every kind of error and its message, and `matches_hex`.
- `//crates/sha256_sumcheck:sha256_sumcheck_test` ([`crates/sha256_sumcheck`](../sha256_sumcheck), a crate of its own, as it starts `sha256sum` through `crates/sys` and so takes its axioms): the tests that do IO.
  - `digest_file` and `sha256sum` must agree on generated files of 0, 1, 55, 56, 63, 64, 65, 1000 bytes, around 256 KiB (`digest_file`'s read size), 3 MiB + 37 bytes and 8 MB;
  - `digest_file` on a generated 3 MiB + 37 byte file must give a fixed hash, which came from `sha256sum`;
  - `digest_file` on a missing file is an error.

The generated bytes are xorshift32 from `0x12345678`, the low byte of each state. This Python makes the same file, for `sha256sum`:

```python
x = 0x12345678; out = bytearray()
for _ in range(3 * 1024 * 1024 + 37):
    x ^= (x << 13) & 0xffffffff; x ^= x >> 17; x ^= (x << 5) & 0xffffffff
    out.append(x & 0xff)
```

## Speed

[`crates/sha256_bench`](../sha256_bench), an O3 build (`o3 = True`), hashes a file as `digest_file` does, 256 KiB at a time, and counts the bytes that it read. Measured on this project's dev machine (Intel Core Ultra 9 275HX, NVMe), on a 1 GiB file of random bytes that was already in the page cache, three runs:

| | Time | Throughput |
|---|---|---|
| `sha256_bench` (this crate) | 2.23–2.25 s | 477.6–482.3 MB/s |
| `sha256sum` (GNU coreutils 9.4) | 0.35 s | about 3 GB/s |

```sh
head -c 1G /dev/urandom > /tmp/1g.bin
bazel build //crates/sha256_bench
bazel-bin/crates/sha256_bench/sha256_bench /tmp/1g.bin
```

That is the speed of SHA-256 in plain scalar code. `sha256sum` uses the processor's SHA extensions (SHA-NI). Rattle's backend has those instructions (`VectorOp::Sha256Rounds`), but no library API reaches them yet. A 1 GB toolchain package takes about 2.2 s to check, less than its download. If that changes, SHA-NI through an `asm fn` with a verified contract would be the next step.
