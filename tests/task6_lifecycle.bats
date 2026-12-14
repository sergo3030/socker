#!/usr/bin/env bats
# Task 6: lifecycle (ps, logs, rm, run -d, cleanup with trap).
# Run from the project root:  bats tests/
#
# The behaviour:
#   socker run -d [OPTIONS] IMAGE COMMAND   (long form --detach) starts the container in the
#       background, prints its name and returns at once. The container's folder stays, with
#       its output and exit code, until "socker rm".
#   socker run (without -d) works as before: it waits, and deletes the folder when it ends.
#       It also deletes it, and stops the container, when it gets TERM or HUP (exit codes
#       143 and 129).
#   socker ps [-a]       a header line (NAME IMAGE COMMAND STATUS), then one line per container.
#                        Without -a only running ones. STATUS is "running", "exited (N)", or
#                        "stale" (no process and no exit code: the run was killed).
#   socker logs [-f] NAME  prints what a detached container wrote. Foreground ones have no log.
#                        -f (--follow) keeps printing new output while the container runs and
#                        returns when it stops; on a stopped container it just prints the log.
#   socker rm [-f] NAME...   deletes stopped containers. A running one is refused, unless -f
#                        stops it first. Prints each name it removed.
# Every command that reads the folders creates images/ and containers/ if they are missing.
#
# If a test here seems to wait for ever or times out, look at what "run -d" does with its
# standard streams: whoever reads its output through a pipe must get the end of the output at
# once, not when the container ends.

# shellcheck disable=SC2154  # bats sets $stderr after "run --separate-stderr"
bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"

load rootfs

setup_file() {
  export SOCKER_HOME="$BATS_FILE_TMPDIR/socker-home"
  export ROOTFS="$SOCKER_HOME/images/tiny/rootfs"
  make_tiny_image "$SOCKER_HOME" || exit 1
}

setup() {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
}

# A test may leave containers running: stop them, then delete their folders.
teardown() {
  local f p
  for f in "$SOCKER_HOME"/containers/*/pid; do
    [ -f "$f" ] || continue
    p="$(cat "$f")"
    # never signal 0, 1 or text: "kill 0" would signal this test's own process group
    pid_ok "$p" && { kill -KILL "$p" 2>/dev/null || true; }
  done
  sleep 0.2
  chmod -R u+rwx "$SOCKER_HOME/containers" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/containers"
}

dir_of() { echo "$SOCKER_HOME/containers/$1"; }

# pid_ok VALUE: succeeds only for a real process id (a number above 1).
pid_ok() { [[ "${1:-}" =~ ^[1-9][0-9]*$ ]] && [ "$1" -gt 1 ]; }

# wait_dead PID: wait until the process is gone (up to 10 seconds).
wait_dead() {
  local i
  for ((i = 0; i < 100; i++)); do
    kill -0 "$1" 2>/dev/null || return 0
    sleep 0.1
  done
  echo "process $1 is still alive" >&3
  return 1
}

# start_detached ARGS...: runs "socker run ARGS" (give it -d or --detach) the way a script
# would, reading its output through a pipe. It must return within 5 seconds. Then $status
# and $output hold its exit code and its output.
start_detached() {
  local out="$BATS_TEST_TMPDIR/detached.out" code="$BATS_TEST_TMPDIR/detached.status"
  local done_marker="$BATS_TEST_TMPDIR/detached.done"
  rm -f "$out" "$code" "$done_marker"
  (
    local rc=0
    { "$SOCKER" run "$@" 2>&1 || rc=$?; echo "$rc" >"$code"; } | cat >"$out"
    touch "$done_marker"
  ) 3>&- &
  wait_for_path "$done_marker" 50 || return 1
  status="$(cat "$code")"
  output="$(cat "$out")"
}

# start_foreground NAME ARGS...: starts "socker run --name NAME ARGS" in the background. Its exit
# code is written to $BATS_TEST_TMPDIR/NAME.code when it ends.
start_foreground() {
  local name="$1"
  shift
  (
    # bats runs tests with "set -e", so a failing command must not end the subshell early
    local rc=0
    "$SOCKER" run --name "$name" "$@" >/dev/null 2>&1 </dev/null || rc=$?
    echo "$rc" >"$BATS_TEST_TMPDIR/$name.code"
  ) 3>&- &
}

# The same helpers task 5 uses, to count the scopes systemd made.
scope_count() {
  local dir n=0
  for dir in "/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice"/run-*.scope; do
    [ -e "$dir" ] && n=$((n + 1))
  done
  echo "$n"
}

wait_scopes_gone() {
  local before="$1" i
  for ((i = 0; i < 50; i++)); do
    [ "$(scope_count)" -le "$before" ] && return 0
    sleep 0.1
  done
  echo "scopes: allowed $before, have $(scope_count)" >&3
  return 1
}

LONG='touch /tmp/ready; sleep 300'

@test "ps on a fresh home works, shows only the header, and creates the folders" {
  local fresh="$BATS_TEST_TMPDIR/fresh"
  SOCKER_HOME="$fresh" run --separate-stderr "$SOCKER" ps
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "${lines[0]}" =~ NAME.*IMAGE.*COMMAND.*STATUS ]]
  [ -d "$fresh/images" ]
  [ -d "$fresh/containers" ]
}

@test "the help for run lists -d, and ps, logs and rm print a usage" {
  run "$SOCKER" run --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--detach"* ]]
  for cmd in ps logs rm; do
    run "$SOCKER" "$cmd" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage"* ]]
    [[ "$output" == *"$cmd"* ]]
  done
}

@test "run -d returns at once, prints the name, and the container keeps running" {
  local began=$SECONDS
  start_detached -d --name bg tiny sh -c "$LONG"
  [ "$status" -eq 0 ]
  [ "$output" = "bg" ]
  [ $((SECONDS - began)) -lt 8 ]
  wait_for_path "$(dir_of bg)/upper/tmp/ready"
  run "$SOCKER" ps
  [ "$status" -eq 0 ]
  [[ "$output" == *"bg"*"running"* ]]
}

@test "without --name a detached run prints a generated name, and ps shows image and command" {
  start_detached --detach tiny sleep 300
  [ "$status" -eq 0 ]
  [[ "$output" == sock-* ]]
  local name="$output"
  wait_for_path "$(dir_of "$name")/pid"
  run "$SOCKER" ps
  [[ "$output" == *"$name"*"tiny"*"sleep 300"*"running"* ]]
}

@test "a name that is in use is refused for -d too, and the first container is not disturbed" {
  start_detached -d --name dup tiny sh -c "$LONG"
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of dup)/upper/tmp/ready"
  run --separate-stderr "$SOCKER" run -d --name dup tiny true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"dup"* ]]
  run "$SOCKER" ps
  [[ "$output" == *"dup"*"running"* ]]
}

@test "ps shows a foreground container while it runs, and it has no log" {
  start_foreground fg tiny sh -c "$LONG"
  wait_for_path "$(dir_of fg)/upper/tmp/ready"
  run "$SOCKER" ps
  [[ "$output" == *"fg"*"tiny"*"running"* ]]
  run --separate-stderr "$SOCKER" logs fg
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"fg"* ]]
  run "$SOCKER" rm -f fg
  [ "$status" -eq 0 ]
}

@test "a stopped container is hidden by ps and shown by ps -a with its exit code" {
  start_detached -d --name finished tiny sh -c 'echo hi; exit 3'
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of finished)/exitcode"
  run "$SOCKER" ps
  [[ "$output" != *"finished"* ]]
  run "$SOCKER" ps -a
  [ "$status" -eq 0 ]
  [[ "$output" == *"finished"*"tiny"*"exited (3)"* ]]
}

@test "logs prints what a detached container wrote, from both streams, also after it ended" {
  start_detached -d --name talker tiny sh -c 'echo one; echo two >&2; sleep 1; echo three'
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of talker)/exitcode"
  run "$SOCKER" logs talker
  [ "$status" -eq 0 ]
  [[ "$output" == *"one"* ]]
  [[ "$output" == *"two"* ]]
  [[ "$output" == *"three"* ]]
}

@test "logs refuses a missing name and an unknown container" {
  run --separate-stderr "$SOCKER" logs
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  run --separate-stderr "$SOCKER" logs nosuch
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"nosuch"* ]]
  run --separate-stderr "$SOCKER" logs --bogus
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  run --separate-stderr "$SOCKER" logs one two
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
}

@test "logs -f follows a running container, prints its last line, and returns when it stops" {
  start_detached -d --name follower tiny sh -c 'echo first; touch /tmp/ready; sleep 2; echo last'
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of follower)/upper/tmp/ready"
  local began=$SECONDS
  # "timeout" turns a follow that never ends into a failure (status 124) and not a hang
  run timeout 20 "$SOCKER" logs -f follower
  [ "$status" -eq 0 ]
  [[ "$output" == *"first"* ]]
  [[ "$output" == *"last"* ]]
  [ $((SECONDS - began)) -lt 15 ]
}

@test "logs -f on a stopped container prints the log and returns at once, with the flag in either place" {
  start_detached -d --name stopped tiny sh -c 'echo hi; exit 3'
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of stopped)/exitcode"
  run timeout 10 "$SOCKER" logs -f stopped
  [ "$status" -eq 0 ]
  [[ "$output" == *"hi"* ]]
  run timeout 10 "$SOCKER" logs stopped --follow
  [ "$status" -eq 0 ]
  [[ "$output" == *"hi"* ]]
}

@test "logs -f on a foreground container is refused, because it has no log" {
  start_foreground fgf tiny sh -c "$LONG"
  wait_for_path "$(dir_of fgf)/upper/tmp/ready"
  run --separate-stderr timeout 10 "$SOCKER" logs -f fgf
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"fgf"* ]]
  run "$SOCKER" rm -f fgf
  [ "$status" -eq 0 ]
}

@test "rm deletes a stopped container with everything in its layer, and prints its name" {
  start_detached -d --name junk tiny sh -c 'mkdir -p /tmp/d/e; echo x > /tmp/d/e/f; rm /etc/socker-image; exit 0'
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of junk)/exitcode"
  [ -d "$(dir_of junk)" ]
  run "$SOCKER" rm junk
  [ "$status" -eq 0 ]
  [ "$output" = "junk" ]
  [ ! -e "$(dir_of junk)" ]
  run "$SOCKER" ps -a
  [[ "$output" != *"junk"* ]]
}

@test "rm refuses a running container and leaves it alone" {
  start_detached -d --name busy tiny sh -c "$LONG"
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of busy)/upper/tmp/ready"
  run --separate-stderr "$SOCKER" rm busy
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"busy"* ]]
  [ -d "$(dir_of busy)" ]
  run "$SOCKER" ps
  [[ "$output" == *"busy"*"running"* ]]
}

@test "rm -f stops a running container quickly, even though its PID 1 ignores TERM, and deletes it" {
  start_detached -d --name stubborn tiny sh -c "$LONG"
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of stubborn)/upper/tmp/ready"
  local pid child
  pid="$(cat "$(dir_of stubborn)/pid")"
  child="$(pgrep -P "$pid" | head -1)"
  [ -n "$child" ]
  local began=$SECONDS
  run "$SOCKER" rm -f stubborn
  [ "$status" -eq 0 ]
  [ "$output" = "stubborn" ]
  [ $((SECONDS - began)) -lt 8 ]
  wait_dead "$pid"
  wait_dead "$child"
  [ ! -e "$(dir_of stubborn)" ]
}

@test "rm refuses no name, an unknown name and a bad name, and still removes the good ones" {
  run --separate-stderr "$SOCKER" rm
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  run --separate-stderr "$SOCKER" rm nosuch
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"nosuch"* ]]
  run --separate-stderr "$SOCKER" rm ../etc
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"../etc"* ]]
  start_detached -d --name ok tiny true
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of ok)/exitcode"
  run --separate-stderr "$SOCKER" rm nosuch ../etc ok
  [ "$status" -ne 0 ]
  [ ! -e "$(dir_of ok)" ]
}

@test "TERM and HUP on a foreground run stop the container, delete its folder, and give 143 and 129" {
  local pair sig code name pid child sp
  for pair in TERM:143 HUP:129; do
    sig="${pair%%:*}"
    code="${pair##*:}"
    name="sig-${sig,,}"
    start_foreground "$name" tiny sh -c "$LONG"
    wait_for_path "$(dir_of "$name")/upper/tmp/ready"
    pid="$(cat "$(dir_of "$name")/pid")"
    pid_ok "$pid"
    child="$(pgrep -P "$pid" | head -1)"
    [ -n "$child" ]
    # the recorded pid is unshare, and its parent is the socker run that waits for it
    sp="$(ps -o ppid= -p "$pid" | tr -d ' ')"
    pid_ok "$sp"
    kill "-$sig" "$sp"
    wait_for_path "$BATS_TEST_TMPDIR/$name.code" 100
    [ "$(cat "$BATS_TEST_TMPDIR/$name.code")" -eq "$code" ]
    wait_dead "$pid"
    wait_dead "$child"
    [ ! -e "$(dir_of "$name")" ]
  done
}

@test "a pid file whose number now belongs to another process is stale, and rm -f leaves that process alone" {
  local other name
  sleep 300 3>&- &
  other=$!
  # reused: the start time does not match; legacy: no start time was recorded
  for name in reused legacy; do
    mkdir -p "$(dir_of "$name")"
    echo "$other" >"$(dir_of "$name")/pid"
  done
  echo 1 >"$(dir_of reused)/pidstart"
  run "$SOCKER" ps -a
  [[ "$(grep -w reused <<< "$output")" == *stale* ]]
  [[ "$(grep -w legacy <<< "$output")" == *stale* ]]
  run "$SOCKER" rm -f reused legacy
  [ "$status" -eq 0 ]
  [ ! -e "$(dir_of reused)" ]
  [ ! -e "$(dir_of legacy)" ]
  kill -0 "$other"
  kill "$other"
}

@test "an error message prints a name as it was given, backslashes included" {
  run --separate-stderr "$SOCKER" rm 'a\cb'
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"'a\\cb'"* ]]
}

@test "a run killed with KILL leaves a container that ps shows as running, then stale, and rm removes it" {
  start_foreground orphan tiny sh -c "$LONG"
  wait_for_path "$(dir_of orphan)/upper/tmp/ready"
  local pid sp
  pid="$(cat "$(dir_of orphan)/pid")"
  pid_ok "$pid"
  sp="$(ps -o ppid= -p "$pid" | tr -d ' ')"
  pid_ok "$sp"
  kill -KILL "$sp"
  # nothing could clean up, so the container goes on
  run "$SOCKER" ps
  [[ "$output" == *"orphan"*"running"* ]]
  kill -KILL "$pid"
  wait_dead "$pid"
  run "$SOCKER" ps
  [[ "$output" != *"orphan"* ]]
  run "$SOCKER" ps -a
  [[ "$output" == *"orphan"*"stale"* ]]
  run "$SOCKER" rm orphan
  [ "$status" -eq 0 ]
  [ ! -e "$(dir_of orphan)" ]
}

@test "a limit works together with -d, and nothing is left behind after rm" {
  systemd-run --user --scope --quiet -p MemoryMax=64M -p TasksMax=64 true 2>/dev/null ||
    skip "systemd --user cannot create a scope with limits here"
  local before
  before="$(scope_count)"
  # shellcheck disable=SC2016
  start_detached -d --name limited --memory 20M tiny sh -c 'echo started; x=$(head -c 60000000 /dev/zero | tr "\0" a); echo "survived ${#x}"'
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of limited)/exitcode"
  run "$SOCKER" logs limited
  [[ "$output" == *"started"* ]]
  [[ "$output" != *"survived"* ]]
  run "$SOCKER" ps -a
  [[ "$output" == *"limited"*"exited"* ]]
  run "$SOCKER" rm limited
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$SOCKER_HOME/containers")" ]
  wait_scopes_gone "$before"
  [ "$(grep -c "$SOCKER_HOME" /proc/self/mountinfo)" -eq 0 ]
}
