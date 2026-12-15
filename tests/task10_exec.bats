#!/usr/bin/env bats
# Task 10: exec, a command inside a running container.
# Run from the project root:  bats tests/task10_exec.bats
# Everything works for a normal user. One test needs root (a container on the bridge network) and is
# skipped for a normal user:  sudo bats tests/task10_exec.bats
#
# The behaviour:
#   socker exec [OPTIONS] NAME COMMAND [ARG...]
#       Runs COMMAND inside the running container NAME. Everything after NAME belongs to the command,
#       also words that start with a dash. The only option of exec itself is -h, --help, and it comes
#       before NAME.
#   - The command runs in the namespaces of the container's first process (the one that is PID 1 inside):
#     user, pid, mount, uts and ipc, and net too when the container has a network of its own (--net none
#     or bridge). With --net host the container has no network namespace of its own, so there is none to
#     join. So the command sees the container's files (also what the container wrote), the container's
#     processes, and its own /proc.
#   - It runs as the container's root user: the same user namespace, so the same mapping of user ids.
#   - It starts in the directory /, and its environment is clean: PATH and HOME are the ones the
#     container's first process gets (PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
#     and HOME=/root), and nothing of the caller's environment is passed on.
#   - Standard input, standard output, standard error and the exit code pass through unchanged. A program
#     that does not exist gives the exit code 127, as in "run".
#   - It works for a container started with -d and for one that runs in the foreground, for all three
#     network modes.
#   - A command that is still running when the container ends ends with it.
#   - In a container started with limits (--memory, --pids, --cpus) the command counts against the same
#     limits: it runs in the container's cgroup, not in the caller's.
#   - The errors go to stderr, start with "exec:", and exit with 1:
#       no name                       the message says "name"
#       a name but no command         the message says "command"
#       an option that does not exist the message says "option" and names it
#       a name with a "/" in it, or one that starts with a dot      "invalid container name"
#       no container of that name     "no such container 'NAME'"
#       a container that is not running (it has ended, or it was killed)
#                                     the message names the container and says "not running"
# The tests check behaviour. The names of your functions and files are up to you.

# shellcheck disable=SC2154  # bats sets $stderr after "run --separate-stderr"
bats_require_minimum_version 1.5.0

SOCKER="${SOCKER:-$BATS_TEST_DIRNAME/../socker}"
CONTAINER_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

load rootfs

# socker_cleanup: what the bridge test leaves on the host (the bridge, its firewall rules and every
# nftables table whose name starts with "socker"), as in the task 9 tests.
socker_cleanup() {
  local rule t
  ip link del socker0 2>/dev/null || true
  if command -v iptables >/dev/null; then
    while read -r rule; do
      [ -n "$rule" ] || continue
      # shellcheck disable=SC2086
      iptables $rule 2>/dev/null || true
    done < <(iptables -S FORWARD 2>/dev/null | grep -- socker0 | sed 's/^-A /-D /' || true)
  fi
  if command -v nft >/dev/null; then
    for t in $(nft list tables 2>/dev/null | awk '$2 == "ip" && $3 ~ /^socker/ { print $3 }'); do
      nft delete table ip "$t" 2>/dev/null || true
    done
  fi
  return 0
}

setup_file() {
  export SOCKER_HOME="$BATS_FILE_TMPDIR/socker-home"
  export ROOTFS="$SOCKER_HOME/images/tiny/rootfs"
  make_tiny_image "$SOCKER_HOME" || exit 1
  if [ "$EUID" -eq 0 ]; then
    if [ -n "$(ip -br link show master socker0 2>/dev/null)" ]; then
      echo "containers are connected to socker0: stop them first" >&3
      exit 1
    fi
    IPF_ORIG="$(cat /proc/sys/net/ipv4/ip_forward)"
    export IPF_ORIG
  fi
}

teardown_file() {
  if [ "$EUID" -eq 0 ]; then
    socker_cleanup
    [ -z "${IPF_ORIG:-}" ] || echo "$IPF_ORIG" >/proc/sys/net/ipv4/ip_forward
  fi
}

setup() {
  unshare --user --map-root-user true 2>/dev/null ||
    skip "user namespaces are not available on this machine"
}

# A test may leave containers (and commands started in them) running: stop them, then delete their folders.
teardown() {
  local f p
  for f in "$SOCKER_HOME"/containers/*/pid; do
    [ -f "$f" ] || continue
    p="$(cat "$f")"
    [[ "$p" =~ ^[1-9][0-9]*$ ]] && [ "$p" -gt 1 ] && { kill -KILL "$p" 2>/dev/null || true; }
  done
  pkill -KILL -f '[s]leep 247' 2>/dev/null || true
  sleep 0.2
  chmod -R u+rwx "$SOCKER_HOME/containers" 2>/dev/null || true
  rm -rf "$SOCKER_HOME/containers"
}

# need_scopes: skip unless systemd can make a scope with limits here (the user's own systemd, or the
# system's for root), as in the task 5 tests.
need_scopes() {
  local user=--user
  [ "$EUID" -ne 0 ] || user=
  systemd-run $user --scope --quiet -p MemoryMax=64M -p TasksMax=64 true 2>/dev/null ||
    skip "systemd cannot create a scope with limits here"
}

need_root() {
  [ "$EUID" -eq 0 ] || skip "needs root: run  sudo bats tests/task10_exec.bats"
}

dir_of() { echo "$SOCKER_HOME/containers/$1"; }

# start NAME [OPTIONS]: a detached container whose first process is a shell that makes /tmp/ready and then
# sleeps. Returns when the container is ready.
start() {
  local name="$1"
  shift
  "$SOCKER" run -d --name "$name" "$@" tiny sh -c 'touch /tmp/ready; sleep 300' >/dev/null || return 1
  wait_for_path "$(dir_of "$name")/upper/tmp/ready" 100
}

# container_pid NAME: the number, on the host, of the container's own process (PID 1 inside). The pid file
# holds the process that made the namespaces (unshare), and the container's process is its child.
container_pid() { pgrep -o -P "$(cat "$(dir_of "$1")/pid")"; }

# ---------- usage and errors ----------

@test "exec --help and -h say how to use it, and exit 0" {
  local option
  for option in -h --help; do
    run --separate-stderr "$SOCKER" exec "$option"
    [ "$status" -eq 0 ]
    [[ "$output" == *Usage* ]]
    [[ "$output" == *NAME* ]]
    [[ "$output" == *COMMAND* ]]
  done
}

@test "exec without a name fails and says that it needs a name" {
  run --separate-stderr "$SOCKER" exec
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exec:"* ]]
  [[ "$stderr" == *name* ]]
}

@test "exec with a name but no command fails and says that it needs a command" {
  start nocmd
  run --separate-stderr "$SOCKER" exec nocmd
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exec:"* ]]
  [[ "$stderr" == *command* ]]
}

@test "exec with an option that does not exist fails, says option and names it" {
  start badopt
  run --separate-stderr "$SOCKER" exec --frobnicate badopt true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exec:"* ]]
  [[ "$stderr" == *option* ]]
  [[ "$stderr" == *--frobnicate* ]]
}

@test "exec refuses a container name with a slash or a leading dot" {
  local bad
  for bad in ../etc .hidden a/b; do
    run --separate-stderr "$SOCKER" exec "$bad" true
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"exec:"* ]]
    [[ "$stderr" == *"invalid container name"* ]]
  done
}

@test "exec on a container that does not exist fails and names it" {
  run --separate-stderr "$SOCKER" exec ghost true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exec:"* ]]
  [[ "$stderr" == *"no such container 'ghost'"* ]]
}

@test "exec on a container that has finished fails: it is not running" {
  "$SOCKER" run -d --name finished tiny true >/dev/null
  wait_for_path "$(dir_of finished)/exitcode"
  run --separate-stderr "$SOCKER" exec finished true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exec:"* ]]
  [[ "$stderr" == *finished* ]]
  [[ "$stderr" == *"not running"* ]]
}

@test "exec on a container that was killed (no process, no exit code) fails: it is not running" {
  local dead
  mkdir -p "$(dir_of killed)"
  dead="$(sh -c 'echo $$')"
  echo "$dead" >"$(dir_of killed)/pid"
  run --separate-stderr "$SOCKER" exec killed true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exec:"* ]]
  [[ "$stderr" == *killed* ]]
  [[ "$stderr" == *"not running"* ]]
}

@test "exec on a container that was removed fails: no such container" {
  start removed
  "$SOCKER" rm -f removed >/dev/null
  run --separate-stderr "$SOCKER" exec removed true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no such container 'removed'"* ]]
}

# ---------- what the command sees ----------

@test "the command sees the files of the container, also what the container wrote" {
  start files
  run "$SOCKER" exec files cat /etc/socker-image
  [ "$status" -eq 0 ]
  [ "$output" = tiny-busybox ]
  run "$SOCKER" exec files ls /tmp
  [ "$status" -eq 0 ]
  [[ "$output" == *ready* ]]
}

@test "what the command writes goes into the container's own layer, and the next exec sees it" {
  start layer
  run "$SOCKER" exec layer sh -c 'echo from-exec > /tmp/from-exec'
  [ "$status" -eq 0 ]
  [ "$(cat "$(dir_of layer)/upper/tmp/from-exec")" = from-exec ]
  [ ! -e "$ROOTFS/tmp/from-exec" ]
  run "$SOCKER" exec layer cat /tmp/from-exec
  [ "$status" -eq 0 ]
  [ "$output" = from-exec ]
}

@test "the command sees the processes of the container, with the first one as PID 1, and no others" {
  start procs
  run "$SOCKER" exec procs ps
  [ "$status" -eq 0 ]
  echo "$output" | grep -Eq '^ *1 +0 +sh '
  echo "$output" | grep -Eq 'sleep 300'
  [ "$(echo "$output" | wc -l)" -le 6 ]
}

@test "the command runs in the user, pid, mount, uts and ipc namespaces of the first process" {
  start spaces
  local ns cpid
  cpid="$(container_pid spaces)"
  for ns in user pid mnt uts ipc; do
    run "$SOCKER" exec spaces readlink "/proc/self/ns/$ns"
    [ "$status" -eq 0 ]
    [ "$output" = "$(readlink "/proc/$cpid/ns/$ns")" ]
  done
}

@test "the command is in the network namespace of the first process: the container's own with --net none, the host's with --net host" {
  local mode cpid
  for mode in none host; do
    start "net-$mode" --net "$mode"
    cpid="$(container_pid "net-$mode")"
    run "$SOCKER" exec "net-$mode" readlink /proc/self/ns/net
    [ "$status" -eq 0 ]
    [ "$output" = "$(readlink "/proc/$cpid/ns/net")" ]
  done
  # the container without a network sees only the loopback: two header lines and "lo"
  run "$SOCKER" exec net-none cat /proc/net/dev
  [ "$(echo "$output" | wc -l)" -eq 3 ]
}

@test "the command is root of the container's user namespace, with the same mapping as the first process" {
  start rootuser
  run "$SOCKER" exec rootuser id -u
  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
  run "$SOCKER" exec rootuser cat /proc/self/uid_map
  [ "$status" -eq 0 ]
  # the line is: 0 HOST-UID 1, with padding. Root on the host maps to itself, a normal user's id to 0.
  # shellcheck disable=SC2086
  set -- $output
  [ "$1 $2 $3" = "0 $EUID 1" ]
}

@test "the command starts in / and gets a clean environment: the container's PATH and HOME, nothing of the caller's" {
  start environ
  cd /tmp
  run env SOCKER_TEST_LEAK=leaked HOME=/home/nobody "$SOCKER" exec environ env
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx "PATH=$CONTAINER_PATH"
  echo "$output" | grep -qx "HOME=/root"
  [[ "$output" != *SOCKER_TEST_LEAK* ]]
  [[ "$output" != */home/nobody* ]]
  run "$SOCKER" exec environ pwd
  [ "$status" -eq 0 ]
  [ "$output" = / ]
}

# ---------- what passes through ----------

@test "standard input goes to the command" {
  start stdin
  run bash -c 'echo hello-from-stdin | "$0" exec stdin cat' "$SOCKER"
  [ "$status" -eq 0 ]
  [ "$output" = hello-from-stdin ]
}

@test "standard output and standard error stay apart" {
  start streams
  run --separate-stderr "$SOCKER" exec streams sh -c 'echo to-out; echo to-err >&2'
  [ "$status" -eq 0 ]
  [ "$output" = to-out ]
  [ "$stderr" = to-err ]
}

@test "the exit code of the command is the exit code of exec" {
  start codes
  run "$SOCKER" exec codes sh -c 'exit 7'
  [ "$status" -eq 7 ]
  run "$SOCKER" exec codes true
  [ "$status" -eq 0 ]
  run "$SOCKER" exec codes false
  [ "$status" -eq 1 ]
}

@test "a program that does not exist gives 127, whether it is given with a path or looked up in PATH" {
  start nosuch
  run "$SOCKER" exec nosuch /bin/nosuchprogram
  [ "$status" -eq 127 ]
  run "$SOCKER" exec nosuch nosuchprogram
  [ "$status" -eq 127 ]
}

@test "the arguments reach the command whole, and words with a dash after the name belong to the command" {
  start words
  run "$SOCKER" exec words sh -c 'echo "[$1]"' ignored 'a  b   c'
  [ "$status" -eq 0 ]
  [ "$output" = "[a  b   c]" ]
  run "$SOCKER" exec words echo -h --help -x
  [ "$status" -eq 0 ]
  [ "$output" = "-h --help -x" ]
  run "$SOCKER" exec words ls -d /etc
  [ "$status" -eq 0 ]
  [ "$output" = /etc ]
}

# ---------- other containers ----------

@test "it works for a container that runs in the foreground" {
  "$SOCKER" run --name fg tiny sh -c 'touch /tmp/ready; sleep 300' </dev/null >/dev/null 2>&1 3>&- &
  wait_for_path "$(dir_of fg)/upper/tmp/ready" 100
  run "$SOCKER" exec fg cat /etc/socker-image
  [ "$status" -eq 0 ]
  [ "$output" = tiny-busybox ]
}

@test "it works for a container with limits, and two commands at the same time" {
  start limited --memory 64m --pids 20
  "$SOCKER" exec limited sh -c 'sleep 1; echo first > /tmp/one' </dev/null 3>&- &
  "$SOCKER" exec limited sh -c 'sleep 1; echo second > /tmp/two' </dev/null 3>&- &
  wait
  [ "$("$SOCKER" exec limited cat /tmp/one)" = first ]
  [ "$("$SOCKER" exec limited cat /tmp/two)" = second ]
}

@test "in a container with limits the command is in the container's cgroup and counts against its limits" {
  need_scopes
  local cpid
  # 6 tasks: unshare, the shell and its sleep use 3, the exec (nsenter and its shell) 2, so one more fork fits
  start capped --pids 6
  cpid="$(container_pid capped)"
  run "$SOCKER" exec capped cat /proc/self/cgroup
  [ "$status" -eq 0 ]
  [ "$output" = "$(cat "/proc/$cpid/cgroup")" ]
  run "$SOCKER" exec capped sh -c 'for i in 1 2 3 4 5; do sleep 2 & done; wait'
  [[ "$output" == *"can't fork"* ]]
}

@test "a command that is still running ends when the container is removed" {
  start dies
  "$SOCKER" exec dies sleep 247 </dev/null >/dev/null 2>&1 3>&- &
  local i
  for ((i = 0; i < 50; i++)); do
    "$SOCKER" exec dies ps | grep -q 'sleep 247' && break
    sleep 0.1
  done
  pgrep -f '[s]leep 247' >/dev/null
  "$SOCKER" rm -f dies >/dev/null
  for ((i = 0; i < 50; i++)); do
    pgrep -f '[s]leep 247' >/dev/null || break
    sleep 0.1
  done
  ! pgrep -f '[s]leep 247' >/dev/null
}

@test "it works for a container on the bridge network, which sees its own address (needs root)" {
  need_root
  local cpid
  start bridged --net bridge
  cpid="$(container_pid bridged)"
  run "$SOCKER" exec bridged ip -4 addr show dev eth0
  [ "$status" -eq 0 ]
  [[ "$output" == *"10.0.0."* ]]
  run "$SOCKER" exec bridged readlink /proc/self/ns/net
  [ "$status" -eq 0 ]
  [ "$output" = "$(readlink "/proc/$cpid/ns/net")" ]
}

@test "exec changes nothing in the folder of the container, and ps still lists it as running" {
  start folder
  local before after
  before="$(find "$(dir_of folder)" -maxdepth 1 | sort)"
  "$SOCKER" exec folder true
  after="$(find "$(dir_of folder)" -maxdepth 1 | sort)"
  [ "$before" = "$after" ]
  run "$SOCKER" ps
  [[ "$output" == *folder*running* ]]
}
