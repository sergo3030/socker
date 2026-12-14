#!/usr/bin/env bats
# Task 4: layers (overlayfs).
# Run from the project root:  bats tests/
#
# The behaviour: the image is read-only. Every "socker run" gets its own writable
# layer on top of it, in $SOCKER_HOME/containers/NAME/ (NAME comes from --name,
# or a random default). Changes made inside go to that layer, never to the image,
# and the layer is deleted when the container exits. Two containers from the same
# image can run at once.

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

teardown() {
  # A failed test can leave a layer behind. overlayfs makes its work/ folder
  # unreadable, so the owner needs access back before the folder can be deleted.
  chmod -R u+rwx "$SOCKER_HOME/containers" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/containers"
}

# Everything that identifies the image folder: names, types, modes, sizes,
# modification times and the content of one file.
image_snapshot() {
  (cd "$ROOTFS" && find . -printf '%p %y %m %s %T@\n' | sort && cat etc/socker-image)
}

layers_left() {
  ls -A "$SOCKER_HOME/containers" 2>/dev/null
}

@test "changes made inside never reach the image folder" {
  before="$(image_snapshot)"
  run "$SOCKER" run tiny sh -c 'echo changed >/etc/socker-image; echo new >/newfile; rm /bin/ls; mkdir /newdir; rm -r /home /etc'
  [ "$status" -eq 0 ]
  [ "$(image_snapshot)" = "$before" ]
}

@test "inside, an image file can be changed and an image folder with files in it can be deleted" {
  run "$SOCKER" run tiny sh -c 'echo changed >/etc/socker-image && cat /etc/socker-image && rm -r /etc && test ! -e /etc && echo gone'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "changed" ]
  [ "${lines[1]}" = "gone" ]
}

@test "the next run starts clean: it does not see what an earlier run changed" {
  run "$SOCKER" run tiny sh -c 'echo x >/tmp/marker && echo written'
  [ "$status" -eq 0 ]
  run "$SOCKER" run tiny sh -c 'test ! -e /tmp/marker && echo clean'
  [ "$status" -eq 0 ]
  [ "$output" = "clean" ]
}

@test "while it runs, the layer is the folder containers/NAME with upper, work and merged, and it is gone after" {
  "$SOCKER" run --name box tiny sh -c 'touch /tmp/ready; sleep 3' 3>&- &
  pid=$!
  wait_for_path "$SOCKER_HOME/containers/box/upper/tmp/ready"
  [ -d "$SOCKER_HOME/containers/box/upper" ]
  [ -d "$SOCKER_HOME/containers/box/work" ]
  [ -d "$SOCKER_HOME/containers/box/merged" ]
  s=0
  wait "$pid" || s=$?
  [ "$s" -eq 0 ]
  [ ! -e "$SOCKER_HOME/containers/box" ]
}

@test "the layer is deleted and the exit code kept when the command fails" {
  "$SOCKER" run --name failing tiny sh -c 'touch /tmp/ready; sleep 2; exit 3' 3>&- &
  pid=$!
  wait_for_path "$SOCKER_HOME/containers/failing/upper/tmp/ready"
  s=0
  wait "$pid" || s=$?
  [ "$s" -eq 3 ]
  [ -z "$(layers_left)" ]
}

@test "changes land in the layer, and the layer is still deleted with its deletions" {
  "$SOCKER" run --name busy tiny sh -c 'echo changed >/etc/socker-image; rm /bin/ls; rm -r /home; touch /tmp/ready; sleep 2' 3>&- &
  pid=$!
  wait_for_path "$SOCKER_HOME/containers/busy/upper/tmp/ready"
  [ "$(cat "$SOCKER_HOME/containers/busy/upper/etc/socker-image")" = "changed" ]
  s=0
  wait "$pid" || s=$?
  [ "$s" -eq 0 ]
  [ -z "$(layers_left)" ]
}

@test "while it runs, the image folder has no .old folder" {
  "$SOCKER" run tiny sh -c 'touch /tmp/ready; sleep 3' 3>&- &
  pid=$!
  wait_for_path "$SOCKER_HOME/containers/"*"/upper/tmp/ready"
  [ ! -e "$ROOTFS/.old" ]
  s=0
  wait "$pid" || s=$?
  [ "$s" -eq 0 ]
}

@test "two containers from the same image run at the same time and do not see each other's changes" {
  "$SOCKER" run --name a tiny sh -c 'echo A >/tmp/f; touch /tmp/ready; sleep 2; cat /tmp/f' >"$BATS_TEST_TMPDIR/a.out" 3>&- &
  pa=$!
  "$SOCKER" run --name b tiny sh -c 'echo B >/tmp/f; touch /tmp/ready; sleep 2; cat /tmp/f' >"$BATS_TEST_TMPDIR/b.out" 3>&- &
  pb=$!
  wait_for_path "$SOCKER_HOME/containers/a/upper/tmp/ready"
  wait_for_path "$SOCKER_HOME/containers/b/upper/tmp/ready"
  sa=0; sb=0
  wait "$pa" || sa=$?
  wait "$pb" || sb=$?
  [ "$sa" -eq 0 ]
  [ "$sb" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/a.out")" = "A" ]
  [ "$(cat "$BATS_TEST_TMPDIR/b.out")" = "B" ]
  [ -z "$(layers_left)" ]
}

@test "a name that is already in use is refused and the running container is not disturbed" {
  "$SOCKER" run --name dup tiny sh -c 'touch /tmp/ready; sleep 3; echo alive' >"$BATS_TEST_TMPDIR/dup.out" 3>&- &
  pid=$!
  wait_for_path "$SOCKER_HOME/containers/dup/upper/tmp/ready"
  run --separate-stderr "$SOCKER" run --name dup tiny true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"dup"* ]]
  [[ "$stderr" == *"ERROR"* ]]
  [ -z "$output" ]
  [ -d "$SOCKER_HOME/containers/dup/upper" ]
  s=0
  wait "$pid" || s=$?
  [ "$s" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/dup.out")" = "alive" ]
}

@test "a container name that is not a plain folder name is refused" {
  for name in "../escape" "a/b" ".hidden" ""; do
    run --separate-stderr "$SOCKER" run --name "$name" tiny true
    [ "$status" -eq 1 ]
    [ -n "$stderr" ]
    [ -z "$output" ]
  done
  [ ! -e "$SOCKER_HOME/escape" ]
  [ -z "$(layers_left)" ]
}

@test "an image with a tag in its folder name and a container name with a comma and a colon both run" {
  cp -a "$SOCKER_HOME/images/tiny" "$SOCKER_HOME/images/tiny:1"
  run "$SOCKER" run tiny:1 cat /etc/socker-image
  rm -rf "$SOCKER_HOME/images/tiny:1"
  [ "$status" -eq 0 ]
  [ "$output" = "tiny-busybox" ]
  run "$SOCKER" run --name 'a,b:c' tiny cat /etc/socker-image
  [ "$status" -eq 0 ]
  [ "$output" = "tiny-busybox" ]
}

@test "starting a container does not copy the image" {
  "$SOCKER" run --name small tiny sh -c 'touch /tmp/ready; sleep 2' 3>&- &
  pid=$!
  wait_for_path "$SOCKER_HOME/containers/small/upper/tmp/ready"
  image_kb="$(du -sk "$ROOTFS" | cut -f1)"
  layer_kb="$(du -sk "$SOCKER_HOME/containers/small/upper" | cut -f1)"
  [ "$layer_kb" -lt $((image_kb / 4)) ]
  s=0
  wait "$pid" || s=$?
  [ "$s" -eq 0 ]
}
