#!/usr/bin/env bats
# Task 7: pull (and images). Run from the project root:  bats tests/
#
# These tests never touch the network. They use a fake registry on 127.0.0.1 (see
# tests/fake_registry.py and tests/registry.bash). socker supports only Docker Hub, but the two
# addresses it talks to can be set: SOCKER_REGISTRY (default https://registry-1.docker.io) and
# SOCKER_AUTH_URL (default https://auth.docker.io/token). The tests point them at the fake one.
# The test image helper needs python3 and busybox-static.
#
# The behaviour:
#   socker pull IMAGE        IMAGE is NAME or NAME:TAG, an official image of the registry, so
#                            it is the repository library/NAME. NAME is lowercase letters,
#                            digits, dots, dashes and underscores. A missing tag means latest.
#                            It checks the reference and that curl and jq exist BEFORE it does
#                            anything else, then:
#       - asks the token service for a token (GET SOCKER_AUTH_URL?service=registry.docker.io
#         &scope=repository:library/NAME:pull) and sends it with every request to the registry.
#       - takes the manifest for linux and this machine's architecture (amd64 for x86_64,
#         arm64 for aarch64) from the index, and downloads its config and layers.
#       - checks the sha256 of every blob against its digest, BEFORE using it. A digest from
#         the registry must be "sha256:" and 64 lowercase hex digits. Anything else is refused,
#         and never put into a URL.
#       - applies the layers in order into ONE folder (images/NAME/rootfs): a later file
#         replaces an earlier one, a file called .wh.X deletes X, and a file called
#         .wh..wh..opq empties the folder it is in (what the folder held from earlier layers).
#         The .wh. files themselves are not kept. Nothing may be written or deleted outside
#         the image folder, whatever the names in the layer say.
#       - keeps manifest.json, config.json and a file digest (the manifest's digest) in
#         images/NAME/, and prints NAME on stdout.
#       The image is built in a temporary folder inside images/ whose name starts with a dot,
#       and moved into place at the end, so a failed pull leaves nothing behind.
#       The folder is named as typed, except that ":latest" is dropped: "pull multi:1.0"
#       makes images/multi:1.0, "pull multi:latest" and "pull multi" both make images/multi.
#       An image that already exists is refused (a running container uses its rootfs).
#   socker images            a header line (NAME DIGEST LAYERS) and one line per image, sorted by
#                            name: the first 12 hex digits of the digest and the number of layers,
#                            or "-" and "-" for an image that was not pulled. Folders that start
#                            with a dot are not images.
#
# Every error goes to stderr, starts with ERROR, and ends with exit code not 0.

# shellcheck disable=SC2154  # bats sets $stderr after "run --separate-stderr"
bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"

load rootfs
load registry

setup_file() {
  start_fake_registries || exit 1
}

teardown_file() {
  stop_fake_registries
}

host_arch() {
  case "$(uname -m)" in
    x86_64) echo amd64 ;;
    aarch64 | arm64) echo arm64 ;;
    *) echo unsupported ;;
  esac
}

rootfs_of() { echo "$SOCKER_HOME/images/$1/rootfs"; }

setup() {
  [ "$(host_arch)" != unsupported ] || skip "the fake registry has only amd64 and arm64 images"
  command -v jq >/dev/null || skip "jq is not installed"
  command -v curl >/dev/null || skip "curl is not installed"
  export SOCKER_HOME="$BATS_TEST_TMPDIR/home"
  export SOCKER_REGISTRY="$REGISTRY_URL"
  export SOCKER_AUTH_URL="$REGISTRY_URL/token"
  mkdir -p "$SOCKER_HOME"
  : >"$REGISTRY_DIR/requests.log"
}

@test "the help for pull and images prints a usage" {
  for cmd in pull images; do
    run "$SOCKER" "$cmd" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage"* ]]
    [[ "$output" == *"$cmd"* ]]
  done
}

@test "pull refuses a missing or bad reference before it asks the registry anything" {
  run --separate-stderr "$SOCKER" pull
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  local ref
  for ref in a/b user/repo UPPER .hidden "x:" "x:bad tag" ":latest" "../etc"; do
    run --separate-stderr "$SOCKER" pull "$ref"
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"ERROR"* ]]
  done
  [ ! -s "$REGISTRY_DIR/requests.log" ]
  [ -z "$(ls -A "$SOCKER_HOME/images")" ]
}

@test "pull names the tool that is missing, before it does anything else" {
  local tool name bin="$BATS_TEST_TMPDIR/bin"
  for tool in jq curl; do
    rm -rf "$bin"
    mkdir -p "$bin"
    for name in bash mkdir date curl jq; do
      [ "$name" = "$tool" ] || ln -s "$(command -v "$name")" "$bin/$name"
    done
    # "run env PATH=..." and not "PATH=... run": bats itself needs mktemp and the like
    run --separate-stderr env PATH="$bin" "$SOCKER" pull tiny
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"$tool"* ]]
  done
  [ ! -s "$REGISTRY_DIR/requests.log" ]
}

@test "pull downloads an image into images/NAME/rootfs and records its manifest, config and digest" {
  run --separate-stderr "$SOCKER" pull tiny
  [ "$status" -eq 0 ]
  [ "$output" = "tiny" ]
  [ -x "$(rootfs_of tiny)/bin/busybox" ]
  [ "$(cat "$(rootfs_of tiny)/etc/pulled")" = "tiny pulled" ]
  [ "$(jq -r .architecture "$SOCKER_HOME/images/tiny/config.json")" = "$(host_arch)" ]
  [ "$(jq -r '.layers | length' "$SOCKER_HOME/images/tiny/manifest.json")" -eq 1 ]
  # the right platform was chosen: the digest is the one of this machine's manifest
  [ "$(cat "$SOCKER_HOME/images/tiny/digest")" = "$(cat "$REGISTRY_DIR/expected/tiny.$(host_arch)")" ]
  # nothing else is left in images/, no temporary folder
  [ "$(ls -A "$SOCKER_HOME/images")" = "tiny" ]
  # the client asked Docker's token service for a pull token for this repository
  grep -q '^GET /token?service=registry.docker.io&scope=repository:library/tiny:pull$' "$REGISTRY_DIR/requests.log"
}

@test "a tag is part of the name, and :latest is the same as no tag" {
  run "$SOCKER" pull multi:1.0
  [ "$status" -eq 0 ]
  [ "$output" = "multi:1.0" ]
  [ -d "$(rootfs_of multi:1.0)" ]
  run "$SOCKER" pull multi:latest
  [ "$status" -eq 0 ]
  [ "$output" = "multi" ]
  [ -d "$(rootfs_of multi)" ]
  run --separate-stderr "$SOCKER" pull multi
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"multi"* ]]
}

@test "layers are applied in order: later files win, whiteouts delete, an opaque marker empties a folder" {
  run "$SOCKER" pull multi
  [ "$status" -eq 0 ]
  local r
  r="$(rootfs_of multi)"
  [ "$(cat "$r/etc/greeting")" = "from layer 2" ]
  [ "$(cat "$r/added.txt")" = "added" ]
  [ "$(cat "$r/keep.txt")" = "kept" ]
  [ ! -e "$r/gone.txt" ]
  [ "$(ls "$r/old")" = "c" ]
  [ -z "$(find "$r" -name '.wh.*')" ]
  [ "$(jq -r '.layers | length' "$SOCKER_HOME/images/multi/manifest.json")" -eq 3 ]
}

@test "a pulled image runs, and the container sees the merged layers" {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
  run "$SOCKER" pull multi
  [ "$status" -eq 0 ]
  run "$SOCKER" run multi sh -c 'cat /etc/greeting; ls /old; test ! -e /gone.txt && echo gone'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "from layer 2" ]
  [ "${lines[1]}" = "c" ]
  [ "${lines[2]}" = "gone" ]
  [ -z "$(ls -A "$SOCKER_HOME/containers")" ]
}

@test "pulling an image that is already there is refused and leaves the first copy alone" {
  run "$SOCKER" pull tiny
  [ "$status" -eq 0 ]
  touch "$(rootfs_of tiny)/etc/marker"
  run --separate-stderr "$SOCKER" pull tiny
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"tiny"* ]]
  [ -e "$(rootfs_of tiny)/etc/marker" ]
  [ "$(ls -A "$SOCKER_HOME/images")" = "tiny" ]
}

@test "an unknown image or tag is an error that names it, and leaves nothing behind" {
  local ref
  for ref in nosuch multi:nosuch; do
    run --separate-stderr "$SOCKER" pull "$ref"
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"$ref"* ]]
  done
  [ -z "$(ls -A "$SOCKER_HOME/images")" ]
}

@test "a layer or config that does not match its digest is refused, names the digest, and leaves nothing behind" {
  local ref
  for ref in badblob badconfig; do
    run --separate-stderr "$SOCKER" pull "$ref"
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"sha256:"* ]]
    [ -z "$(ls -A "$SOCKER_HOME/images")" ]
  done
}

@test "a digest that is not sha256 plus 64 hex digits is refused and never used in a request" {
  run --separate-stderr "$SOCKER" pull baddigest
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  run grep -c 'zzzz' "$REGISTRY_DIR/requests.log"
  [ "$output" = "0" ]
  [ -z "$(ls -A "$SOCKER_HOME/images")" ]
}

@test "an image with no linux manifest for this machine is refused, names the platform, and leaves nothing behind" {
  run --separate-stderr "$SOCKER" pull noplat
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"linux/$(host_arch)"* ]]
  [ -z "$(ls -A "$SOCKER_HOME/images")" ]
}

@test "a tag that points straight at one image manifest is pulled for this machine and refused for another" {
  run "$SOCKER" pull "single-$(host_arch)"
  [ "$status" -eq 0 ]
  [ "$(cat "$(rootfs_of "single-$(host_arch)")/etc/single")" = "$(host_arch)" ]
  run --separate-stderr "$SOCKER" pull single-s390x
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"linux/s390x"* ]]
  [[ "$stderr" == *"linux/$(host_arch)"* ]]
  [ "$(ls -A "$SOCKER_HOME/images")" = "single-$(host_arch)" ]
}

@test "a whiteout deletes a file whose name has a backslash or a letter outside ASCII" {
  run "$SOCKER" pull whquote
  [ "$status" -eq 0 ]
  local r
  r="$(rootfs_of whquote)"
  [ "$(cat "$r/etc/kept")" = "kept" ]
  [ ! -e "$r/etc/a\\b" ]
  [ ! -e "$r/etc/café" ]
  [ -z "$(find "$r" -name '.wh.*')" ]
}

@test "a layer cannot write or delete outside the image folder, with .. or through a symlink" {
  local d
  for d in "$SOCKER_HOME/victim" "$SOCKER_HOME/images/victim" "$BATS_TEST_TMPDIR/victim"; do
    mkdir -p "$d"
    echo keep >"$d/keep"
  done
  echo secret >"$VICTIM_DIR/secret"
  # the pull may succeed or fail, but it must not reach out of its folder
  "$SOCKER" pull evildots || true
  "$SOCKER" pull evilsym || true
  for d in "$SOCKER_HOME/victim" "$SOCKER_HOME/images/victim" "$BATS_TEST_TMPDIR/victim"; do
    [ -f "$d/keep" ]
  done
  [ -f "$VICTIM_DIR/secret" ]
  [ ! -e "$VICTIM_DIR/dropped.txt" ]
  [ -z "$(find "$BATS_TEST_TMPDIR" -name 'escape.txt')" ]
}

@test "images on a fresh home shows only the header, and creates the folders" {
  local fresh="$BATS_TEST_TMPDIR/fresh"
  SOCKER_HOME="$fresh" run --separate-stderr "$SOCKER" images
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "${lines[0]}" =~ NAME.*DIGEST.*LAYERS ]]
  [ -d "$fresh/images" ]
}

@test "images lists pulled and hand-made images by name, and skips temporary folders" {
  run "$SOCKER" pull multi
  [ "$status" -eq 0 ]
  run "$SOCKER" pull multi:1.0
  [ "$status" -eq 0 ]
  make_tiny_image "$SOCKER_HOME"
  mkdir "$SOCKER_HOME/images/.tmp-junk"
  local prefix
  prefix="$(cut -d: -f2 "$REGISTRY_DIR/expected/multi.$(host_arch)" | cut -c1-12)"
  run --separate-stderr "$SOCKER" images
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  [[ "${lines[0]}" =~ NAME.*DIGEST.*LAYERS ]]
  [[ "${lines[1]}" =~ ^multi[[:space:]]+${prefix}[[:space:]]+3$ ]]
  [[ "${lines[2]}" =~ ^multi:1.0[[:space:]]+${prefix}[[:space:]]+3$ ]]
  [[ "${lines[3]}" =~ ^tiny[[:space:]]+-[[:space:]]+-$ ]]
}
