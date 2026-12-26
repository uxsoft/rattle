# Reads the BUILD.bazel files of the library's tests, for tools/std-test.sh, which runs what they describe without
# Bazel. Upstream's rattle/tests/defs.bzl says what each attribute means.
#
#   awk -v toml=FILE -v rows=FILE -v logic=FILE -f tools/std-tests.awk BUILD.bazel..
#
# It runs in upstream's rattle/ folder, with paths relative to that. It writes
#
#   toml    the crates to prove and build, for `coil internal-std test` (crates/coil_core/src/fork_tests.rt)
#   rows    a line for each test, whose fields end with \037 and whose lists have \036 after each item: its folder, its
#           name in upstream's rules, `run`, `interpret` or `errors`, the status, the input, the output, the ulimits, the
#           arguments, the variables as NAME=VALUE, and the signal. For `errors`, the input is the source, the
#           output has the messages, and the arguments are the libraries.
#   logic   the libraries of the logic that a test adds to ours, each a name, a tab and a folder
#
# It knows the literal values that these files have, and each attribute by name. Anything else stops it, so that a test
# that a rebase brings, or changes, is never left out or run in another way in silence.

function fail(what) {
  printf "error: %s, line %d: %s; tools/std-tests.awk has to learn it\n", file, at_line, what > "/dev/stderr"
  failed = 1
  exit 1
}

# The next token of `text`: `kind` is `string`, `word`, `mark` or `end`, and `token` what it says.
function next_token(   found) {
  while (1) {
    if (match(text, /^[ \t\r]+/)) text = substr(text, RLENGTH + 1)
    else if (match(text, /^\n/)) { text = substr(text, 2); at_line++ }
    else if (match(text, /^#[^\n]*/)) text = substr(text, RLENGTH + 1)
    else break
  }
  if (text == "") { kind = "end"; token = "the end"; return }
  if (match(text, /^"[^"\\\n]*"/)) {
    kind = "string"; token = substr(text, 2, RLENGTH - 2)
    # What this program writes them to has no way to quote these.
    if (token ~ /[\001-\037]/) fail("a string has a control character")
  } else if (match(text, /^[A-Za-z0-9_]+/)) {
    kind = "word"; token = substr(text, 1, RLENGTH)
  } else if (match(text, /^[][(){},:=]/)) {
    kind = "mark"; token = substr(text, 1, 1)
  } else fail("can't read `" substr(text, 1, 20) "`")
  text = substr(text, RLENGTH + 1)
}

function expect(mark) {
  if (kind != "mark" || token != mark) fail("`" token "` where `" mark "` belongs")
  next_token()
}

function is_mark(mark) { return kind == "mark" && token == mark }

# Reads the value of `key` into value[key], and what it is into type[key]: a list's items each end with \036, and so do
# a dictionary's, as KEY=VALUE.
function read_value(key,   out, name) {
  if (kind == "string") { type[key] = "string"; value[key] = token; next_token(); return }
  if (kind == "word" && token ~ /^(True|False)$/) { type[key] = "flag"; value[key] = token; next_token(); return }
  if (kind == "word" && token ~ /^[0-9]+$/) { type[key] = "number"; value[key] = token; next_token(); return }
  if (is_mark("[")) {
    next_token()
    while (!is_mark("]")) {
      if (kind != "string") fail("the list `" key "` has `" token "`, which isn't a string")
      out = out token "\036"
      next_token()
      if (!is_mark("]")) expect(",")
    }
    next_token()
    type[key] = "list"; value[key] = out
    return
  }
  if (is_mark("{")) {
    next_token()
    while (!is_mark("}")) {
      if (kind != "string") fail("`" key "` has the key `" token "`, which isn't a string")
      name = token
      next_token(); expect(":")
      if (kind != "string") fail("`" key "` has `" token "`, which isn't a string")
      out = out name "=" token "\036"
      next_token()
      if (!is_mark("}")) expect(",")
    }
    next_token()
    type[key] = "dictionary"; value[key] = out
    return
  }
  fail("`" key "` is `" token "`, which isn't a literal value")
}

# The attribute if the rule has it, else `usual`. It has to be a `wanted`.
function get(key, wanted, usual) {
  if (!(key in value)) return usual
  if (type[key] != wanted) fail("`" key "` is a " type[key] ", not a " wanted)
  return value[key]
}

function is_on(key, usual) { return get(key, "flag", usual) == "True" }

function check_known(known,   key) {
  for (key in value) if (index(" " known " ", " " key " ") == 0) fail(rule " has the attribute `" key "`")
}

function there(path,   ignored, result) {
  result = (getline ignored < path)
  close(path)
  return result >= 0
}

function quoted(word) {
  if (word ~ /["\\]/) fail("`" word "` has a quote or a backslash")
  return "\"" word "\""
}

function toml_list(key, list,   n, items, i, out) {
  n = split(list, items, "\036")
  for (i = 1; i < n; i++) out = out (i > 1 ? ", " : "") quoted(items[i])
  if (n > 1) print key " = [" out "]" > toml
}

# The folders of the libraries that `deps` names, each as //FOLDER, which is short for //FOLDER:LAST-PART.
function folders(   n, items, i, out) {
  n = split(get("deps", "list", ""), items, "\036")
  for (i = 1; i < n; i++) {
    if (items[i] !~ /^\/\/[a-z0-9_\/]+$/) fail("`deps` has `" items[i] "`")
    out = out substr(items[i], 3) "\036"
  }
  return out
}

function crate(is_program, stem,   root, deps, n, items, i) {
  root = get("root", "string", "")
  if (root == "") {
    root = there(folder "/" stem ".rs") ? stem ".rs" : stem ".rt"
    if (root == stem ".rs" && there(folder "/" stem ".rt")) fail("there is both a " stem ".rs and a " stem ".rt")
  }
  n = split(root "\036" get("srcs", "list", ""), items, "\036")
  for (i = 1; i <= n; i++)
    if (items[i] != "" && !there(folder "/" items[i])) fail("there is no " folder "/" items[i])
  print "\n[[test]]" > toml
  print "path = " quoted(folder) > toml
  print "name = " quoted(name) > toml
  print "root = " quoted(root) > toml
  if (is_program) print "program = true" > toml
  toml_list("sources", get("srcs", "list", ""))
  deps = folders()
  toml_list("deps", deps)
  if (!is_on("proved", "True")) print "unproved = true" > toml
  if (is_on("const_eval", "False")) print "const-eval = true" > toml
}

function row(test, how, status, input, output, ulimits, arguments, variables, signal,   end) {
  end = "\037"
  if (output != "" && !there(folder "/" output)) fail("there is no " folder "/" output)
  if (input != "" && !there(folder "/" input)) fail("there is no " folder "/" input)
  if ((folder, test) in seen) fail("two tests are " folder ":" test)
  seen[folder, test] = 1
  print folder end test end how end status end input end output end ulimits end arguments end variables end signal end > rows
  count++
}

function run_row(suffix) {
  row(name suffix "_test", "run", get("status", "number", 0), get("input", "string", ""), get("output", "string", ""),
    get("ulimits", "list", "-s 8192\036"), get("arguments", "list", ""), get("variables", "dictionary", ""),
    get("signal", "string", ""))
}

function program_test(   interpret, too) {
  check_known("name status input output interpret optimize_too loopback ulimits arguments variables signal " \
    "srcs root deps const_eval proved table_space")
  crate(1, "src/main")
  # Every test has a network of its own, so `loopback` changes nothing.
  is_on("loopback", "False")
  interpret = is_on("interpret", "True") && get("input", "string", "") == ""
  too = is_on("optimize_too", "False")
  if (interpret) print "interpret = true" > toml
  if (too) print "optimize-too = true" > toml
  if (get("table_space", "number", 0) > 0) print "table-space = " value["table_space"] > toml
  run_row("")
  run_row(".baseline")
  if (too) { run_row(".o3"); run_row(".o3_crates") }
  if (interpret)
    row(name "_interpreter_test", "interpret", get("status", "number", 0), "", get("output", "string", ""), "", "", "", "")
}

function rattle_library(   own) {
  # `threads` is only how many processors its steps reserve, and `visibility` who may name it.
  check_known("name srcs root deps const_eval proved threads visibility logic")
  get("threads", "number", 1)
  crate(0, "src/lib")
  own = get("logic", "string", "")
  if (own == "") return
  print "own-logic = true" > toml
  # Checked at the file's end, as the rule may be anywhere in it.
  wanted_logic = own
}

function errors_test() {
  check_known("name src expected deps const_eval")
  if (!is_on("const_eval", "True")) fail("an errors_test without const_eval")
  row(name, "errors", 1, get("src", "string", ""), get("expected", "string", ""), "", folders(), "", "")
}

function rattle_logic(   n, items, i, at, label, library) {
  check_known("name libraries")
  if (has_logic) fail("a second rattle_logic")
  has_logic = 1
  own_logic = ":" name
  n = split(get("libraries", "dictionary", ""), items, "\036")
  for (i = 1; i < n; i++) {
    at = index(items[i], "=")
    label = substr(items[i], 1, at - 1); library = substr(items[i], at + 1)
    if (label !~ /^\/\/logic\/[a-z0-9_\/]+$/ || library !~ /^[A-Za-z0-9_]+$/) fail("`libraries` has `" items[i] "`")
    printf "%s\tshare/rattle/%s/src\n", library, substr(label, 3) > logic
  }
}

function read_file(   line) {
  text = ""; at_line = 1; wanted_logic = own_logic = ""
  while ((getline line < file) > 0) text = text line "\n"
  close(file)
  folder = file
  sub(/\/[^\/]*$/, "", folder)
  next_token()
  while (kind != "end") {
    if (kind != "word") fail("`" token "` where a rule belongs")
    rule = token
    next_token(); expect("(")
    split("", value); split("", type)
    while (!is_mark(")")) {
      if (rule == "load") {
        if (kind != "string") fail("load has `" token "`")
        next_token()
      } else {
        if (kind != "word") fail("`" token "` where an attribute belongs")
        name = token
        next_token(); expect("=")
        if (name in value) fail("`" name "` is there twice")
        read_value(name)
      }
      if (!is_mark(")")) expect(",")
    }
    next_token()
    if (rule == "load") continue
    name = get("name", "string", "")
    if (name !~ /^[a-z0-9_]+$/) fail(rule " has the name `" name "`")
    if (rule == "program_test") program_test()
    else if (rule == "rattle_library") rattle_library()
    else if (rule == "errors_test") errors_test()
    else if (rule == "rattle_logic") rattle_logic()
    else fail("the rule `" rule "`")
  }
  if (wanted_logic != own_logic) fail("the logic is `" wanted_logic "`, and the file has `" own_logic "`")
}

BEGIN {
  printf "" > rows
  printf "" > logic
  print "# Written by tools/std-tests.awk from the BUILD.bazel files of the library's tests. Don't edit it." > toml
  for (i = 1; i < ARGC; i++) { file = ARGV[i]; read_file() }
  if (!count) { file = "the list of files"; fail("there are no tests") }
  exit 0
}
END { if (failed) exit 1 }
