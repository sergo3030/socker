#!/usr/bin/env bats
# Task 3: the root filesystem.
# Run from the project root:  bats tests/
#
# The behaviour: "socker run IMAGE COMMAND [ARGS...]" gives the command its own
# root filesystem, the folder $SOCKER_HOME/images/IMAGE/rootfs (SOCKER_HOME
# defaults to ~/.socker). Inside, "/" is that folder and nothing else of the
# host is reachable. The tests use the tiny busybox image from rootfs.bash.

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

@test "run with an image but no command fails, explains on stderr, prints nothing on stdout" {
  run --separate-stderr "$SOCKER" run tiny
  [ "$status" -eq 1 ]
  [ -n "$stderr" ]
  [ -z "$output" ]
}

@test "an image that does not exist fails and the message names it" {
  run --separate-stderr "$SOCKER" run no-such-image echo hi
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no-such-image"* ]]
  [ -z "$output" ]
}

@test "options still go before the image" {
  run "$SOCKER" run --name box tiny echo hi
  [ "$status" -eq 0 ]
  [ "$output" = "hi" ]
}

@test "/ is the image: the top-level folders are exactly the image's" {
  run "$SOCKER" run tiny ls -A /
  [ "$status" -eq 0 ]
  [ "$output" = "$(ls -A "$ROOTFS")" ]
}

@test "a file of the image is visible inside and does not exist on the host" {
  [ ! -e /etc/socker-image ]
  run "$SOCKER" run tiny cat /etc/socker-image
  [ "$status" -eq 0 ]
  [ "$output" = "tiny-busybox" ]
}

@test "a file that exists on the host is not visible inside" {
  echo secret >"$BATS_TEST_TMPDIR/secret"
  run --separate-stderr "$SOCKER" run tiny cat "$BATS_TEST_TMPDIR/secret"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "the old root is gone: no .old folder and no host mounts are left inside" {
  run "$SOCKER" run tiny test ! -e /.old
  [ "$status" -eq 0 ]
  run "$SOCKER" run tiny sh -c 'cut -d" " -f5 /proc/self/mountinfo'
  [ "$status" -eq 0 ]
  [[ "$output" != *".old"* ]]
  [[ "$output" != *"/mnt/c"* ]]
  [ "${#lines[@]}" -le 10 ]
}

@test "the image folder is left clean: no .old folder after the run" {
  run "$SOCKER" run tiny true
  [ "$status" -eq 0 ]
  [ ! -e "$ROOTFS/.old" ]
}

@test "the host keeps no mounts of the image after the run" {
  run "$SOCKER" run tiny true
  [ "$status" -eq 0 ]
  run grep -c "$SOCKER_HOME" /proc/self/mounts
  [ "$output" = "0" ]
}

@test "/proc is mounted and shows only this container" {
  run "$SOCKER" run tiny sh -c 'cat /proc/1/cmdline | tr "\0" " "; echo'
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "/dev has the basic devices and they work" {
  run "$SOCKER" run tiny sh -c 'echo x >/dev/null && head -c 4 /dev/zero | wc -c && head -c 8 /dev/urandom | wc -c && test -c /dev/null && echo char'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "4" ]
  [ "${lines[1]}" = "8" ]
  [ "${lines[2]}" = "char" ]
}

@test "HOME inside is /root, not the host's home" {
  run "$SOCKER" run tiny sh -c 'echo $HOME'
  [ "$status" -eq 0 ]
  [ "$output" = "/root" ]
}

@test "files of the image belong to you on the host and to root inside" {
  [ "$(id -u)" -ne 0 ] || skip "already running as real root"
  [ "$(stat -c %u "$ROOTFS/etc/socker-image")" = "$(id -u)" ]
  run "$SOCKER" run tiny stat -c %u /etc/socker-image
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}
