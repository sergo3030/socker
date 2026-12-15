<p align="center">
  <img src="assets/logo.svg" alt="socker" width="480">
</p>

<p align="center">
  A small container runtime written in Bash, built to learn how containers work.
</p>

<p align="center">
  <a href="https://github.com/sergo3030/socker/actions/workflows/ci.yml"><img src="https://github.com/sergo3030/socker/actions/workflows/ci.yml/badge.svg" alt="ci"></a>
</p>

Inspired by [bocker](https://github.com/p8952/bocker), but a fresh design for a modern Linux: cgroups v2, overlayfs, `pivot_root`, nftables. Animated diagrams of how it works are on the [project site](https://sergo3030.github.io/socker/).

> Nothing here is a security boundary, see [SECURITY.md](SECURITY.md).

## What it does

- Runs a command in new user, pid, mount, uts and ipc namespaces, on a root filesystem of its own with a writable overlayfs layer, so the image is never changed.
- Limits memory, CPU and the number of tasks with cgroups v2.
- Runs containers in the background, and lists, logs and removes them.
- Downloads official images from Docker Hub.
- Gives a container no network, or a bridge with NAT, published ports and a name server.
- Runs a command inside a running container.

## Quick start

Run it from the checkout as `./socker`; the examples below write `socker`. It runs as a normal user (it uses user namespaces); only `--net bridge` needs root. Images and containers are kept in `~/.socker`, and `SOCKER_HOME` moves them.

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
| `socker run [OPTIONS] IMAGE COMMAND [ARG...]` | Start a container and run COMMAND in it. Without `-d` it waits for the command, then removes the container. |
| `socker exec NAME COMMAND [ARG...]` | Run a command inside a running container. See [exec](#exec). |
| `socker ps [-a]` | List the running containers; `-a`, `--all` adds the stopped ones. STATUS is `running`, `exited (N)` or `stale` (the process is gone without an exit code). |
| `socker logs [-f] NAME` | Print the output of a container started with `-d`, also after it ended; `-f`, `--follow` keeps printing until it stops. |
| `socker rm [-f] NAME...` | Remove containers; `-f`, `--force` stops a running one first. |
| `socker images` | List the images: NAME, DIGEST and LAYERS. |
| `socker pull IMAGE[:TAG]` | Download an official image from Docker Hub. See [Images](#images). |

| `run` option | Meaning |
| --- | --- |
| `-d`, `--detach` | Run in the background and print the name. The container and its output stay until `socker rm`. |
| `-n`, `--name NAME` | Name the container (default: `sock-` and a UUID). One container per name; no `/`, no leading dot. |
| `-m`, `--memory SIZE` | Memory limit, such as `20m` (`k`, `m` or `g`), with no swap. |
| `--pids N` | Limit on the number of processes and threads. |
| `--cpus N` | CPU limit, such as `0.5`. |
| `--net MODE` | `host` (default), `none` or `bridge`. See [Networking](#networking). |
| `-p`, `--publish HOST:CONTAINER` | Forward a TCP port of the host to the container. Needs `--net bridge`. |

## Networking

| Mode | The container gets |
| --- | --- |
| `host` | The host's network. |
| `none` | A network of its own with only `lo`. |
| `bridge` | A network of its own on the bridge `socker0` (`10.0.0.1/24`), with an address from `10.0.0.2` up. Needs root. |

**Way out.** A bridge container can reach the outside. The host forwards its packets and puts its own address on them (masquerade), so the outside sees the host.

**Way in.** `-p 8080:80` forwards port 8080 on every address of the host to port 80 of the container, and the container sees the client's real address. It can be given more than once. A port that a program on the host already listens on is refused. The host's `127.0.0.1` does not reach it: use another of the host's addresses, such as `10.0.0.1`.

**Names.** A container with a network gets its own `/etc/resolv.conf` with the host's name servers. A bridge container skips the loopback ones (such as `127.0.0.53`); if none is left, it gets `8.8.8.8` and `8.8.4.4`.

As root, run socker from a folder root can read (not a home folder) and set `SOCKER_HOME`.

<details>
<summary>Details: name servers, port conflicts, and what socker leaves on the host</summary>

**Name servers.** Only the `nameserver` lines are copied, not `search` or `options`; `SOCKER_RESOLV_CONF` names another source file. The file is written in the container's own layer. An image's own `resolv.conf` is replaced, not merged, whenever socker has something to write (always in `bridge`, in `host` only when the host's file has a `nameserver` line); `none` leaves it alone. A `resolv.conf` that is a symlink to the host is replaced by a normal file and the host's file is not touched; an image whose `/etc` leads outside the image fails to start.

**Port conflicts.** Each host port can be published by one container at a time. `-p` checks with `ss` for a program already listening, including Docker's `docker-proxy`, but cannot notice one that starts later. The forwarding is removed when the container ends.

**What stays on the host.** These are added once and kept: the bridge `socker0`, four `FORWARD` accepts in `iptables` (so a firewall that drops forwarded traffic, such as Docker's, lets the bridge pass), `net.ipv4.ip_forward=1`, and the nftables table `ip socker`. socker never turns `ip_forward` off, because other software may need it. To remove the rest by hand:

```bash
sudo ip link del socker0
sudo nft delete table ip socker
sudo iptables -D FORWARD -i socker0 -o socker0 -j ACCEPT
sudo iptables -D FORWARD -i socker0 ! -o socker0 -j ACCEPT
sudo iptables -D FORWARD -o socker0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
sudo iptables -D FORWARD -o socker0 -m conntrack --ctstate DNAT -j ACCEPT
```

</details>

## exec

`socker exec NAME COMMAND [ARG...]` joins the namespaces of the container's first process, its network too when it has one of its own. Every word after `NAME` belongs to the command. The command runs as the container's root in `/`, with only `PATH` and `HOME` set; input, output and the exit code pass through (`127` if the program does not exist). In a container started with limits it also joins the container's cgroup, so the limits cover it too. There are no `-e`, `-w`, `-u` or `-t` options.

## Images

`socker pull` takes official Docker Hub images only (`NAME` or `NAME:TAG`), anonymously. `SOCKER_REGISTRY` and `SOCKER_AUTH_URL` change the two addresses it talks to; the tests point them at a fake registry.

## Requirements

- Linux with namespaces, cgroups v2 and overlayfs (tested on Ubuntu 24.04 under WSL2)
- `bash`, `util-linux`, `iproute2`, `nftables`, `curl`, `jq`
- for `--net bridge`: `iptables` and `envsubst` (the `gettext-base` package)
- for `exec`: `nsenter` (`util-linux`) and `pgrep` (`procps`)
- for `--memory`, `--pids` and `--cpus`: `systemd-run`, and for a normal user a systemd user session (root uses the system manager)

## Development

The tests need `bats`, `shellcheck` and `busybox-static` (the test image is a folder with only busybox in it); the network tests also need `iptables`, `nftables` and `python3`.

```bash
bats tests/                                        # every test; the bridge tests skip without root
sudo bats tests/task8_network.bats tests/task9_nat.bats tests/task10_exec.bats   # the bridge tests
shellcheck socker                                  # lint
```

The root tests change the host's firewall and `ip_forward` and clean up after themselves; do not run them on a machine whose `socker0` is in use. CI runs everything, the root tests in a job of their own.

How it was built, test first, and what changed on the way: [REFLECTION.md](REFLECTION.md).

## Licence

MIT, see [LICENSE](LICENSE). The dot grid on the site, [`DotGrid.tsx`](site/src/components/react/DotGrid.tsx), comes from [React Bits](https://reactbits.dev) and keeps its own licence (MIT + Commons Clause): [`LICENSE-react-bits.md`](site/src/components/react/LICENSE-react-bits.md).
