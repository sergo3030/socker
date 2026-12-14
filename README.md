<p align="center">
  <img src="assets/logo.svg" alt="socker" width="480">
</p>

<p align="center">
  A small container runtime written in Bash, built to learn how containers work.
</p>

<p align="center">
  <a href="https://github.com/sergo3030/socker/actions/workflows/ci.yml"><img src="https://github.com/sergo3030/socker/actions/workflows/ci.yml/badge.svg" alt="ci"></a>
</p>

Inspired by [bocker](https://github.com/p8952/bocker), but a fresh design for a modern Linux: cgroups v2, overlayfs, `pivot_root`, nftables.

> Status: work in progress. Nothing here is a security boundary, see [SECURITY.md](SECURITY.md).

## What it does

- Runs a command in new user, pid, mount, uts and ipc namespaces, on a root filesystem of its own (`pivot_root`) with a writable overlayfs layer per container, so the image is never changed.
- Limits memory, CPU and the number of tasks with cgroups v2.
- Runs containers in the background (`-d`), lists them, shows their logs, and removes them.
- Downloads official images from Docker Hub (`socker pull`).
- Gives a container a network of its own: none, or a bridge with NAT, published ports (`-p`) and a name server.
- Runs a command inside a running container (`socker exec`).
- Comes with a test suite in [bats](https://github.com/bats-core/bats-core) and a CI workflow that runs `shellcheck` and the tests, the bridge tests as root.

## Quick start

Run it from the checkout as `./socker`; the examples below write `socker`. It needs the tools in [Requirements](#requirements). It runs as a normal user (it uses user namespaces); only `--net bridge` needs root. Images and containers are kept in `~/.socker`, and `SOCKER_HOME` moves them.

```bash
socker pull alpine                          # download an official image from Docker Hub
socker run alpine cat /etc/alpine-release   # run a command in a new container; the container ends with it
socker run -d --name web alpine sleep 300   # run in the background; prints the name, web
socker ps                                   # NAME, IMAGE, COMMAND, STATUS, IP
socker exec web ps                          # run a command inside the running container
socker rm -f web                            # stop it and remove it
```

`socker COMMAND --help` prints the usage of one command.

## Commands

| Command | What it does |
| --- | --- |
| `socker run [OPTIONS] IMAGE COMMAND [ARG...]` | Start a container from an image and run COMMAND in it. It waits for the command and then removes the container, unless `-d` is given. |
| `socker exec NAME COMMAND [ARG...]` | Run a command inside a running container. See [Running a command in a container](#running-a-command-in-a-container). |
| `socker ps [-a]` | List the running containers: NAME, IMAGE, COMMAND, STATUS and IP. `-a`, `--all` lists the stopped ones too. |
| `socker logs [-f] NAME` | Print the output of a container that was started with `-d`. |
| `socker rm [-f] NAME...` | Remove containers. |
| `socker images` | List the images: NAME, DIGEST and LAYERS. |
| `socker pull IMAGE[:TAG]` | Download an official image from Docker Hub. See [Images](#images). |

**`run` options.**

| Option | Meaning |
| --- | --- |
| `-d`, `--detach` | Run in the background and print the name of the container. It stays, with its output, until `socker rm`. |
| `-n`, `--name NAME` | Give the container a name. Without it, socker makes one (`sock-` and a UUID). A name is used by one container at a time, has no `/` and does not start with a dot. |
| `-m`, `--memory SIZE` | Memory limit, such as `20m` (suffix `k`, `m` or `g`). The container gets no swap. |
| `--pids N` | Limit on the number of tasks (processes and threads). |
| `--cpus N` | CPU limit, such as `0.5` (two decimals at most). |
| `--net MODE` | The container's network: `host`, `none` or `bridge`. See [Networking](#networking). |
| `-p`, `--publish HOST:CONTAINER` | Forward a TCP port of the host to a port of the container. See [Networking](#networking). |

The limits cover the container's processes, not the commands that `exec` starts later.

**`ps`.** STATUS is `running`, `exited (N)` (N is the exit code), or `stale` (the process is gone and left no exit code, for example after socker itself was killed with `kill -9`). A foreground `run` that is still going is listed too.

**`logs`.** It prints what the container wrote to its standard output and error, also after the container has ended. `-f`, `--follow` keeps printing until the container stops. A container that runs in the foreground has no log: that is an error.

**`rm`.** It removes the container's folder. A running container is refused unless `-f`, `--force` is given, which stops it first. With several names `rm` goes on after an error and exits with a non-zero code at the end.

## Images

`socker pull` works only with **Docker Hub** and only with official images (`NAME` or `NAME:TAG`), anonymously. Other registries, `user/repo` images and logins are not supported. The two addresses it talks to can be changed with `SOCKER_REGISTRY` (default `https://registry-1.docker.io`) and `SOCKER_AUTH_URL` (default `https://auth.docker.io/token`). The tests use this to talk to a fake registry on 127.0.0.1.

## Networking

`socker run --net MODE` picks the container's network: `host` (the default, shares the host's), `none` (a network of its own with only `lo`), or `bridge` (a network of its own, plugged into a bridge `socker0` with the address `10.0.0.1/24`; containers get `10.0.0.2` and up). `bridge` needs root; it can be combined with `--memory`, `--cpus` and `--pids`. As root, run socker from a folder root can read (not a home folder) and set `SOCKER_HOME`.

**Way out.** A bridge container can open connections to the outside (tested with TCP and name lookups). The host passes the packets on and swaps the sender for its own address (masquerade), so the outside sees the host, not `10.0.0.x`.

**Way in: `-p HOST:CONTAINER`** (also `--publish`, can be given more than once, TCP only, needs `--net bridge`). Port `HOST` on every address of the host is forwarded to port `CONTAINER` of the container, and the container sees the client's own address. A program on the host reaches it through the host's own addresses (for example `10.0.0.1`), but not through `127.0.0.1`: the loopback of the host stays private. Each HOST port can be published by one container at a time, and `-p` refuses a port that a program on the host already listens on (checked with `ss`; this includes a port published by Docker, which keeps a `docker-proxy` listening on it). It cannot notice a program that starts listening later: if Docker publishes the same port after socker did, nothing warns you and the two forwards compete for it. The forwarding goes away when the container ends.

**Names.** Every container with a network gets its own `/etc/resolv.conf` (in its own layer, the image is not changed) with the `nameserver` lines of the host's file (or of the file named by `SOCKER_RESOLV_CONF`). In `bridge` mode the loopback servers (`127.x`, such as the `127.0.0.53` of systemd-resolved) are left out, because the container's loopback is not the host's. If none is left, it gets `8.8.8.8` and `8.8.4.4`. `none` gets no file. Only the `nameserver` lines are copied, not `search` or `options`. Known behaviour, which may change later: if the image has its own `resolv.conf`, it is replaced, not merged, whenever socker has something to write (always in `bridge`, in `host` only when the host's file has a `nameserver` line); in `none` it is left as it is. The file is written only inside the image's own folder: a `resolv.conf` that is a symlink to a file on the host is replaced by a normal file and the host's file is left alone, and an image whose `/etc` leads outside the image fails to start with a message.

**What stays on the host.** Like the bridge, these are added once and are not removed when the containers are gone: the bridge `socker0`; four `FORWARD` accepts of `iptables` that mention it (so a firewall that drops forwarded traffic, such as Docker's, lets the traffic pass); the kernel setting `net.ipv4.ip_forward=1`; and the nftables table `ip socker` with the masquerade rule. A published port also has a table `socker_pf_ADDRESS`, but that one is removed with its container. To remove the rest by hand:

```bash
sudo ip link del socker0
sudo nft delete table ip socker
sudo iptables -D FORWARD -i socker0 -o socker0 -j ACCEPT
sudo iptables -D FORWARD -i socker0 ! -o socker0 -j ACCEPT
sudo iptables -D FORWARD -o socker0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
sudo iptables -D FORWARD -o socker0 -m conntrack --ctstate DNAT -j ACCEPT
```

socker never switches `ip_forward` off again, because other things on the machine may need it.

## Running a command in a container

`socker exec NAME COMMAND [ARG...]` runs a command inside a running container (one started with `run -d`, or a foreground `run` in another terminal). Everything after `NAME` belongs to the command, also words that start with a dash. The command joins the user, pid, mount, uts and ipc namespaces of the container's first process, and its network namespace too when the container has one of its own (`--net none` or `bridge`). It runs as the container's root, starts in `/`, and gets a clean environment: only `PATH` and `HOME`, the same two values the first process gets. Standard input, output, error and the exit code pass through (`127` if the program does not exist). A command that is still running when the container ends ends with it.

Not covered: the command is **not** in the container's cgroup, so `--memory`, `--pids` and `--cpus` do not apply to it (`docker exec` does put it there). There are no options like `-e`, `-w`, `-u` or `-t`, and no `TERM`.

## Requirements

- Linux with namespaces, cgroups v2 and overlayfs (tested on Ubuntu 24.04 under WSL2)
- `bash`, `util-linux`, `iproute2`, `nftables`, `curl`, `jq`
- `envsubst` (the `gettext-base` package), only for `--net bridge`: it fills the nftables templates
- `iptables`, only for `--net bridge`: socker adds `FORWARD` accepts so a firewall that drops forwarded traffic, such as Docker's, lets the bridge traffic pass. Without it `--net bridge` is refused
- `nsenter` (`util-linux`) and `pgrep` (the `procps` package), only for `exec`
- `systemd-run` and a systemd user session, only for `--memory`, `--pids` and `--cpus`: socker starts the container in a scope that carries the limits

## Development

The tests need `bats`, `shellcheck` and `busybox-static` (the test image is a folder with only busybox in it). The network tests also need `iptables`, `nftables` and `python3` (a small server in a network namespace plays the outside world).

```bash
bats tests/        # run the tests (the bridge tests are skipped without root)
sudo bats tests/task8_network.bats  # the bridge tests
sudo bats tests/task9_nat.bats      # the way out, published ports and names
sudo bats tests/task10_exec.bats    # exec (all but one test also run without root)
shellcheck socker  # lint
```

The root tests change the host's firewall and `net.ipv4.ip_forward`, and clean up after themselves. Do not run them on a machine whose `socker0` bridge is in use.

CI runs `shellcheck` and every test as a normal user, and the three root test files again as root in a job of their own.

How the project was built, test first, and what changed on the way: [REFLECTION.md](REFLECTION.md).

## Licence

MIT, see [LICENSE](LICENSE).

The dot grid behind the site's first screen, [`site/src/components/react/DotGrid.tsx`](site/src/components/react/DotGrid.tsx), comes from [React Bits](https://reactbits.dev) and keeps its own licence (MIT + Commons Clause), in [`LICENSE-react-bits.md`](site/src/components/react/LICENSE-react-bits.md).
