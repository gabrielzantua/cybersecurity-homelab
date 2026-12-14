# Building an Isolated Cybersecurity Homelab on NixOS

This repository documents an isolated virtualization lab that I built on a NixOS desktop with KVM, QEMU and libvirt. The lab has a Debian 13 server and a Kali Linux workstation on a dedicated virtual network. I built it as a controlled environment for later Linux and security exercises, and I tested its network boundaries before using it for anything else.

The project ends with provisioning, network validation, baseline snapshots and a tested restore. The security exercises that will run on this infrastructure are separate projects.

## Objectives

- Run two VMs with hardware acceleration and an unprivileged QEMU process.
- Keep lab traffic on a dedicated libvirt network and test where its boundaries hold.
- Declare the host configuration in one NixOS module.
- Verify the install media before use.
- Recover each VM from a clean baseline snapshot.
- Document the setup with evidence so that it can be repeated.

## Architecture

```mermaid
flowchart LR
    subgraph Host["NixOS host (KVM, QEMU, libvirt)"]
        BR["Bridge virbr-lab01<br/>10.77.100.1/24"]
        DNS["dnsmasq: DHCP and DNS<br/>no upstream resolver"]
        FW["INPUT: LIBVIRT_INP accepts DHCP and DNS<br/>nixos-fw refuses other NEW and INVALID<br/>from the bridge"]
        FWD["Forwarding disabled<br/>libvirt reject rules for the bridge"]
    end
    D["lab01-target<br/>Debian 13"] --- BR
    K["lab01-kali<br/>Kali Linux"] --- BR
    BR --- DNS
    BR -->|"traffic addressed to the host"| FW
    BR -.->|"no route, forwarding off"| X["Home LAN, VPN, internet"]
    N["default NAT network<br/>installation only, now stopped"] -.- D
```

Guest-to-guest traffic is switched inside the bridge. It does not pass through the host's INPUT chain. More detail is in [docs/architecture.md](docs/architecture.md).

## Implementation

| Component | Choice |
|---|---|
| Host | NixOS 26.05, kernel 6.18, QEMU 10.2, libvirt 12.2, virt-manager 5.1 |
| Host configuration | One NixOS module: [`infrastructure/nixos/virtualization.nix`](infrastructure/nixos/virtualization.nix) |
| Lab network | `lab01`, `10.77.100.0/24`, isolated mode: [`infrastructure/libvirt/networks/lab01.xml`](infrastructure/libvirt/networks/lab01.xml) |
| `lab01-target` | Debian 13.8, 2 vCPU, 1024 MiB, 8 GiB qcow2 on VirtIO, SSH server only |
| `lab01-kali` | Kali 2026.3 pre-built QEMU image, 2 vCPU, 4096 MiB, 80.1 GiB virtual qcow2 |
| Storage | Directory pool `lab-images` at `/var/lib/libvirt/images` |
| Recovery | Internal qcow2 snapshot `clean-baseline` on each VM |

I installed Debian from the verified netinst ISO over a temporary NAT network. I imported the official Kali image directly onto `lab01`. I then moved Debian to `lab01`, stopped the NAT network and reset IPv4 forwarding, which libvirt does not restore by itself. The full procedure, with screenshots, is in [docs/walkthrough.md](docs/walkthrough.md).

## Security controls

| Control | Purpose | How I checked it |
|---|---|---|
| Isolated libvirt network | No route or NAT to other networks, and no gateway offered by DHCP | `lab01.xml`, guest routing tables, `dhcp-option=3` in the generated dnsmasq configuration |
| Host forwarding disabled | The host does not route guest traffic | `sysctl` showed IPv4 and IPv6 forwarding at 0, including after a reboot |
| libvirt reject rules | Reject forwarded traffic to and from the bridge | `iptables -S LIBVIRT_FWO` and `LIBVIRT_FWI` |
| Host firewall refuse rule | Refuse new connections from the bridge to the host except DHCP and DNS | Connection tests from Kali and the rule counters. The same refuse rule exists in `ip6tables` |
| DNS without upstream | The lab resolver answers lab names only | dnsmasq `no-resolv` and a `REFUSED` answer for `debian.org` |
| Unprivileged QEMU | A compromised guest process does not run as root | `qemu.runAsRoot = false` in the module |
| Verified install media | Detect a modified ISO or archive | Signed checksum lists for Debian and Kali |

## Validation summary

I ran 5 positive controls, 8 negative tests and 4 additional network checks, and I restored both snapshots. The full matrix, with the method, expected and observed result, evidence and limit for each test, is in [docs/validation.md](docs/validation.md).

In short, from Kali I observed no route to other networks, no response from the host on the tested ports except DNS, and no reply when I added a route for one test address. These results show that no path out of the lab was observed in the tests I ran. They do not prove that none exists. NAT was used only for installation and is not treated as an isolation boundary.

## Limitations

- The negative tests ran from Kali only, over ICMP and four TCP ports. I did not test Debian to the host, UDP, or IPv6 traffic from a guest to the host.
- The temporary-route test used a documentation address (`192.0.2.1`). Its result does not distinguish host policy from an unroutable destination, and I did not capture packets.
- Several route-based results (N3 to N7) describe the guest's routing table, not the host's behavior.
- The reboot test restored VMs from managed-save images. It did not test a cold boot.
- `qemu-img check` was not run on either disk. `qemu-img info` reports format and size only.
- The Kali image is verified by its signed checksum list as an archive. I did not hash the extracted disk.
- `/dev/kvm` is mode `0666` on this host, which is the default udev rule. Members of the `libvirtd` group have close to administrator access.
- The root filesystem is about 89% full, and snapshots and managed-save images consume additional space.

## Repository contents

| Path | Content |
|---|---|
| [`docs/walkthrough.md`](docs/walkthrough.md) | Complete implementation walkthrough with commands and screenshots |
| [`docs/architecture.md`](docs/architecture.md) | Components, packet path, control layers, storage |
| [`docs/validation.md`](docs/validation.md) | Consolidated validation matrix, evidence and limits |
| [`docs/troubleshooting.md`](docs/troubleshooting.md) | Problems, causes and resolutions |
| [`infrastructure/`](infrastructure) | NixOS module and libvirt network definition |
| [`images/`](images) | Screenshots referenced by the documentation |
| [`LICENSE`](LICENSE) | MIT License |

## License

The configuration, documentation and my screenshots are released under the [MIT License](LICENSE). The screenshots also show third-party software (Debian, Kali Linux, virt-manager), which remains under its own terms.

## References

- [libvirt network XML](https://libvirt.org/formatnetwork.html) and [storage pools](https://libvirt.org/storage.html)
- [NixOS manual](https://nixos.org/manual/nixos/stable/)
- [Debian image verification](https://www.debian.org/CD/verify)
- [Kali image verification](https://www.kali.org/docs/introduction/download-official-kali-linux-images/)
- [QEMU documentation](https://www.qemu.org/docs/master/)
