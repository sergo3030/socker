#!/usr/bin/env bats
# Task 2: namespaces. (Updated in task 3: "run" now takes an IMAGE.)
# Run from the project root:  bats tests/
#
# The behaviour: "socker run IMAGE COMMAND [ARGS...]" runs COMMAND inside new
# user, pid, mount, uts and ipc namespaces. The host's network is still shared
# (task 8 changes that). The image is a tiny busybox folder built by rootfs.bash.

bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"

load rootfs

setup_file() {
  export SOCKER_HOME="$BATS_FILE_TMPDIR/socker-home"
  make_tiny_image "$SOCKER_HOME" || exit 1
}

setup() {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
}

@test "run without arguments fails, explains on stderr, prints nothing on stdout" {
  run --separate-stderr "$SOCKER" run
  [ "$status" -eq 1 ]
  [ -n "$stderr" ]
  [ -z "$output" ]
}

@test "run starts the command and shows its output" {
  run "$SOCKER" run tiny echo hello
  [ "$status" -eq 0 ]
  [ "$output" = "hello" ]
}

@test "the exit code of the command is passed through" {
  run "$SOCKER" run tiny sh -c 'exit 7'
  [ "$status" -eq 7 ]
}

@test "arguments with spaces stay in one piece" {
  run "$SOCKER" run tiny sh -c 'echo "$1"' _ "a  b"
  [ "$status" -eq 0 ]
  [ "$output" = "a  b" ]
}

@test "the command is PID 1" {
  run "$SOCKER" run tiny sh -c 'echo $$'
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "the process list is private (the host's processes are not visible)" {
  run "$SOCKER" run tiny sh -c 'ls /proc | grep -c "^[0-9]"'
  [ "$status" -eq 0 ]
  [ "$output" -lt 10 ]
}

@test "you are root inside" {
  run "$SOCKER" run tiny id -u
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "a hostname change stays inside" {
  before="$(hostname)"
  run "$SOCKER" run tiny sh -c 'hostname inner; hostname'
  [ "$status" -eq 0 ]
  [ "$output" = "inner" ]
  [ "$(hostname)" = "$before" ]
}

@test "a mount made inside does not appear on the host" {
  run "$SOCKER" run tiny sh -c 'mount -t tmpfs tmpfs /mnt && grep -q " /mnt tmpfs " /proc/self/mounts && echo yes'
  [ "$status" -eq 0 ]
  [ "$output" = "yes" ]
  run mountpoint -q "$SOCKER_HOME/images/tiny/rootfs/mnt"
  [ "$status" -ne 0 ]
}

@test "user, pid, mnt, uts and ipc namespaces are all new" {
  for type in user pid mnt uts ipc; do
    host="$(readlink /proc/self/ns/$type)"
    run "$SOCKER" run tiny readlink /proc/self/ns/$type
    [ "$status" -eq 0 ]
    [ "$output" != "$host" ]
  done
}

@test "output and errors keep their own streams" {
  run --separate-stderr "$SOCKER" run tiny sh -c 'echo out; echo err >&2'
  [ "$output" = "out" ]
  [[ "$stderr" == *"err"* ]]
}

@test "standard input reaches the command" {
  run bash -c 'echo hi | "$0" run tiny cat' "$SOCKER"
  [ "$status" -eq 0 ]
  [ "$output" = "hi" ]
}

@test "a command that does not exist fails with a message on stderr" {
  run -127 --separate-stderr "$SOCKER" run tiny no-such-command-xyz
  [ "$status" -ne 0 ]
  [ -n "$stderr" ]
}
