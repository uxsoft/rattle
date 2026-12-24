# toml

The TOML that spool and coil read and write: the channel manifest ([`dist/SCHEMA.md`](../../dist/SCHEMA.md)), spool's settings and `rattle-toolchain.toml`, and coil's `Coil.toml` and `Coil.lock`. It is pure Rattle with no FFI, and it is **proved never to panic**. So no input, however hostile, can make `parse` abort, and other proved crates may depend on it.

## What it reads

A subset of [TOML 1.0](https://toml.io/en/v1.0.0):

- bare keys (`A-Z a-z 0-9 _ -`), quoted keys (basic or literal), and dotted keys, with spaces around the dots;
- `[table]` and `[[array of tables]]` headers, with dotted and quoted names;
- basic strings with the escapes `\b \t \n \f \r \" \\ \uXXXX \UXXXXXXXX`; literal strings; multi-line basic strings (a newline right after the opening quotes is dropped, and `\` at the end of a line joins it to the next) and multi-line literal strings. CRLF in a multi-line string becomes LF.
- integers in `i64`: decimal with an optional sign and `_` between digits, and `0x`, `0o` and `0b`;
- `true` and `false`;
- inline arrays (any types, several lines, comments and a trailing comma allowed) and inline tables (one line, no trailing comma);
- comments, blank lines, and LF or CRLF line endings.

It rejects these, each with its own error:

- **floats** (`1.5`, `1e3`, `inf`, `nan`) and **dates and times** (`1979-05-27`, `07:32:00`), until something needs them;
- integers outside `i64`, leading zeros, and misplaced `_`;
- a key twice in a table, a table defined twice, a header or dotted key that adds to an inline table or goes through a value that isn't a table, `[[name]]` for a name that is already a table or an inline array, and a dotted key into a table that a header made;
- malformed input, such as a bad escape, an unterminated string, a control character, a lone carriage return or two key/values on one line;
- inline values or dotted keys nested deeper than `MAX_DEPTH` (64), and any value whose path has more than `MAX_PATH` (128) parts, keys and indices together, so that hostile input can't exhaust the stack.

The first error rejects the whole text.

Hostile input can't make it slow or large either: memory grows linearly with the input and time as *n* log *n*. The parser keeps one node for each key and array element, holding only its own key or index, its position and how it was defined, so a long key isn't copied for each element below it. Path text is built only for an error. While parsing, a table's entries stay in the order they were read and nodes reach them by index. Each table is sorted once at the end.

## API

```rattle
let document = toml::parse(text)?;             // Result<Document, Error>
let table: &Table = document.root();
let version = table.get_table("toolchain").and_then(|t| t.get_str("version"));

let size = Path::root().key("package").index(0).key("size");
let where_ = document.position(&size);          // Some(Pos { line: 18, column: 1 })

let text: String = toml::write(&table);
```

| Item | What |
|---|---|
| `Value` | `String(String)`, `Integer(i64)`, `Boolean(bool)`, `Array(Vec<Value>)`, `Table(Table)`, with `as_str`, `as_integer`, `as_bool`, `as_array(_mut)`, `as_table(_mut)` and `type_name` |
| `Table` | Each key once, sorted: `new`, `len`, `is_empty`, `entries`, `get`, `get_mut`, `contains_key`, `insert`, `remove`, and the typed getters `get_str`, `get_integer`, `get_bool`, `get_array` and `get_table` |
| `parse(&str)` | A `Document`, or the first `Error` |
| `Document` | `root`, `into_root`, `position(&Path)` and `format()` |
| `Path` | `Path::root().key(k).index(i)`. Its text (`as_str`, `Display`) is canonical, as in `package[0].url` or `a."b.c"`. |
| `Pos` | A 1-based `line` and `column`. The column counts characters. |
| `Error` | `line`, `column` and `kind: ErrorKind`. `message()` gives ``line 2, column 1: duplicate key `a` ``. |
| `write(&Table)` | The writer, below |
| `Document::format()`, `Format`, `Comments`, `write_formatted(&Table, &Format)` | Comments and inline tables, kept through a rewrite (below) |

`Value`, `Table`, `Path` and `Error` derive `Clone`, `PartialEq` and `Debug`. Equality ignores positions, which only `Document` keeps.

`position` gives, for a key/value, where its key starts (the last part of a dotted key); for a table or array-of-tables element, where its header's name starts; for an element of an inline array, where its value starts; and for a table that was never written itself, the key part that made it.

`Error` and `ErrorKind` implement `Display`, but `Display`'s contract says nothing of what an impl shows, so a proved caller that never panics can't use `to_string`. Use `message()`, which is proved not to panic.

## What it writes

`write` gives stable text, so equal tables give equal bytes, and `parse(write(t))` gives `t` back:

- Each table's keys come out sorted. Bare keys stay bare, and other keys become basic strings.
- Within a table come, in order:
  1. its plain key/values;
  2. its sub-tables, as `[a.b]` sections;
  3. its arrays of tables (non-empty arrays that hold only tables), as `[[a.b]]` sections, each element followed by its own sub-sections.
- A table gets a `[header]` if it has plain keys or is empty. A table that holds only tables gets none, since parsing makes it again.
- Strings are basic strings on one line. `\"`, `\\`, `\b \t \n \f \r` are escaped, and so is any other control character, as `\u00XX`.
- An array goes on one line if that fits in 80 columns and it holds only strings, integers and booleans. Otherwise it gets one element per line, indented 4 spaces, with a trailing comma. A table inside such an array is written inline, `{ a = 1 }`.
- Sections are separated by one blank line, and the text ends with one newline. An empty table gives an empty text.

`write` keeps no comment and no layout, so `write(parse(s)) == s` only for text that is already in this form.

### Keeping comments: `Format` and `write_formatted`

A program that changes a file its author wrote, as `coil add` changes `Coil.toml`, keeps the comments with `Document::format()` and `write_formatted(&table, &format)`:

```rattle
let document = toml::parse(text)?;
let mut table = document.root().clone();
let mut format = document.format();
// ... change `table`; then say how the new parts look:
format.set_inline(&Path::root().key("dependencies").key("util"), true);
let text = toml::write_formatted(&table, &format);
```

`Format` holds each comment by the canonical path of the item it belongs to, and the tables that were written inline:

- A comment at the end of a line belongs to the item on that line. That is a key/value, a `[table]` or `[[element]]` header, or an element of an inline array that takes several lines. A comment after `key = [1, 2]` belongs to `key`, not to an element.
- Full-line comments belong to the next item, as its `before` lines. The comments after the last item are the `footer`.
- Comments at the top of the file that a blank line parts from the first item are the `header`. Without such a line they belong to the first item.
- A key whose value was an inline table, `{ ... }`, is marked inline.

`write_formatted` writes what `write` does, still sorted, with these changes:

- each item's `before` lines go above it, and its `after` comment at the end of its line;
- the header goes at the top, then a blank line, and the footer goes at the end, after a blank line;
- a table marked inline is written `key = { ... }` among the plain keys, if that line fits in 80 columns, and otherwise as a section;
- a table with comments gets its header even if it holds only tables;
- an array with a commented element goes on several lines.

Comments move with their items when the keys are sorted. Blank lines between items aren't kept, and nor are comments of items that the table no longer has. `Format::remove(path)` forgets a path's comments and those below it, `set_before`, `set_after`, `push_before`, `set_header` and `set_footer` change them, and `set_inline` marks a table. `write_formatted(t, &Format::new())` is `write(t)`. `Format` has no `Debug`, since `BTreeMap`'s contract lets it panic.

## Proofs

The crate is `#![never_panics]`, and building it checks every proof, its tests' included, with the default tactic `auto` and no handwritten proofs. That works because the code never uses an operator that asks for a proof:

- It reads the input as a `Vec<char>` through `get`, never `a[i]` or a string slice.
- It counts positions with `saturating_add`, and parses numbers with `checked_mul`, `checked_add` and `to_digit`.
- It converts with `i64::try_from` and `char::from_u32`.

No module is unproved. It doesn't use `#![total]`, so nothing proves that it ends, though every loop advances through the input.

`Table` keeps its entries in a sorted `Vec<(String, Value)>`, searched by bisection, and not a `BTreeMap`, because proofs can't derive `Clone`, `PartialEq` or `Debug` for a type that recurs through a map.

There is no functional contract that `parse(write(t)) == t`. That would need a model of the grammar in AnTT. The tests check it on many trees instead.

## Tests

`bazel test //crates/toml/...` runs `src/tests/`:

- valid TOML of each kind, and the exact line and column of each kind of error;
- large hostile inputs (20,000 keys in reverse order, and a 100,000-character key holding 100,000 elements), which must parse quickly;
- the manifest example from `dist/SCHEMA.md`, its fields and positions;
- the writer's exact output;
- round trips through `parse` and `write`, including empty tables, nested arrays of tables, tables inside arrays of arrays, and odd keys;
- `format` and `write_formatted`: a commented `Coil.toml` written back sorted, with each comment and inline table kept and stable on a second write; comments that follow their keys, comments in arrays, comments of headers and of `[[element]]`s, and a table that keeps its header for its comment; the header and its blank line; editing a format; an inline table that doesn't fit; and `write` unchanged.
