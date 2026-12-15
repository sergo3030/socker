#!/usr/bin/env bats
# Task 8: networking (network namespace, veth pair, bridge).
# Run from the project root:  bats tests/task8_network.bats
# The tests that build a real bridge need root, and are skipped for a normal user:
#   sudo bats tests/task8_network.bats
#
# The behaviour: "socker run" accepts one new option, before the image:
#   --net MODE      MODE is host (the default: share the host's network, as before),
#                   none (a network of its own with only the loopback interface lo, which is up),
#                   or bridge (a network of its own, connected to a virtual switch in the host).
#                   Any other MODE is refused before anything is created.
# With --net bridge (root only):
#   - a bridge called socker0 exists after the first run. It has the address 10.0.0.1/24, is up, and
#     stays after the containers are gone. A second run reuses it.
#   - each container gets its own address in 10.0.0.0/24, starting at 10.0.0.2, never one that another
#     live container has, even when several containers are started at the same moment. An address that the
#     host already routes somewhere else (a more specific route than the bridge's) is skipped, because
#     replies to it would not reach the container.
#   - inside, there are two interfaces: lo and eth0. eth0 has the address, a default route goes
#     through 10.0.0.1, and both are up.
#   - the host can reach a container, a container can reach the bridge address (10.0.0.1), and two
#     containers can reach each other (ping and TCP).
#   - when the container ends, for any reason, its virtual cable and its address are freed. The next
#     container may get the same address again.
#   - it can be combined with --memory, --cpus and --pids: the container still gets its address, and
#     the limits still apply.
#   - a normal user gets an error that says root, before anything is created.
# "socker ps" has a new last column, IP: the container's address, or - when it has none.
# The tests check behaviour. The names of your functions, files and virtual cables are up to you.
# Read this first: the script must be in a folder root can read. A script in your home folder fails
# for root inside a container ("Permission denied" from unshare). /mnt/c/... works.

# shellcheck disable=SC2154  # bats sets $stderr after "run --separate-stderr"
bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"
BRIDGE=socker0

load rootfs

setup_file() {
  export SOCKER_HOME="$BATS_FILE_TMPDIR/socker-home"
  make_tiny_image "$SOCKER_HOME" || exit 1
  if [ "$EUID" -eq 0 ]; then
    if [ -n "$(ip -br link show master "$BRIDGE" 2>/dev/null)" ]; then
      echo "containers are connected to $BRIDGE: stop them first" >&3
      exit 1
    fi
    ip link del "$BRIDGE" 2>/dev/null || true
    iptables -D FORWARD -i "$BRIDGE" -o "$BRIDGE" -j ACCEPT 2>/dev/null || true
  fi
}

# The bridge and the firewall rule that socker added are the host's, not the test's. Remove them.
teardown_file() {
  if [ "$EUID" -eq 0 ]; then
    ip link del "$BRIDGE" 2>/dev/null || true
    iptables -D FORWARD -i "$BRIDGE" -o "$BRIDGE" -j ACCEPT 2>/dev/null || true
  fi
}

setup() {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
}

teardown() {
  local f p
  for f in "$SOCKER_HOME"/containers/*/pid; do
    [ -f "$f" ] || continue
    p="$(cat "$f")"
    [[ "$p" =~ ^[1-9][0-9]*$ ]] && [ "$p" -gt 1 ] && { kill -KILL "$p" 2>/dev/null || true; }
  done
  [ -z "${LISTENER:-}" ] || kill "$LISTENER" 2>/dev/null || true
  [ -z "${ADDED_ROUTE:-}" ] || ip route del "$ADDED_ROUTE" 2>/dev/null || true
  sleep 0.2
  chmod -R u+rwx "$SOCKER_HOME/containers" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/containers"
}

need_root() {
  [ "$EUID" -eq 0 ] || skip "needs root: run  sudo bats tests/task8_network.bats"
}

dir_of() { echo "$SOCKER_HOME/containers/$1"; }

# links: the names of all network interfaces of the host, sorted, one per line.
links() { ip -o link show | cut -d: -f2 | cut -d@ -f1 | tr -d ' ' | sort; }

# ifaces_inside: run as the command of a container, prints the interface names of its network.
IFACES='tail -n +3 /proc/net/dev | cut -d: -f1 | tr -d " " | sort | tr "\n" " "'

# ps_ip NAME: the IP column that ps shows for NAME.
ps_ip() { "$SOCKER" ps -a | awk -v n="$1" '$1 == n { print $NF }'; }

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

# start_detached ARGS...: runs "socker run ARGS" (give it -d) and sets $status and $output.
start_detached() {
  local out="$BATS_TEST_TMPDIR/detached.out" code="$BATS_TEST_TMPDIR/detached.status"
  local done_marker="$BATS_TEST_TMPDIR/detached.done"
  rm -f "$out" "$code" "$done_marker"
  (
    local rc=0
    { "$SOCKER" run "$@" 2>&1 || rc=$?; echo "$rc" >"$code"; } | cat >"$out"
    touch "$done_marker"
  ) 3>&- &
  wait_for_path "$done_marker" 100 || return 1
  status="$(cat "$code")"
  output="$(cat "$out")"
}

# start_foreground NAME ARGS...: starts "socker run --name NAME ARGS" in the background. Its exit
# code is written to $BATS_TEST_TMPDIR/NAME.code when it ends.
start_foreground() {
  local name="$1"
  shift
  (
    local rc=0
    "$SOCKER" run --name "$name" "$@" >/dev/null 2>&1 </dev/null || rc=$?
    echo "$rc" >"$BATS_TEST_TMPDIR/$name.code"
  ) 3>&- &
}

# first_ip: the address a foreground container sees on its own eth0.
first_ip() {
  "$SOCKER" run --net bridge tiny sh -c 'ip -4 -o addr show eth0' | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p'
}

LONG='touch /tmp/ready; sleep 300'

# ---------- without root ----------

@test "the help for run lists --net" {
  run "$SOCKER" run --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--net"* ]]
}

@test "--net with an unknown mode, or without a value, is refused and nothing is created" {
  run --separate-stderr "$SOCKER" run --net wifi tiny true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"wifi"* ]]
  [[ "$stderr" == *"bridge"* ]]
  run --separate-stderr "$SOCKER" run --net
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"--net"* ]]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
}

@test "by default, and with --net host, the container sees the host's network interfaces" {
  local expected
  expected="$(tail -n +3 /proc/net/dev | cut -d: -f1 | tr -d ' ' | sort | tr '\n' ' ')"
  run "$SOCKER" run tiny sh -c "$IFACES"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
  run "$SOCKER" run --net host tiny sh -c "$IFACES"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ]
}

@test "--net none gives a network of its own with only lo, and lo is up" {
  run "$SOCKER" run --net none tiny sh -c "$IFACES"
  [ "$status" -eq 0 ]
  [ "$output" = "lo " ]
  run "$SOCKER" run --net none tiny ip link show lo
  [ "$status" -eq 0 ]
  [[ "$output" == *"UP"* ]]
}

@test "--net none: the loopback works inside, a server and a client in the same container can talk" {
  run "$SOCKER" run --net none tiny sh -c 'echo pong | nc -l -p 8080 & server=$!; sleep 1; nc -w 2 127.0.0.1 8080; kill $server 2>/dev/null; wait'
  [ "$status" -eq 0 ]
  [[ "$output" == *"pong"* ]]
}

@test "the host's localhost is shared by default and is not there with --net none" {
  python3 - "$BATS_TEST_TMPDIR/port" <<'EOF' &
import socket, sys
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(5)
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
for _ in range(5):
    c, _ = s.accept()
    c.sendall(b"hello-from-host\n")
    c.close()
EOF
  LISTENER=$!
  wait_for_path "$BATS_TEST_TMPDIR/port"
  local port
  port="$(cat "$BATS_TEST_TMPDIR/port")"
  run "$SOCKER" run tiny sh -c "nc -w 2 127.0.0.1 $port || echo refused"
  [[ "$output" == *"hello-from-host"* ]]
  run "$SOCKER" run --net none tiny sh -c "nc -w 2 127.0.0.1 $port || echo refused"
  [[ "$output" == *"refused"* ]]
  [[ "$output" != *"hello-from-host"* ]]
}

@test "ps has an IP column, and shows - for a container without an address" {
  start_detached -d --net none --name quiet tiny sleep 300
  [ "$status" -eq 0 ]
  run "$SOCKER" ps
  [[ "${lines[0]}" =~ NAME.*IMAGE.*COMMAND.*STATUS.*IP ]]
  [ "$(ps_ip quiet)" = "-" ]
}

@test "--net bridge as a normal user is refused with a message that says root, and nothing is created" {
  [ "$EUID" -ne 0 ] || skip "this test checks the refusal for a normal user"
  run --separate-stderr "$SOCKER" run --net bridge tiny true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"root"* ]]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
}

# ---------- with root ----------

@test "--net bridge with --memory, --pids and --cpus: the container reaches the bridge, and nothing is left behind" {
  need_root
  run "$SOCKER" run --net bridge --memory 64m --pids 50 --cpus 0.5 tiny ping -c1 -W2 10.0.0.1
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 packets received"* ]]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
  [ -z "$(ip -br link show master "$BRIDGE")" ]
}

@test "--net bridge with --pids: the container has its address, and the limit still stops a process that starts too many" {
  need_root
  forks='ip -4 -o addr show eth0; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do sleep 3 & done; echo done'
  run --separate-stderr "$SOCKER" run --net bridge --pids 6 tiny sh -c "$forks"
  [[ "$output" == *"inet 10.0.0."* ]]
  [[ "$output" != *"done"* ]]
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
  [ -z "$(ip -br link show master "$BRIDGE")" ]
}

@test "the first bridge run creates socker0 with 10.0.0.1/24, it stays, and a second run reuses it" {
  need_root
  ip link del "$BRIDGE" 2>/dev/null || true
  run "$SOCKER" run --net bridge tiny true
  [ "$status" -eq 0 ]
  run ip -o link show "$BRIDGE"
  [ "$status" -eq 0 ]
  [[ "$output" =~ [\<,]UP[,\>] ]]
  run ip -4 -o addr show "$BRIDGE"
  [[ "$output" == *"10.0.0.1/24"* ]]
  run "$SOCKER" run --net bridge tiny true
  [ "$status" -eq 0 ]
  [ "$(ip -4 -o addr show "$BRIDGE" | grep -c '10.0.0.1/24')" -eq 1 ]
}

@test "inside --net bridge there are lo and eth0, eth0 has an address in 10.0.0.0/24, the route goes through 10.0.0.1" {
  need_root
  run "$SOCKER" run --net bridge tiny sh -c "$IFACES; echo; ip -4 addr show eth0; ip route; ip link show lo"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "eth0 lo " ]]
  [[ "$output" =~ inet\ 10\.0\.0\.([2-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-4])/24 ]]
  [[ "$output" == *"default via 10.0.0.1"* ]]
  [[ "$output" == *"eth0"*"UP"* ]]
  [[ "$output" == *"lo:"*"UP"* ]]
}

@test "an address the host routes elsewhere is skipped: the container gets the next one, and the host reaches it" {
  need_root
  local gw dev ip
  # some hosts have such a route already (cloud machines whose DNS server is 10.0.0.2); add one if it is missing
  if [ -z "$(ip route show 10.0.0.2/32)" ]; then
    read -r _ _ gw _ dev _ <<< "$(ip route show default | head -1)"
    [ -n "$gw" ] || skip "no default route to send 10.0.0.2 through"
    ip route add 10.0.0.2/32 via "$gw" dev "$dev"
    ADDED_ROUTE=10.0.0.2/32
  fi
  start_detached -d --net bridge --name routed tiny sleep 300
  [ "$status" -eq 0 ]
  ip="$(ps_ip routed)"
  [[ "$ip" =~ ^10\.0\.0\.[0-9]+$ ]]
  [ "$ip" != 10.0.0.2 ]
  run ping -c1 -W2 "$ip"
  [ "$status" -eq 0 ]
}

@test "the host can reach a running container, and the container can reach the bridge address" {
  need_root
  start_detached -d --net bridge --name web tiny sleep 300
  [ "$status" -eq 0 ]
  local ip
  ip="$(ps_ip web)"
  [[ "$ip" =~ ^10\.0\.0\.[0-9]+$ ]]
  run ping -c1 -W2 "$ip"
  [ "$status" -eq 0 ]
  run "$SOCKER" run --net bridge tiny ping -c1 -W2 10.0.0.1
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 packets received"* ]]
}

@test "two containers get different addresses and reach each other with ping and TCP" {
  need_root
  start_detached -d --net bridge --name server tiny sh -c 'echo from-server | nc -l -p 8080; sleep 300'
  [ "$status" -eq 0 ]
  local server_ip
  server_ip="$(ps_ip server)"
  [[ "$server_ip" =~ ^10\.0\.0\.[0-9]+$ ]]
  run "$SOCKER" run --net bridge --name client tiny sh -c \
    "ip -4 -o addr show eth0; ping -c1 -W2 $server_ip; for i in 1 2 3 4 5 6 7 8 9 10; do nc -w 2 $server_ip 8080 && break; sleep 0.5; done"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 packets received"* ]]
  [[ "$output" == *"from-server"* ]]
  [[ "$output" != *"inet $server_ip/"* ]]
}

@test "ps shows the address of a running bridge container" {
  need_root
  start_detached -d --net bridge --name seen tiny sleep 300
  [ "$status" -eq 0 ]
  run "$SOCKER" ps
  [[ "$output" =~ seen.*running[[:space:]]+10\.0\.0\.[0-9]+ ]]
}

@test "a bridge run that has ended leaves no virtual cable and no folder, and its address is free again" {
  need_root
  local before first second
  "$SOCKER" run --net bridge tiny true
  before="$(links)"
  first="$(first_ip)"
  [ "$(links)" = "$before" ]
  second="$(first_ip)"
  [ "$first" = "$second" ]
  [ -z "$(ls -A "$SOCKER_HOME/containers")" ]
}

@test "a detached bridge container that ends by itself frees its cable and its address, before rm" {
  need_root
  local before first
  "$SOCKER" run --net bridge tiny true
  before="$(links)"
  first="$(first_ip)"
  start_detached -d --net bridge --name brief tiny true
  [ "$status" -eq 0 ]
  wait_for_path "$(dir_of brief)/exitcode"
  [ "$(links)" = "$before" ]
  [ "$(first_ip)" = "$first" ]
  [ "$(ps_ip brief)" = "-" ]
  run "$SOCKER" rm brief
  [ "$status" -eq 0 ]
}

@test "rm -f of a running bridge container removes its cable and frees its address" {
  need_root
  local before first
  "$SOCKER" run --net bridge tiny true
  before="$(links)"
  start_detached -d --net bridge --name doomed tiny sleep 300
  [ "$status" -eq 0 ]
  first="$(ps_ip doomed)"
  [ "$(links)" != "$before" ]
  run "$SOCKER" rm -f doomed
  [ "$status" -eq 0 ]
  [ "$(links)" = "$before" ]
  [ "$(first_ip)" = "$first" ]
}

@test "TERM on a foreground bridge run stops it, and removes the cable and the folder" {
  need_root
  local before pid sp
  "$SOCKER" run --net bridge tiny true
  before="$(links)"
  start_foreground termed --net bridge tiny sh -c "$LONG"
  wait_for_path "$(dir_of termed)/upper/tmp/ready"
  [ "$(links)" != "$before" ]
  pid="$(cat "$(dir_of termed)/pid")"
  sp="$(ps -o ppid= -p "$pid" | tr -d ' ')"
  kill -TERM "$sp"
  wait_for_path "$BATS_TEST_TMPDIR/termed.code" 100
  [ "$(cat "$BATS_TEST_TMPDIR/termed.code")" -eq 143 ]
  wait_dead "$pid"
  [ "$(links)" = "$before" ]
  [ ! -e "$(dir_of termed)" ]
}

@test "a run killed with KILL leaves a stale bridge container, and rm frees its address" {
  need_root
  local before first pid sp
  "$SOCKER" run --net bridge tiny true
  before="$(links)"
  first="$(first_ip)"
  start_foreground orphan --net bridge tiny sh -c "$LONG"
  wait_for_path "$(dir_of orphan)/upper/tmp/ready"
  pid="$(cat "$(dir_of orphan)/pid")"
  sp="$(ps -o ppid= -p "$pid" | tr -d ' ')"
  kill -KILL "$sp"
  kill -KILL "$pid"
  wait_dead "$pid"
  run "$SOCKER" ps -a
  [[ "$output" == *"orphan"*"stale"* ]]
  run "$SOCKER" rm orphan
  [ "$status" -eq 0 ]
  [ ! -e "$(dir_of orphan)" ]
  [ "$(links)" = "$before" ]
  [ "$(first_ip)" = "$first" ]
}

@test "five containers started at the same moment all get different addresses" {
  need_root
  local i
  local -a pids=()
  for i in 1 2 3 4 5; do
    "$SOCKER" run -d --net bridge --name "p$i" tiny sleep 300 >/dev/null 2>&1 3>&- &
    pids+=($!)
  done
  wait "${pids[@]}"
  run "$SOCKER" ps
  [ "$(echo "$output" | awk '$1 ~ /^p[0-9]$/ { print $NF }' | sort -u | wc -l)" -eq 5 ]
  [ "$(echo "$output" | awk '$1 ~ /^p[0-9]$/ { print $NF }' | grep -c '^10\.0\.0\.')" -eq 5 ]
}
