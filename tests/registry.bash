# Shared helper for the pull tests (task 7). It needs python3 and the busybox image helper
# in rootfs.bash. The tests never touch the network: they talk to a small fake registry
# (tests/fake_registry.py) on 127.0.0.1.
#
# In setup_file, call:  start_fake_registries
# That builds the registry files and starts a server that asks for a token first (like
# Docker Hub does; its token service is REGISTRY_URL/token), and sets:
#   REGISTRY_URL        the address of the server
#   REGISTRY_DIR        the files it serves (requests.log lists every request)
#   VICTIM_DIR          a folder outside the registry that the "evil" image tries to reach
# In teardown_file, call:  stop_fake_registries

FAKE_REGISTRY="$BATS_TEST_DIRNAME/fake_registry.py"

# wait_for_port_file FILE: print the port number once the server has written it.
wait_for_port_file() {
  local i
  for ((i = 0; i < 100; i++)); do
    if [ -s "$1" ]; then
      cat "$1"
      return 0
    fi
    sleep 0.1
  done
  echo "the fake registry did not start" >&3
  return 1
}

start_fake_registries() {
  command -v python3 >/dev/null || { echo "python3 is needed for the pull tests" >&3; return 1; }
  local base="$BATS_FILE_TMPDIR/base-home"
  make_tiny_image "$base" || return 1
  export REGISTRY_DIR="$BATS_FILE_TMPDIR/registry"
  export VICTIM_DIR="$BATS_FILE_TMPDIR/victim-outside"
  mkdir -p "$VICTIM_DIR"
  python3 "$FAKE_REGISTRY" build "$REGISTRY_DIR" "$base/images/tiny/rootfs" "$VICTIM_DIR" || return 1
  # 3>&- so the server does not keep bats' own output channel open
  python3 "$FAKE_REGISTRY" serve "$REGISTRY_DIR" "$BATS_FILE_TMPDIR/port" >/dev/null 2>&1 3>&- &
  echo $! >"$BATS_FILE_TMPDIR/server.pid"
  local port
  port="$(wait_for_port_file "$BATS_FILE_TMPDIR/port")" || return 1
  export REGISTRY_URL="http://127.0.0.1:$port"
}

stop_fake_registries() {
  local pidfile pid
  for pidfile in "$BATS_FILE_TMPDIR"/server.pid; do
    pid="$(cat "$pidfile" 2>/dev/null)" || continue
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] && [ "$pid" -gt 1 ] && kill "$pid" 2>/dev/null
  done
  return 0
}
