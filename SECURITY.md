# Security

socker is a learning project. It is **not** a security boundary.

What it does isolate: what a container can see (namespaces) and what it can use (cgroups).

What it does **not** do:

- No seccomp filter, so all system calls are allowed.
- No dropped capabilities beyond what a user namespace gives.
- No AppArmor or SELinux profile.
- It runs some steps as root. Do not run it on a machine you cannot afford to reset, and do not run untrusted images.
- `exec` puts a command in the namespaces of a container but not in its cgroup, so the container's limits (`--memory`, `--pids`, `--cpus`) do not apply to that command. It has the same powers as the container's first process, and no more are taken away.
- Symlinks inside an image can point at files and folders of the host. `pull` checks the paths of whiteouts, and `resolv.conf` is written only inside the image's folder, but the other things `_init` does before it switches the container's root (the mounts and the device files) have not been checked for this.

`--net bridge` changes the host for everyone, not only for the container:

- It turns on IP forwarding in the kernel (`net.ipv4.ip_forward`) and leaves it on. It adds firewall rules (iptables `FORWARD` accepts and an nftables table `socker`) that stay after the containers are gone.
- A container can open connections to anything the host can reach, including other machines and services of the host on its non-loopback addresses. There is no filter on what leaves. Containers on the bridge can reach each other.
- A published port (`-p`) is open on every address of the host, to every client that can reach it. There is no filter by source address or interface. The host's own loopback (`127.0.0.1`) is deliberately not forwarded. socker checks a port against its own containers and against programs that already listen on it, but it does not see the firewall rules of other tools, and a program that starts listening later (such as Docker) is not noticed.
- A process that is root inside a container can change the network settings of its own namespace, for example its address, so a container's address does not prove who it is.

If you find a security problem, report it privately: open the Security tab of the repository and choose "Report a vulnerability". If that button is not there, open an issue that says you have a security problem, without the details, and the details will be asked for privately. Please do not put the details of a vulnerability in a public issue.
