# Architecture

This document explains how the components fit together and where each control sits. The setup steps are in the [walkthrough](walkthrough.md), and the test results are in the [validation matrix](validation.md).

## Components

| Component | Role |
|---|---|
| KVM | Kernel module that gives guests hardware-assisted CPU access (`kvm_amd` on this host) |
| QEMU | One process per VM that emulates its devices. QEMU runs as the unprivileged user `qemu-libvirtd` |
| libvirt | Stores VM, network and pool definitions, starts QEMU, creates bridges and starts `dnsmasq` |
| virt-manager and virsh | libvirt clients. Both use the system connection `qemu:///system` |
| VirtIO | Paravirtual disk and network devices that the guest recognizes as virtual |
| dnsmasq | DHCP and DNS server that libvirt starts for each virtual network |

I used the system connection rather than a user session because it can create the bridge and manage a shared storage pool. The cost is that access to it is powerful (see [Limitations](../README.md#limitations)).

## Topology

```mermaid
flowchart LR
    subgraph Host["NixOS host"]
        DNS["dnsmasq: DHCP and DNS (no-resolv)"]
        BR["Bridge virbr-lab01 (10.77.100.1)"]
        T1["vnet0"]
        T2["vnet1"]
    end
    D["lab01-target: Debian 13<br/>10.77.100.89"] --- T1 --- BR
    K["lab01-kali: Kali Linux<br/>10.77.100.92"] --- T2 --- BR
    BR --- DNS
```

The guest addresses were assigned by DHCP during the tests and can change.

## Packet path between two guests

1. A program on Kali sends data, and Kali's kernel builds a frame for its virtual network card.
2. The VirtIO driver places the frame in a queue shared with the host.
3. On this host a `vhost_net` kernel thread (`lsmod` and `ps` showed the module and one thread per running VM) passes the frame to a TAP device.
4. The TAP device is a port on the bridge `virbr-lab01`. The bridge learns MAC addresses and forwards the frame to the correct port.
5. Debian's TAP device delivers it to Debian.

The frame is switched at layer 2. It is not routed, and it does not traverse the host's INPUT chain. `br_netfilter` would pass bridged traffic through iptables, but `lsmod` showed that it is not loaded, so I treat guest-to-guest traffic as not filtered by the host.

## Network modes

| Mode | Behavior | Use in this lab |
|---|---|---|
| Isolated | Local DHCP and DNS only. No route or NAT is created | `lab01` |
| NAT | The host forwards and masquerades outbound traffic | `default`, for Debian installation only, now stopped |
| Routed | The host routes the guest subnet without translation | Not used |
| Bridged | The guest joins the physical LAN | Not used |

NAT is a connectivity mechanism. It is not an isolation boundary: a NAT guest can still initiate outbound connections and can reach the host and any network the host can route to. Starting the NAT network also set `net.ipv4.ip_forward` to 1 for the whole host, and libvirt did not set it back when the network stopped.

## Control layers

| Layer | Behavior | Evidence |
|---|---|---|
| Guest routing | Kali has one route, `10.77.100.0/24`. DHCP offers no gateway (`dhcp-option=3`) | `ip route` on Kali, dnsmasq configuration |
| Host forwarding | `net.ipv4.ip_forward` and `net.ipv6.conf.all.forwarding` are 0 | `sysctl`, before and after a reboot |
| libvirt forwarding rules | One `REJECT` rule each in `LIBVIRT_FWO` and `LIBVIRT_FWI` for the bridge | `iptables -S` |
| libvirt INPUT rules | `LIBVIRT_INP` accepts DNS and DHCP from the bridge and is evaluated first in `INPUT` | `iptables -S LIBVIRT_INP`, `iptables -S INPUT` |
| NixOS firewall | `nixos-fw` refuses other `NEW` and `INVALID` connections arriving on the bridge. Established traffic falls through to the normal accept rule, so host-initiated SSH works | `iptables -L nixos-fw`, SSH from the host, connection tests from Kali |
| IPv6 firewall | The same refuse rule exists in `ip6tables` `nixos-fw`. The lab network has no IPv6 range | `ip6tables -S nixos-fw` |
| DNS | dnsmasq has `no-resolv`, so it has no upstream resolver | Generated configuration and a `REFUSED` answer for `debian.org` |

The NixOS rules for DHCP and DNS show zero matches because `LIBVIRT_INP` accepts those ports before `nixos-fw` is reached.

## Start, save and restore behavior

Libvirt's host boot policy, per-VM autostart, managed save and snapshot restore are separate mechanisms. The values I observed are in [the walkthrough](walkthrough.md#vm-start-save-and-restore-behavior).

## Storage

Both disks are qcow2 files in the directory pool `lab-images` at `/var/lib/libvirt/images`, on the same filesystem as the rest of the system. A qcow2 file allocates space as the guest writes. Internal snapshots keep the old blocks, so the physical file can grow beyond the guest-visible capacity. Managed-save images also consume space: free space on the filesystem fell from 23 GB to 21 GB when I saved both running VMs. The figures I recorded are in the [walkthrough](walkthrough.md#94-storage-cost).
