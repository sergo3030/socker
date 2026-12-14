# Reflection

How socker was built, what went wrong on the way, and what it taught. The project was built to learn how containers
work and to show that work, so the method is part of the result.

## The method: acceptance tests first

socker was built with **acceptance-test-driven development**. Each stage of the runtime (namespaces, the root
filesystem, layers, limits, the lifecycle, pull, networking, NAT and published ports, exec) went through the same loop:

1. **Lesson.** A short written explanation of the kernel feature, with commands to try by hand first, so the feature
   was seen working before any code depended on it. Every fact in a lesson was measured on the machine or checked in
   the official documentation.
2. **Tests.** Claude, an AI assistant, wrote the [bats](https://github.com/bats-core/bats-core) tests for the whole
   stage before any code existed. They were the specification: they said what "done" means, and they failed at first.
3. **Implementation.** The author wrote the code until the tests passed.
4. **Review.** Claude ran the tests and `shellcheck`, read the code, fixed real bugs and explained each change. This is
   the refactor step of the usual test-driven cycle.

The cycle ran once per stage, not once per few lines as in classic test-driven development: a stage's tests were
written in one go, from the behaviour the lesson had measured. The suite grew from 11 tests in the first stage to 190
today. 28 of them build a real bridge and need root; CI runs those in a separate job, as root.

From the NAT stage on, Claude also wrote the code, at the author's request, and the author reviewed it. The working
loop stayed the same: tests first, then the code, then a review against the tests.

## Decisions that changed after a measurement

Several designs were changed because a measurement disagreed with the plan. These are the ones that taught the most.

- **Leaving the old root.** After `pivot_root`, the first version left the old root through `sh -c`, and a later one
  searched for a shell. Both rested on a wrong assumption. Once the swap is done, Bash finds programs through `PATH`
  inside the image, so `umount -l /.old` and `rmdir /.old` can run directly. A test with an image that has no
  `/bin/sh` proves it.
- **Layers on the right disk.** overlayfs mounted on the Windows drive (`/mnt/c`), but changing or deleting an image
  file there failed, so layers live on the Linux disk. Without the `userxattr` mount option, deleting an image folder
  inside a container failed too.
- **Who owns the network namespace.** The plan was to create the namespace on the host first and let the container
  join it. Measured, the container's root did not own it and could not send raw ICMP, so `ping` failed. The container
  now creates its own namespace, and the host moves one end of the virtual cable into it. As a bonus, the namespace
  dies with the container and takes the cable with it, so nothing is left to clean up.
- **The firewall of another tool.** On a machine that also runs Docker, its `FORWARD` policy `DROP` dropped the
  bridge's traffic. An accept rule in socker's own nftables table did not help. socker now inserts its accept rules
  at the top of iptables' `FORWARD` chain.
- **Limits without root.** A normal shell cannot move itself into a cgroup of its own, so socker asks systemd to make
  one (`systemd-run --user --scope`) instead of writing the cgroup files itself.
- **A hole found while checking.** An image whose `/etc` was a symbolic link to a host folder made socker write a host
  file when it wrote the container's `resolv.conf`. socker now writes only inside the image, and two tests keep it so.

## Things that went wrong

- The built-in Ubuntu download for WSL stalled at 27% twice. The fix was to download the official image by hand,
  check its SHA256, and install it from the file.
- A formatting check (`shfmt`) was in the tests and CI at first. On the first script it reported about 200 changes
  that were all style (tabs against spaces, brace spacing, `case` layout), so it was removed on the first day: it
  checks style, not behaviour. `shellcheck` and the functional tests stayed.
- Empty option values slipped through until late: `socker run --memory ""` ran with no limit, and `--name ""` was
  refused only by accident, with a misleading message. Every option of `run` that takes a value now refuses an empty
  one, and a test covers all of them.

## What it covers

User, PID, mount, UTS, IPC and network namespaces; `pivot_root`; overlayfs; cgroups v2 limits through systemd; a
container lifecycle with state files, traps and signals; the registry HTTP API with digest checks and layer whiteouts;
veth pairs, a bridge, nftables masquerade and port forwarding; and `nsenter`. Around the script: a bats suite with an
offline fake registry, `shellcheck`, a CI workflow, repository settings kept as code with OpenTofu, and a static site
with animated diagrams of how each part works.

## What is not done

Some limits are known and kept on purpose: socker pulls only official images from Docker Hub, the container network
is fixed at `10.0.0.0/24`, an image's own `resolv.conf` is replaced rather than merged, and a command started with
`exec` is not placed in the container's cgroup. `stop` and `start` were designed but not built.
