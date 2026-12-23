# semver

Versions as [SemVer 2.0.0](https://semver.org/spec/v2.0.0.html) defines them, for `version` in coil's `Coil.toml` ([`docs/coil-manifest.md`](../../docs/coil-manifest.md)). It is pure Rattle with no FFI. It is **proved never to panic**, and **proved to accept exactly the texts that SemVer 2.0.0's grammar allows**, so a version's text always parses back to the same version.

## API

```rattle
let version = semver::parse("1.0.0-rc.1+build.5")?;     // Result<Version, Error>
version.major();                                          // Some(1), or None past u64
version.pre_release();                                    // Some("rc.1")
version.build();                                          // Some("build.5")
version.as_str();                                         // "1.0.0-rc.1+build.5"
version.compare(&semver::parse("1.0.0")?);                // Ordering::Less
```

| Item | What |
|---|---|
| `parse(&str)` | A `Version`, or the first `Error` |
| `Version` | `as_str`, `to_text`, `major`, `minor`, `patch` (`Option<u64>`: the grammar has no limit, so a number past `u64` gives `None`), `pre_release`, `build`, `pre_release_identifiers` and `compare` |
| `Identifier` | `Numeric(String)`, kept as its digits so that it has no limit, or `Alphanumeric(String)` |
| `compare` | Precedence (item 11): the three numbers, then a pre-release below its release, then the pre-release identifiers in turn (numbers by value, below other identifiers, which compare as ASCII). Build metadata is ignored. Numbers compare by their digits, so their size has no limit. |
| `Error` | `kind: ErrorKind` (`Empty`, `Incomplete`, `UnexpectedChar(char)`, `LeadingZero`, `EmptyIdentifier`) and `index`, a byte offset. `message()` gives ``unexpected character `_` at byte 7`` and never panics. |
| `reparses(&Version)` | `parse(version.as_str())`, with the round trip as its contract (below) |

A `Version` keeps its text, which is canonical: there is only one way to write a version. So `==` compares texts, build metadata included, while `compare` ignores the build.

## What is proved

Building the crate checks every proof, its tests' included. No module is unproved, and no axiom is used. To know what is claimed, read [`specs/Grammar.antt`](specs/Grammar.antt) and the contracts in `src/`.

- **The grammar.** `specs/Grammar.antt` states SemVer 2.0.0's Backus–Naur form as an automaton of 17 states that reads a text one byte at a time. Its comment gives the BNF, and what has been read in each state. `valid text` holds when the automaton ends in an accepting state.
- **`parse`**: `Ok version ↦ (specs.valid text ≡ true) × (version ≡ text)` and `Err _ ↦ specs.valid text ≡ false`. So it is both sound and complete: it accepts exactly the valid texts, and the version is the text. Contracts see a `Version` as its text (`impl Model`).
- **`Version`'s invariant**: `specs.valid text ≡ true`. `as_str` and `to_text` give the text (`result ≡ self`), and say that it is valid.
- **The round trip**: `reparses(version)` has the contract `elim result [ Ok again ↦ again ≡ version | Err _ ↦ ⊥ ]`. So parsing a version's text never fails, and gives the same version.
- **Never panics.** The crate is `#![never_panics]`, so no input makes any function abort.

`major`, `minor`, `patch`, `pre_release`, `build`, `pre_release_identifiers`, `compare` and the error's kind and index have no functional contract. The tests check them.

### How the proof goes

The code's automaton (`src/grammar.rt`) has the spec's shape, branch for branch, so the default tactic proves that `step`, `accepting` and the byte classes are their namesakes in the spec. The one handwritten proof (`proofs/Grammar.antt`, about 20 lines) is the loop of `run`: its invariant (`proofs/Invariants.antt`) says that the state is the spec's `run` after the bytes so far. The rest, the contracts of `parse`, `as_str`, `to_text` and `reparses`, the default tactic proves.

## Tests

`bazel test //crates/semver:semver_test` covers:

- the valid and invalid versions from semver.org's list, and more, each refusal with its error kind and byte offset;
- messages;
- the parts of a version, numbers past `u64` included;
- the round trip, run;
- item 11's precedence chain (`1.0.0-alpha < 1.0.0-alpha.1 < … < 1.0.0`), compared both ways at every pair, and build metadata being ignored.
