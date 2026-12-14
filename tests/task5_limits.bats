#!/usr/bin/env bats
# Task 5: limits (cgroups v2).
# Run from the project root:  bats tests/
#
# The behaviour: "socker run" accepts three limits, all before the image:
#   --memory SIZE (-m)   SIZE is a positive number, plain or followed by k, m or g (64m, 1g)
#   --pids N             N is a positive number: the most tasks the container may have
#   --cpus N             N is a positive number with an optional decimal part (2, 0.5): how many
#                        CPUs the container may use. Two decimals count, below 0.01 is refused.
# A process that goes over its memory or task limit is stopped by the kernel, and a CPU limit
# makes it slower. A bad value is refused
# before anything is created. The tests check behaviour, so how you get the limits is up
# to you. The exit code after an out-of-memory kill is not fixed: only "not zero".

# shellcheck disable=SC2154  # bats sets $stderr after "run --separate-stderr"
bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"

load rootfs

# A process that needs about 60 MB: it builds a string of that size.
# shellcheck disable=SC2016
HOG='x=$(head -c 60000000 /dev/zero | tr "\0" a); echo "survived ${#x}"'

setup_file() {
  export SOCKER_HOME="$BATS_FILE_TMPDIR/socker-home"
  export ROOTFS="$SOCKER_HOME/images/tiny/rootfs"
  make_tiny_image "$SOCKER_HOME" || exit 1
}

setup() {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
  systemd-run --user --scope --quiet -p MemoryMax=64M -p TasksMax=64 true 2>/dev/null ||
    skip "systemd --user cannot create a scope with limits here"
}

teardown() {
  chmod -R u+rwx "$SOCKER_HOME/containers" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/containers"
}

layers_left() {
  ls -A "$SOCKER_HOME/containers" 2>/dev/null
}

# How many transient scopes (the ones systemd-run makes) exist in the user's area.
scope_count() {
  local dir n=0
  for dir in "/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice"/run-*.scope; do
    [ -e "$dir" ] && n=$((n + 1))
  done
  echo "$n"
}

# systemd removes a scope a moment after its last process ends (a scope left over from an
# earlier test may also still be going away), so wait up to 5 seconds for the count to be
# no higher than it was before the run.
wait_scopes_gone() {
  local before="$1" i
  for ((i = 0; i < 50; i++)); do
    [ "$(scope_count)" -le "$before" ] && return 0
    sleep 0.1
  done
  echo "scopes: allowed $before, have $(scope_count)" >&3
  return 1
}

@test "without a limit nothing changes: the 60 MB process runs fine" {
  run "$SOCKER" run tiny sh -c "$HOG"
  [ "$status" -eq 0 ]
  [ "$output" = "survived 60000000" ]
}

@test "a memory limit stops a process that needs more, and the container is cleaned up" {
  run "$SOCKER" run --memory 20M tiny sh -c "echo started; $HOG"
  [[ "$output" == *"started"* ]]
  [[ "$output" != *"survived"* ]]
  [ "$status" -ne 0 ]
  [ -z "$(layers_left)" ]
}

@test "the same process runs fine under a larger limit, written in lower case" {
  run "$SOCKER" run --memory 200m tiny sh -c "$HOG"
  [ "$status" -eq 0 ]
  [ "$output" = "survived 60000000" ]
}

@test "a size can be plain bytes or end in k, m or g" {
  for size in 268435456 262144k 256m 1g; do
    run "$SOCKER" run --memory "$size" tiny echo ok
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
  done
}

@test "a pids limit stops a process that starts too many" {
  forks='echo started; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do sleep 3 & done; echo done'
  run --separate-stderr "$SOCKER" run tiny sh -c "$forks"
  [ "$status" -eq 0 ]
  [[ "$output" == *"done"* ]]
  run --separate-stderr "$SOCKER" run --pids 6 tiny sh -c "$forks"
  [[ "$output" == *"started"* ]]
  [[ "$output" != *"done"* ]]
  [ "$status" -ne 0 ]
  [ -z "$(layers_left)" ]
}

@test "a limit does not change the output or the exit code of the command" {
  run "$SOCKER" run --pids 50 --memory 64m tiny sh -c 'echo inside; exit 7'
  [ "$status" -eq 7 ]
  [ "$output" = "inside" ]
}

@test "limits can be combined with --name and still go before the image" {
  run "$SOCKER" run --memory 64m --pids 50 --cpus 1 --name box tiny echo hi
  [ "$status" -eq 0 ]
  [ "$output" = "hi" ]
}

@test "a cpu limit makes a busy process take longer" {
  # shellcheck disable=SC2016
  busy='i=0; while [ $i -lt 800000 ]; do i=$((i+1)); done'
  start="$(date +%s%N)"
  run "$SOCKER" run tiny sh -c "$busy"
  [ "$status" -eq 0 ]
  free_ms=$((($(date +%s%N) - start) / 1000000))
  start="$(date +%s%N)"
  run "$SOCKER" run --cpus 0.25 tiny sh -c "$busy"
  [ "$status" -eq 0 ]
  limited_ms=$((($(date +%s%N) - start) / 1000000))
  start="$(date +%s%N)"
  run "$SOCKER" run --cpus 0.5 tiny sh -c "$busy"
  [ "$status" -eq 0 ]
  half_ms=$((($(date +%s%N) - start) / 1000000))
  echo "free ${free_ms} ms, 0.5 cpus ${half_ms} ms, 0.25 cpus ${limited_ms} ms" >&3
  # A quarter of a CPU takes at least twice as long. Half a CPU is slower than free, but not
  # as slow as a quarter would be (this also catches 0.5 turning into 5% by mistake).
  [ "$limited_ms" -ge $((free_ms * 2)) ]
  [ "$half_ms" -ge $((free_ms * 13 / 10)) ]
  [ "$half_ms" -le $((free_ms * 7 / 2)) ]
}

@test "a cpu count can be whole or have decimals, and leading zeros do not matter" {
  for cpus in 2 8 0.5 1.5 0.25 0.08 1.09 0.333; do
    run "$SOCKER" run --cpus "$cpus" tiny echo ok
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
  done
}

@test "a cpu count that is not a positive number is refused, and nothing is created" {
  for cpus in abc 0 -1 .5 1. 1,5 1e2 0.001; do
    run --separate-stderr "$SOCKER" run --cpus "$cpus" tiny true
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"--cpus"* ]]
    [[ "$stderr" == *"$cpus"* ]]
    [ -z "$output" ]
    [ -z "$(layers_left)" ]
  done
}

@test "an option that needs a value refuses a missing one" {
  for pair in "--memory 64m" "-m 64m" "--pids 20" "--cpus 0.5"; do
    opt="${pair%% *}"
    val="${pair#* }"
    run "$SOCKER" run "$opt" "$val" tiny true
    [ "$status" -eq 0 ]
    run --separate-stderr "$SOCKER" run "$opt"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"$opt"* ]]
    [ -z "$output" ]
  done
}

@test "an empty value is refused like a missing one, and nothing is created" {
  for opt in --memory -m --pids --cpus --name -n --net --publish -p; do
    run --separate-stderr "$SOCKER" run "$opt" "" tiny true
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"run: $opt needs a value"* ]]
    [ -z "$output" ]
    [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
  done
}

@test "a value that is not a positive number is refused, and nothing is created" {
  for pair in "--memory abc" "--memory 0" "--memory -5" "--memory 12x" "--memory 1.5g" "--pids 0" "--pids abc" "--pids 3.5"; do
    opt="${pair%% *}"
    val="${pair#* }"
    run --separate-stderr "$SOCKER" run "$opt" "$val" tiny true
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"$opt"* ]]
    [[ "$stderr" == *"$val"* ]]
    [ -z "$output" ]
    [ -z "$(layers_left)" ]
  done
}

@test "the next option is not taken as a value, and the message names the option" {
  run --separate-stderr "$SOCKER" run --memory --pids 5 tiny true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"--memory"* ]]
  [[ "$stderr" == *"--pids"* ]]
  [ -z "$output" ]
  [ -z "$(layers_left)" ]
}

@test "an unknown option is refused and named" {
  run --separate-stderr "$SOCKER" run --bogus tiny true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"--bogus"* ]]
  [ -z "$output" ]
}

@test "the help for run lists the limit options" {
  run "$SOCKER" run --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--memory"* ]]
  [[ "$output" == *"--pids"* ]]
  [[ "$output" == *"--cpus"* ]]
}

@test "a limit too small to start the container fails, and nothing is left behind" {
  before="$(scope_count)"
  run "$SOCKER" run --pids 50 tiny true
  [ "$status" -eq 0 ]
  run "$SOCKER" run --pids 1 tiny true
  [ "$status" -ne 0 ]
  [ -z "$(layers_left)" ]
  wait_scopes_gone "$before"
}

@test "no scope is left behind after a limited run" {
  before="$(scope_count)"
  run "$SOCKER" run --memory 64m --pids 50 tiny true
  [ "$status" -eq 0 ]
  wait_scopes_gone "$before"
}
