# Shared by tools/toolchain.sh and tools/std-compiler.sh. Sourced, not run.
# shellcheck shell=bash

# run_bootstrap ROOT CHECKOUT LOG [COMPILER]: runs upstream's rattle/bootstrap.sh in CHECKOUT (an upstream
# clone), with the Rust that its antt pins, and appends its output, with times, to LOG and to standard error.
# With COMPILER, as in `./bootstrap.sh build/rattle`, stage 1 is built by that compiler (about 45 minutes in all,
# not 4-6 hours). ROOT is this repository, whose mise.toml has the pinned Rust. Returns bootstrap.sh's status.
#
# Parallelism (the bootstrap wants 32 GiB; lower these on smaller machines):
#   SPOOL_JOBS  caps `nproc` (through OMP_NUM_THREADS) and Cargo's jobs. Default 12.
#   JOBS        upstream's stage-1 job count. By default it fits MemAvailable at 4.3 GiB a job.
run_bootstrap() {
  local root=$1 checkout=$2 log=$3 given=${4:-}
  local channel ours run status rustup
  # Callers run this as `run_bootstrap ... || status=$?`, which turns errexit off in here, so every step checks
  # its own result.
  # The Rust that upstream's antt pins. mise has the pin's; another commit may want another, which rustup
  # installs and its proxies pick from antt/rust-toolchain.toml.
  channel=$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "$checkout/antt/rust-toolchain.toml") || channel=
  [ -n "$channel" ] || { echo "error: can't read the Rust channel from $checkout/antt/rust-toolchain.toml" >&2; return 1; }
  ours=$(sed -n 's/^rust *= *{ *version *= *"\([^"]*\)".*/\1/p' "$root/mise.toml") || ours=
  [ -n "$ours" ] || { echo "error: can't read the Rust version from $root/mise.toml" >&2; return 1; }
  if [ "$channel" = "$ours" ]; then
    run=(mise exec -C "$root" --)
  else
    rustup=$(command -v rustup) || { echo "error: upstream wants Rust $channel, and rustup isn't installed" >&2; return 1; }
    printf 'upstream wants Rust %s, not %s; installing it with rustup\n' "$channel" "$ours" >&2
    rustup toolchain install "$channel" --profile minimal --target x86_64-unknown-linux-musl >&2 ||
      { echo "error: rustup can't install Rust $channel" >&2; return 1; }
    run=(env "PATH=$(dirname "$rustup"):$PATH")
  fi
  export OMP_NUM_THREADS=${SPOOL_JOBS:-12}
  export CARGO_BUILD_JOBS=$OMP_NUM_THREADS
  # Descriptors 8 and 9 hold locks in the callers; nothing that bootstrap.sh starts may keep them.
  "${run[@]}" bash -c 'cd "$1" && ./bootstrap.sh ${2:+"$2"}' _ "$checkout/rattle" "$given" 2>&1 8>&- 9>&- |
    while IFS= read -r line; do printf '[%(%F %T)T] %s\n' -1 "$line"; done | tee -a "$log" >&2
  status=${PIPESTATUS[0]}
  return "$status"
}
