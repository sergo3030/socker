#!/usr/bin/env bats
# Task 9: a way out of the bridge network (NAT), a way in (-p), and DNS.
# Run from the project root:  bats tests/task9_nat.bats
# Most of these tests need root, and are skipped for a normal user:
#   sudo bats tests/task9_nat.bats
#
# What the tests build for themselves: a second network namespace that plays "the outside world".
# It has the address 192.0.2.2 (a documentation range, nobody uses it), it is joined to the host with
# a cable, the host's end of that cable is 192.0.2.1, and it runs a small server on port 9000 that
# answers "you are ADDRESS", where ADDRESS is the address the client came from. The outside world has
# no route to 10.0.0.0/24, so it can only answer a client whose address it can reach.
#
# The behaviour, for "socker run --net bridge":
#   - the container can open a TCP connection to the outside world. The server there sees the HOST's
#     address (192.0.2.1), not the container's (10.0.0.x): the host rewrites the address (masquerade).
#   - packets are forwarded only if the kernel is told to: after a bridge run, net.ipv4.ip_forward is 1,
#     even if it was 0 before. socker leaves it on.
#   - the rules that make this work are added once and stay after the containers are gone, like the
#     bridge. A second and a third run add nothing new. The masquerade is in an nftables table called
#     "socker" (family ip). The accept rules are in the FORWARD chain of iptables and mention socker0.
#     The bridge traffic must pass the FORWARD chain even where Docker has made its policy DROP.
# A new option for "run", before the image:
#   -p HOST:CONTAINER, --publish HOST:CONTAINER   TCP port HOST of the host is forwarded to port
#                     CONTAINER of the container. It can be given more than once.
#   - it needs --net bridge. With host, none or no --net it is refused, and the message says bridge.
#   - HOST and CONTAINER are whole numbers from 1 to 65535. Anything else is refused, and the message
#     names the value. This is checked before anything else about the network, so a normal user sees
#     the same message. Nothing is created.
#   - a client in the outside world that connects to 192.0.2.1:HOST reaches the container's port, and
#     the container sees the client's own address (192.0.2.2), not the host's.
#   - a client on the host itself reaches the container through any of the host's own addresses
#     (for example the bridge address 10.0.0.1, or 192.0.2.1). Through 127.0.0.1 it does not: the
#     host's loopback stays private, so a connection to 127.0.0.1:HOST is refused as before.
#   - two containers can publish different ports, and one container can publish several. A second
#     container that asks for a HOST port that a live container already publishes is refused before
#     anything is created, and the message names the port.
#   - a HOST port that a program on the host already listens on (on any address, the loopback too) is
#     refused the same way: before anything is created, and the message names the port and says that
#     it is in use. When the program is gone the port is accepted again. A program that starts
#     listening later is not noticed.
#   - when the container ends, in any way (it finishes, TERM, rm -f, KILL and then rm), its ports stop
#     being forwarded and every nftables table that it made is gone. The HOST port can be used again,
#     and a new container that gets the same address does not inherit the old forward.
#   - all the nftables tables that socker makes have names that start with "socker".
# DNS: the file /etc/resolv.conf of the container.
#   - the nameservers are taken from the host's /etc/resolv.conf, or from the file named by the variable
#     SOCKER_RESOLV_CONF if it is set (the tests use that).
#   - with --net host: the container gets the same "nameserver" lines, in the same order.
#   - with --net bridge: the same lines, except that a loopback address (127.x.x.x) is left out, because
#     the container's own loopback is not the host's. If no line is left, or the file is missing, the
#     container gets a public server instead. It always has at least one nameserver line.
#   - with --net none: nothing is written (there is no network to ask).
#   - it is written into the container's own layer, never into the image.
#   - it is only written inside the image's own folder. If /etc of the image is a symlink that leads
#     outside the image, nothing is written, the start fails with a message, and the folder on the host
#     is left alone. If resolv.conf itself is such a symlink, the container gets a normal file there
#     and the file on the host that the link pointed to is left alone.
# The tests check behaviour. The names of your functions and files are up to you.

# shellcheck disable=SC2154  # bats sets $stderr after "run --separate-stderr"
bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"
BRIDGE=socker0
OUT_HOST=192.0.2.1
OUT_PEER=192.0.2.2
P1=18080
P2=18081
P3=18083

load rootfs

# socker_cleanup: remove everything socker added to the host's firewall (what mentions the bridge, and
# every nftables table whose name starts with "socker").
socker_cleanup() {
  local rule t
  if command -v iptables >/dev/null; then
    while read -r rule; do
      [ -n "$rule" ] || continue
      # shellcheck disable=SC2086
      iptables $rule 2>/dev/null || true
    done < <(iptables -S FORWARD 2>/dev/null | grep -- "$BRIDGE" | sed 's/^-A /-D /' || true)
  fi
  if command -v nft >/dev/null; then
    for t in $(nft list tables 2>/dev/null | awk '$2 == "ip" && $3 ~ /^socker/ { print $3 }'); do
      nft delete table ip "$t" 2>/dev/null || true
    done
  fi
  return 0
}

# outside_start: the outside world (see the top of this file).
outside_start() {
  local i
  unshare --net sleep 900 >/dev/null 2>&1 </dev/null 3>&- &
  OUTSIDE_NS=$!
  for ((i = 0; i < 50; i++)); do
    [ "$(readlink "/proc/$OUTSIDE_NS/ns/net")" != "$(readlink /proc/self/ns/net)" ] && break
    sleep 0.05
  done
  ip link add sktout0 type veth peer name sktout1 netns "$OUTSIDE_NS"
  ip addr add "$OUT_HOST/24" dev sktout0
  ip link set sktout0 up
  nsenter --net -t "$OUTSIDE_NS" -- sh -c "ip addr add $OUT_PEER/24 dev sktout1; ip link set sktout1 up; ip link set lo up"
  nsenter --net -t "$OUTSIDE_NS" -- python3 -c '
import socket
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", 9000))
s.listen(5)
while True:
    c, a = s.accept()
    c.sendall(("you are %s\n" % a[0]).encode())
    c.close()' >/dev/null 2>&1 </dev/null 3>&- &
  OUTSIDE_SRV=$!
  for ((i = 0; i < 50; i++)); do
    nsenter --net -t "$OUTSIDE_NS" -- ss -ltn 2>/dev/null | grep -q ':9000 ' && break
    sleep 0.1
  done
  export OUTSIDE_NS OUTSIDE_SRV
}

setup_file() {
  export SOCKER_HOME="$BATS_FILE_TMPDIR/socker-home"
  make_tiny_image "$SOCKER_HOME" || exit 1
  if [ "$EUID" -eq 0 ]; then
    if [ -n "$(ip -br link show master "$BRIDGE" 2>/dev/null)" ]; then
      echo "containers are connected to $BRIDGE: stop them first" >&3
      exit 1
    fi
    ip link del "$BRIDGE" 2>/dev/null || true
    socker_cleanup
    IPF_ORIG="$(cat /proc/sys/net/ipv4/ip_forward)"
    export IPF_ORIG
    outside_start
  fi
}

teardown_file() {
  if [ "$EUID" -eq 0 ]; then
    [ -z "${OUTSIDE_SRV:-}" ] || kill "$OUTSIDE_SRV" 2>/dev/null || true
    [ -z "${OUTSIDE_NS:-}" ] || kill "$OUTSIDE_NS" 2>/dev/null || true
    ip link del sktout0 2>/dev/null || true
    ip link del "$BRIDGE" 2>/dev/null || true
    socker_cleanup
    [ -z "${IPF_ORIG:-}" ] || echo "$IPF_ORIG" >/proc/sys/net/ipv4/ip_forward
  fi
}

setup() {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
  BB="$(command -v busybox)"
}

teardown() {
  local f p
  [ -z "${LISTENER:-}" ] || kill "$LISTENER" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/images/linked"
  for f in "$SOCKER_HOME"/containers/*/pid; do
    [ -f "$f" ] || continue
    p="$(cat "$f")"
    [[ "$p" =~ ^[1-9][0-9]*$ ]] && [ "$p" -gt 1 ] && { kill -KILL "$p" 2>/dev/null || true; }
  done
  sleep 0.2
  chmod -R u+rwx "$SOCKER_HOME/containers" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/containers"
}

need_root() {
  [ "$EUID" -eq 0 ] || skip "needs root: run  sudo bats tests/task9_nat.bats"
}

dir_of() { echo "$SOCKER_HOME/containers/$1"; }

# the command of a container that serves on its port 8000: it says pong, then the line of netstat that
# shows who is connected (so a test can see the client's address). It tells the test when it is ready.
SERVER='touch /tmp/ready; while true; do nc -l -p 8000 -e sh -c "echo pong; netstat -tn | grep :8000"; done'

# serve NAME PUBLISH...: starts a detached bridge container that runs SERVER, with the -p options given,
# and waits until it is ready.
serve() {
  local name="$1"
  shift
  "$SOCKER" run -d --name "$name" --net bridge "$@" tiny sh -c "$SERVER" >/dev/null || return 1
  wait_for_path "$(dir_of "$name")/upper/tmp/ready" 100
}

# ask_from_outside PORT: connect from the outside world to the host's address on PORT, print the answer.
ask_from_outside() { nsenter --net -t "$OUTSIDE_NS" -- "$BB" nc -w 3 "$OUT_HOST" "$1" </dev/null 2>&1; }

# ask_from_host ADDRESS PORT: connect from the host itself.
ask_from_host() { "$BB" nc -w 3 "$1" "$2" </dev/null 2>&1; }

# socker_tables: the names of the nftables tables that socker made, one per line.
socker_tables() { nft list tables 2>/dev/null | awk '$2 == "ip" && $3 ~ /^socker/ { print $3 }'; }

# per_container_tables: the same, without the one table "socker" that is shared and stays.
per_container_tables() { socker_tables | grep -vx socker || true; }

# firewall_state: everything a second run must not change.
firewall_state() {
  { iptables -S FORWARD | grep -- "$BRIDGE"; nft list table ip socker 2>&1; } | sort
}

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

# listen_on ADDRESS PORT: a program that listens on that port until it is killed (the test ends it, and
# teardown makes sure). Waits until the port really shows as listening.
listen_on() {
  local i
  python3 -c '
import socket, sys, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((sys.argv[1], int(sys.argv[2])))
s.listen(1)
time.sleep(120)' "$1" "$2" >/dev/null 2>&1 </dev/null 3>&- &
  LISTENER=$!
  for ((i = 0; i < 50; i++)); do
    [ -z "$(ss -H -ltn "sport = :$2")" ] || return 0
    sleep 0.1
  done
  echo "nothing listens on $1:$2" >&3
  return 1
}

# stop_listener: ends the program of listen_on and waits until the port is free.
stop_listener() {
  local i
  kill "$LISTENER" 2>/dev/null || true
  for ((i = 0; i < 50; i++)); do
    [ -n "$(ss -H -ltn "sport = :$P3")" ] || return 0
    sleep 0.1
  done
  return 1
}

# ---------- without root ----------

@test "the help for run lists -p and --publish" {
  run "$SOCKER" run --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"-p"* ]]
  [[ "$output" == *"--publish"* ]]
}

@test "-p with host, none or no --net is refused, the message says bridge, and nothing is created" {
  run --separate-stderr "$SOCKER" run -p 8080:80 tiny true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"bridge"* ]]
  run --separate-stderr "$SOCKER" run --net host -p 8080:80 tiny true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"bridge"* ]]
  run --separate-stderr "$SOCKER" run --net none --publish 8080:80 tiny true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"bridge"* ]]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
}

@test "-p with a value that is not HOST:CONTAINER, or no value, is refused and the message names the value" {
  local bad
  for bad in 8080 a:80 80:b 0:80 80:0 70000:80 80:70000 8080:80:90 :80 80: -1:80; do
    run --separate-stderr "$SOCKER" run --net bridge -p "$bad" tiny true
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"$bad"* ]]
  done
  run --separate-stderr "$SOCKER" run --net bridge -p
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"-p"* ]]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
}

@test "-p: a host port that a program already listens on is refused before anything is created, and is accepted again when the program is gone" {
  local address
  for address in 0.0.0.0 127.0.0.1; do
    listen_on "$address" "$P3"
    run --separate-stderr "$SOCKER" run --net bridge -p "$P3:80" tiny true
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"ERROR"* ]]
    [[ "$stderr" == *"$P3"* ]]
    [[ "$stderr" == *"in use"* ]]
    [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
    stop_listener
  done
  # nothing listens now: whatever stops this run (a normal user is stopped by the root check), it is not the port
  run --separate-stderr "$SOCKER" run --net bridge -p "$P3:80" tiny true
  [[ "$stderr" != *"in use"* ]]
}

@test "--net host: the container's resolv.conf has the host's nameserver lines, in the same order, and the image is not changed" {
  printf 'search example.test\nnameserver 127.0.0.53\nnameserver 192.0.2.53\nnameserver 198.51.100.7\n' >"$BATS_TEST_TMPDIR/resolv.conf"
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/resolv.conf" run "$SOCKER" run --net host tiny grep '^nameserver' /etc/resolv.conf
  [ "$status" -eq 0 ]
  [ "$output" = "$(grep '^nameserver' "$BATS_TEST_TMPDIR/resolv.conf")" ]
  [ ! -e "$SOCKER_HOME/images/tiny/rootfs/etc/resolv.conf" ]
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/resolv.conf" run "$SOCKER" run tiny grep -c '^nameserver' /etc/resolv.conf
  [ "$status" -eq 0 ]
  [ "$output" = "3" ]
}

@test "--net none writes no resolv.conf: there is no network to ask" {
  printf 'nameserver 192.0.2.53\n' >"$BATS_TEST_TMPDIR/resolv.conf"
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/resolv.conf" run "$SOCKER" run --net none tiny sh -c 'test -e /etc/resolv.conf && echo there || echo absent'
  [ "$status" -eq 0 ]
  [ "$output" = "absent" ]
}

@test "an image whose resolv.conf is a symlink to a file on the host: the container gets its own normal file, and the file on the host is left alone" {
  local victim="$BATS_TEST_TMPDIR/victim"
  printf 'nameserver 192.0.2.99\n' >"$BATS_TEST_TMPDIR/host-resolv.conf"
  echo "victim, before" >"$victim"
  cp -a "$SOCKER_HOME/images/tiny" "$SOCKER_HOME/images/linked"
  mkdir -p "$SOCKER_HOME/images/linked/rootfs/etc"
  ln -sf "$victim" "$SOCKER_HOME/images/linked/rootfs/etc/resolv.conf"
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/host-resolv.conf" run "$SOCKER" run --net host linked cat /etc/resolv.conf
  [ "$status" -eq 0 ]
  [ "$output" = "nameserver 192.0.2.99" ]
  [ "$(cat "$victim")" = "victim, before" ]
  [ -L "$SOCKER_HOME/images/linked/rootfs/etc/resolv.conf" ]
}

@test "an image whose /etc is a symlink to a folder on the host: resolv.conf is not written, the start fails with a message, and the folder on the host is left alone" {
  local victim_dir="$BATS_TEST_TMPDIR/victim-etc"
  printf 'nameserver 192.0.2.99\n' >"$BATS_TEST_TMPDIR/host-resolv.conf"
  mkdir "$victim_dir"
  echo "victim, before" >"$victim_dir/resolv.conf"
  cp -a "$SOCKER_HOME/images/tiny" "$SOCKER_HOME/images/linked"
  rm -rf "$SOCKER_HOME/images/linked/rootfs/etc"
  ln -s "$victim_dir" "$SOCKER_HOME/images/linked/rootfs/etc"
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/host-resolv.conf" run --separate-stderr "$SOCKER" run --net host linked true
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"resolv.conf"* ]]
  [ "$(cat "$victim_dir/resolv.conf")" = "victim, before" ]
  [ "$(ls "$victim_dir")" = "resolv.conf" ]
  [ -z "$(ls -A "$SOCKER_HOME/containers" 2>/dev/null)" ]
}

# ---------- with root ----------

@test "--net bridge: the loopback nameservers of the host are left out of the container's resolv.conf, the others stay" {
  need_root
  printf 'search example.test\nnameserver 127.0.0.53\nnameserver 192.0.2.53\nnameserver 127.1.2.3\nnameserver 198.51.100.7\n' >"$BATS_TEST_TMPDIR/resolv.conf"
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/resolv.conf" run "$SOCKER" run --net bridge tiny grep '^nameserver' /etc/resolv.conf
  [ "$status" -eq 0 ]
  [ "$output" = $'nameserver 192.0.2.53\nnameserver 198.51.100.7' ]
  [ ! -e "$SOCKER_HOME/images/tiny/rootfs/etc/resolv.conf" ]
}

@test "--net bridge: when the host has no usable nameserver, the container still gets one, and it is not a loopback address" {
  need_root
  printf 'nameserver 127.0.0.53\n' >"$BATS_TEST_TMPDIR/only-loopback"
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/only-loopback" run "$SOCKER" run --net bridge tiny grep '^nameserver' /etc/resolv.conf
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  [[ "$output" != *"nameserver 127."* ]]
  SOCKER_RESOLV_CONF="$BATS_TEST_TMPDIR/missing" run "$SOCKER" run --net bridge tiny grep '^nameserver' /etc/resolv.conf
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  [[ "$output" != *"nameserver 127."* ]]
}

@test "--net bridge turns on forwarding in the kernel, and leaves it on" {
  need_root
  echo 0 >/proc/sys/net/ipv4/ip_forward
  run "$SOCKER" run --net bridge tiny true
  [ "$status" -eq 0 ]
  [ "$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ]
}

@test "--net bridge: a container reaches the outside world, and the server there sees the host's address" {
  need_root
  run "$SOCKER" run --net bridge tiny nc -w 3 "$OUT_PEER" 9000
  [ "$status" -eq 0 ]
  [ "$output" = "you are $OUT_HOST" ]
}

@test "the rules are added once: a second and a third run change nothing, and they stay when no container is left" {
  need_root
  run "$SOCKER" run --net bridge tiny true
  [ "$status" -eq 0 ]
  local first
  first="$(firewall_state)"
  [ "$(printf '%s\n' "$first" | grep -c -- "$BRIDGE")" -gt 1 ]
  run "$SOCKER" run --net bridge tiny true
  run "$SOCKER" run --net bridge tiny true
  [ "$(firewall_state)" = "$first" ]
  [ "$(nft list table ip socker | grep -c masquerade)" = "1" ]
  [ -z "$(ls -A "$SOCKER_HOME/containers")" ]
  [ -z "$(ip -br link show master "$BRIDGE")" ]
}

@test "-p: the outside world reaches the container's port, and the container sees the client's own address" {
  need_root
  serve pub -p "$P1:8000"
  run ask_from_outside "$P1"
  [[ "$output" == *"pong"* ]]
  [[ "$output" == *"$OUT_PEER"* ]]
  [[ "$output" != *"$OUT_HOST"* ]]
}

@test "-p: the host reaches the container through its own addresses, but not through 127.0.0.1" {
  need_root
  serve pub -p "$P1:8000"
  run ask_from_host 10.0.0.1 "$P1"
  [[ "$output" == *"pong"* ]]
  run ask_from_host "$OUT_HOST" "$P1"
  [[ "$output" == *"pong"* ]]
  run ask_from_host 127.0.0.1 "$P1"
  [ "$status" -ne 0 ]
  [[ "$output" != *"pong"* ]]
}

@test "-p: two containers with different ports, and one container with two ports, all work" {
  need_root
  serve a -p "$P1:8000"
  "$SOCKER" run -d --name b --net bridge -p "$P2:8000" -p 18082:8001 tiny sh -c 'touch /tmp/ready; while true; do nc -l -p 8000 -e echo from-b-8000; done & while true; do nc -l -p 8001 -e echo from-b-8001; done' >/dev/null
  wait_for_path "$(dir_of b)/upper/tmp/ready" 100
  sleep 1
  run ask_from_outside "$P1"
  [[ "$output" == *"pong"* ]]
  run ask_from_outside "$P2"
  [[ "$output" == *"from-b-8000"* ]]
  run ask_from_outside 18082
  [[ "$output" == *"from-b-8001"* ]]
}

@test "-p: a second container that asks for a HOST port a live container publishes is refused, and nothing is created for it" {
  need_root
  serve first -p "$P1:8000"
  run --separate-stderr "$SOCKER" run -d --name second --net bridge -p "$P1:8000" tiny sleep 300
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"ERROR"* ]]
  [[ "$stderr" == *"$P1"* ]]
  [ ! -e "$(dir_of second)" ]
  run ask_from_outside "$P1"
  [[ "$output" == *"pong"* ]]
  [ "$(ls "$SOCKER_HOME/containers")" = "first" ]
  # the refused run held no address: the next container gets the one right after the first container's
  local first_ip
  first_ip="$(cat "$(dir_of first)/ip")"
  run "$SOCKER" run --net bridge tiny sh -c 'ip -4 -o addr show eth0'
  [[ "$output" == *"10.0.0.$((${first_ip##*.} + 1))/"* ]]
}

@test "-p: rm -f of a running container stops the forwarding and removes its tables" {
  need_root
  serve pub -p "$P1:8000"
  [ -n "$(per_container_tables)" ]
  run "$SOCKER" rm -f pub
  [ "$status" -eq 0 ]
  [ -z "$(per_container_tables)" ]
  run ask_from_outside "$P1"
  [ "$status" -ne 0 ]
  [[ "$output" != *"pong"* ]]
}

@test "-p: a detached container that ends by itself stops the forwarding at once, before rm" {
  need_root
  "$SOCKER" run -d --name short --net bridge -p "$P1:8000" tiny sh -c 'touch /tmp/ready; sleep 2' >/dev/null
  wait_for_path "$(dir_of short)/upper/tmp/ready" 100
  [ -n "$(per_container_tables)" ]
  wait_for_path "$(dir_of short)/exitcode" 100
  [ -z "$(per_container_tables)" ]
  run ask_from_outside "$P1"
  [ "$status" -ne 0 ]
  # the folder of the ended container is still there (until rm), but its port is free for a new container
  serve again -p "$P1:8000"
  run ask_from_outside "$P1"
  [[ "$output" == *"pong"* ]]
  "$SOCKER" rm short
}

@test "-p: TERM on a foreground run stops it, stops the forwarding and removes the tables" {
  need_root
  start_fg() { "$SOCKER" run --name fg --net bridge -p "$P1:8000" tiny sh -c "$SERVER" >/dev/null 2>&1 </dev/null 3>&- & }
  start_fg
  local pid=$!
  wait_for_path "$(dir_of fg)/upper/tmp/ready" 100
  [ -n "$(per_container_tables)" ]
  kill -TERM "$pid"
  wait_dead "$pid"
  [ -z "$(per_container_tables)" ]
  [ ! -e "$(dir_of fg)" ]
  run ask_from_outside "$P1"
  [ "$status" -ne 0 ]
}

@test "-p: a run killed with KILL leaves a stale container, and rm stops the forwarding and removes the tables" {
  need_root
  serve doomed -p "$P1:8000"
  kill -KILL "$(cat "$(dir_of doomed)/pid")"
  sleep 0.5
  run "$SOCKER" rm doomed
  [ "$status" -eq 0 ]
  [ -z "$(per_container_tables)" ]
  run ask_from_outside "$P1"
  [ "$status" -ne 0 ]
}

@test "-p: after a container ends, its HOST port can be used again, and a new container with the same address does not inherit the forward" {
  need_root
  serve old -p "$P1:8000"
  run "$SOCKER" run --net bridge tiny sh -c 'true'
  run "$SOCKER" rm -f old
  [ "$status" -eq 0 ]
  serve again -p "$P1:8000"
  run ask_from_outside "$P1"
  [[ "$output" == *"pong"* ]]
  run "$SOCKER" rm -f again
  # the next container gets the address the others had, and publishes nothing
  "$SOCKER" run -d --name quiet --net bridge tiny sh -c "$SERVER" >/dev/null
  wait_for_path "$(dir_of quiet)/upper/tmp/ready" 100
  run ask_from_outside "$P1"
  [ "$status" -ne 0 ]
  [[ "$output" != *"pong"* ]]
}
