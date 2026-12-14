# Validation

This document consolidates every positive control, negative test, additional network check, configuration check and recovery test that I ran. Procedures and screenshots are in the [walkthrough](walkthrough.md).

## Method

Each negative test has a positive control, because a failed connection can have causes other than the control being tested: a stopped service, a missing route or a name that does not resolve. I wrote the expected result before each test and recorded the observed result next to it. I also record the limit of each conclusion.

Result labels: **PASS** (observed result matched expectation), **PASS (limited)** (matched, but the test shows less than the claim in the first column might suggest) and **NOT SHOWN** (observed, but there is no screenshot).

## Test environment

- Guests: `lab01-target` (`10.77.100.89`) and `lab01-kali` (`10.77.100.92`), both on `lab01`.
- `default` NAT network inactive. Host IPv4 and IPv6 forwarding at 0.
- Test listener on the host: `nc -lk 1750`. TCP 1750 was already allowed by the host firewall from other networks, so a block on it can be attributed to the lab rule and not to the normal firewall.
- Guest addresses came from DHCP and can differ in another run.

## Positive controls

| ID | Test | Method | Expected | Observed | Evidence | Result |
|---|---|---|---|---|---|---|
| P1 | Guests receive DHCP leases | Host: `virsh net-dhcp-leases lab01` | Two leases in `10.77.100.20-99` | Two leases with hostnames | [leases](../images/74-net-dhcp-leases.png) | PASS |
| P2 | Kali reaches Debian | Kali: `ping -c3 <debian-ip>` | Replies | 3 of 3, about 0.2 ms, TTL 64 | [Kali](../images/76-positive-kali.png) | PASS |
| P3 | Debian reaches Kali | Debian: `ping -c3 <kali-ip>` | Replies | 3 of 3, about 0.18 ms, TTL 64 | [Debian](../images/77-positive-debian.png) | PASS |
| P4 | Host reaches Debian over SSH | Host: `ssh labadmin@<debian-ip> hostname` | Login works | Printed `lab01-target` | [SSH](../images/75-ssh-from-host.png) | PASS |
| P5 | Kali reaches Debian's SSH port | Kali: `nc -zv -w3 <debian-ip> 22` | Port open | `22 (ssh) open`, `exit=0` | [Kali](../images/76-positive-kali.png) | PASS |

## Negative tests

| ID | Test | Method | Expected | Observed | Evidence | Result and limit |
|---|---|---|---|---|---|---|
| N1 | Kali to a host port | Kali: `nc -zv -w3 10.77.100.1 1750` and `9999` | Timeout | Both timed out, `exit=1`. The host reached its own listener (`exit=0`) | [Kali](../images/x12-negative-host-services.png), [control](../images/78-host-listener-control.png) | PASS. Two TCP ports, from Kali only |
| N2 | Kali to the host's lab address | Kali: `ping -c2 -W2 10.77.100.1` | No reply | 100% loss | [Kali](../images/x12-negative-host-services.png) | PASS. ICMP echo only |
| N3 | Kali to a private LAN address | Kali: `ping` a LAN gateway, `ip route` | Unreachable | `Network is unreachable`. Only the lab route exists | [Kali](../images/x13-negative-lan-internet.png) | PASS (limited). Describes Kali's routing table. The screenshot substitutes `192.168.1.1` for the real gateway |
| N4 | Kali to a VPN address | Kali: `ping` a VPN address | Unreachable | `Network is unreachable` | None | PASS (limited), NOT SHOWN. Address withheld for privacy |
| N5 | Kali to a public IP | Kali: `ping -c2 -W2 1.1.1.1` | Unreachable | `Network is unreachable` | [Kali](../images/x13-negative-lan-internet.png) | PASS (limited). Routing table only |
| N6 | Kali resolves a public name | Kali: `getent hosts debian.org` | Fails | No output, `exit=2` | [Kali](../images/x14-negative-dns-ipv6.png) | PASS (limited). Does not identify which resolver failed. See N10 |
| N7 | Kali IPv6 | Kali: `ip -6 a`, `ping -6` to a public address | Link-local only, unreachable | `::1` and `fe80::` only. `Network is unreachable` | [Kali](../images/x14-negative-dns-ipv6.png) | PASS (limited). Routing table only. No IPv6 guest-to-host test |
| N8 | One network card per VM | Host: `virsh domiflist` for both VMs | One card each on `lab01` | One VirtIO card each on `lab01`. `default` inactive | [before tests](../images/70-domiflist-both.png), [recheck](../images/n8-network-cards-orca.png) | PASS |

## Additional network checks

| ID | Test | Method | Expected | Observed | Evidence | Result and limit |
|---|---|---|---|---|---|---|
| N9 | Temporary route to one address | Kali: add a route for `192.0.2.1` via `10.77.100.1`, ping, remove the route | No reply | 100% loss, no ICMP error. Route removed and `Network is unreachable` again | [Kali](../images/forwarding-enforcement-test-orca.png) | PASS (limited). `192.0.2.1` is a documentation address that no router should forward, so the result cannot separate host policy from an unroutable destination. No ICMP error suggests the kernel dropped the packets because forwarding is off, not that libvirt's reject rules answered. I did not capture packets |
| N10 | Lab DNS server behavior | Kali: `dig @10.77.100.1` for `lab01-target.` and `debian.org.` | Lab name resolves, public name does not | `10.77.100.89` returned. `REFUSED` for `debian.org` | [DNS](../images/dns-resolver-check-orca.png), [configuration](../images/dns-firewall-config-orca.png) | PASS. Two names, UDP only. dnsmasq has `no-resolv` |
| N11 | Host ports from Kali | Kali: `nmap -n -Pn -sT -p 22,53,80,1750 10.77.100.1` | 53 open, others filtered | 53 open. 22, 80 and 1750 filtered | [Kali](../images/host-port-check-orca.png) | PASS. Four TCP ports. No UDP or IPv6 scan |
| N12 | State after a host reboot | Reboot, check networks, rules, forwarding. Start `lab01` and the VMs. Repeat P2 and N1 | `lab01` inactive until started. Rules present. Tests pass | `lab01` and `default` inactive. Four lab rules present. Forwarding 0. Ping worked. Port 1750 timed out from Kali and answered locally | [reboot](../images/reboot-persistence-orca.png) | PASS (limited). VMs were restored from managed-save images, so this is not a cold-boot test |

## Configuration checks

| ID | Check | Observed | Evidence |
|---|---|---|---|
| C1 | Lab firewall rules | Accepts for TCP and UDP 53 and UDP 67 at positions 1 to 3, refuse of `INVALID,NEW` from the bridge at position 4, established traffic accepted at position 6 | [firewall](../images/x15b-forwarding-and-bridge-netfilter.png) |
| C2 | libvirt forwarding rules | One `REJECT` rule each in `LIBVIRT_FWO` and `LIBVIRT_FWI` | [firewall](../images/x15b-forwarding-and-bridge-netfilter.png) |
| C3 | Bridge filtering | `br_netfilter` not loaded (`lsmod` printed nothing, `exit=1`) | [firewall](../images/x15b-forwarding-and-bridge-netfilter.png) |
| C4 | DNS and rule order | dnsmasq has `no-resolv` and `dhcp-option=3`. `LIBVIRT_INP` precedes `nixos-fw` in `INPUT`. `ip6tables` `nixos-fw` has the refuse rule | [configuration](../images/dns-firewall-config-orca.png) |
| C5 | Host readiness | AMD-V present, `kvm` modules loaded, `/dev/kvm` present, system URI, forwarding 0 | [host](../images/x01-host-readiness-orca.png) |

The refuse rule counter had matched 3,684 packets when I recorded it. The counter includes all traffic that matched the rule and cannot be attributed to individual probes. The three NixOS accept rules had zero matches because `LIBVIRT_INP` accepts those ports first.

## Recovery and media verification

| ID | Test | Observed | Evidence | Result and limit |
|---|---|---|---|---|
| R1 | Debian snapshot restore | A file created after the snapshot was absent after restore and boot | [created](../images/81-revert-test-file-created.png), [gone](../images/83-revert-test-file-gone.png) | PASS |
| R2 | Kali snapshot restore | A file created after the snapshot was absent after restore. I saved Kali's running state first and returned to it afterwards | [before](../images/kali-revert-before-orca.png), [after](../images/kali-revert-after-orca.png) | PASS |
| V1 | Debian ISO verification | Good signature from the Debian CD signing key. The ISO matched `SHA512SUMS` | [verification](../images/x02-debian-verification.png) | PASS. Depends on the fingerprint read from debian.org |
| V2 | Kali archive verification | Good signature from the Kali archive key. The `.7z` matched `SHA256SUMS` | [verification](../images/x03-kali-signature-orca.png) | PASS. Covers the archive, not the extracted disk |

## Not run

I did not run these checks. They are not claimed.

- Negative tests from Debian.
- UDP or IPv6 connections from a guest to the host.
- A packet capture on the bridge during N9.
- `qemu-img check` on either disk.
- A cold boot of the host with the VMs shut down.
- Any test with host forwarding enabled. I did not enable forwarding on this host.

## Conclusion

From Kali, over ICMP and four TCP ports, I observed no path from the lab to the host (apart from DNS), the home network, the internet or a VPN. The host has forwarding disabled, a reject rule and a refuse rule in place, and the lab resolver has no upstream. These observations support the claim that no path out of the lab was seen in the tests I ran. They do not prove that none exists.
