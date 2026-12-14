# Building an Isolated Cybersecurity Homelab on NixOS: Implementation Walkthrough

This walkthrough documents how I built an isolated virtualization lab on a NixOS desktop with KVM, QEMU and libvirt. It contains the commands, configuration, screenshots and results for each stage. The design, the validation matrix and the limitations are summarized separately in the [README](../README.md) and the [validation matrix](validation.md).

I label results as observed, I mark expected behavior as expected, and I list anything I did not verify as a limitation.

> **Scope.** All activity targets the two virtual machines in this lab, on hardware I own.

## Contents

1. [Lab overview](#lab-overview)
2. [Skills applied](#skills-applied)
3. [Stage summary](#stage-summary)
4. [Architecture](#architecture)
5. [Operating rules](#operating-rules)
6. [Requirements](#requirements)
7. [Files in this repository](#files-in-this-repository)
8. [Stage 0: Host setup and readiness](#stage-0---host-setup-and-readiness)
9. [Stage 1: Debian ISO verification](#stage-1---debian-iso-verification)
10. [Stage 2: Kali image verification and inspection](#stage-2---kali-image-verification-and-inspection)
11. [Stage 3: Storage pool](#stage-3---storage-pool)
12. [Stage 4: Debian target `lab01-target`](#stage-4---debian-target-lab01-target)
13. [Stage 5: Kali workstation `lab01-kali`](#stage-5---kali-workstation-lab01-kali)
14. [Stage 6: Temporary NAT](#stage-6---temporary-nat)
15. [Stage 7: Move both guests to `lab01`](#stage-7---move-both-guests-to-lab01)
16. [Stage 8: Network validation](#stage-8---network-validation)
17. [Stage 9: Snapshots and recovery](#stage-9---snapshots-and-recovery)
18. [Troubleshooting](#troubleshooting)
19. [References](#references)

## Lab overview

```text
Host (NixOS, KVM + QEMU + libvirt + virt-manager)
  |
  +-- lab01: isolated virtual network 10.77.100.0/24 (no uplink configured; host forwarding disabled)
        |
        +-- lab01-target   Debian 13, headless server, SSH only   (the system under test)
        +-- lab01-kali     Kali Linux 2026.3, XFCE desktop        (the assessment workstation)
```

The result is two working virtual machines on a dedicated libvirt network, a set of connectivity tests with documented limits, and baseline snapshots with a tested restore.

## Skills applied

| Area | Work performed |
|---|---|
| Virtualization | Set up KVM, QEMU and libvirt, VirtIO devices, and qcow2 disks |
| NixOS configuration | Kept the host settings in one NixOS module and ran QEMU without root |
| Networking | Built an isolated libvirt network with DHCP and compared NAT, isolated and bridged modes |
| Host firewall | Added interface-scoped rules for the lab bridge and tested them with positive and negative checks |
| Download verification | Verified checksums and OpenPGP signatures for the install media |
| System administration | Installed Debian, installed packages, and used SSH and sudo |
| Testing | Defined an expected result for each test and recorded the observed result |

## Stage summary

| Stage | Scope                         | Result                                                                         |
| ----- | ----------------------------- | ------------------------------------------------------------------------------ |
| 0     | Host setup and readiness      | PASS                                                                           |
| 1     | Debian ISO verification       | PASS                                                                           |
| 2     | Kali image verification       | PASS (Kali 2026.3 checksum list signature and archive checksum verified)       |
| 3     | Storage pool                  | PASS                                                                           |
| 4     | Debian target `lab01-target`  | PASS                                                                           |
| 5     | Kali workstation `lab01-kali` | PASS                                                                           |
| 6     | Temporary NAT                 | PASS (NAT used for installation, then stopped and forwarding reset in Stage 7) |
| 7     | Move both guests to `lab01`   | PASS                                                                           |
| 8     | Network validation            | PASS, with documented limits ([validation notes](#86-additional-network-checks)) |
| 9     | Snapshots and recovery        | PASS (revert verified on Debian and Kali)                                      |

Lab 01 security exercises are separate from this setup.

## Architecture

### Components

- **KVM**: the Linux kernel module that gives guests hardware-assisted CPU access (`kvm_amd` on this host).
- **QEMU**: the process that emulates each VM's devices. VirtIO devices are paravirtual: the guest knows they are virtual and uses shared queues instead of emulating real hardware.
- **libvirt**: the management service that stores VM and network definitions, starts QEMU, creates bridges and runs `dnsmasq` for each virtual network.
- **virt-manager and virsh**: libvirt clients. Both used the system connection `qemu:///system`.

### Network modes

| Mode | What it does | Used here |
|---|---|---|
| **Isolated** | A bridge with local DHCP and DNS only. Libvirt creates no route or NAT to other networks. | `lab01` (final) |
| **NAT** | Guests get private addresses and the host forwards and masquerades their outbound traffic. This is a connectivity mechanism, not a security boundary: guests can still reach the host and any network the host can route to. | `default` (temporary, Debian installation only) |
| **Routed** | The host passes traffic to the VM network without changing addresses. | No |
| **Bridged** | The VM joins my home network directly. | No, never |

### How a packet travels between two guests

Kali to Debian, both on `lab01`:

1. A program on Kali sends data, and Kali's kernel puts it in a frame for its virtual network card.
2. The VirtIO driver puts the frame in a queue shared with the host.
3. On this host, a `vhost_net` kernel thread (visible with `lsmod` and `ps`) hands the frame to a **TAP device** (`vnetN`), the host end of the virtual cable.
4. The TAP device is a port on the bridge `virbr-lab01`. The bridge works like a switch: it learns which MAC address is on which port and sends the frame to the right one.
5. Debian's TAP device passes the frame to Debian the same way.

Traffic between Kali and Debian is switched inside the bridge at layer 2. It is not routed and does not traverse the host's INPUT chain. The host firewall applies when a guest sends traffic addressed to the host itself (for example `10.77.100.1`). The `br_netfilter` module can pass bridged traffic through iptables. It was not loaded when I checked with `lsmod`, so I treat guest-to-guest traffic as unfiltered by the host.

### Isolation design

An isolated libvirt network has no uplink, but that alone does not make the lab safe:

- The VMs can still reach the host through the bridge address, so the host firewall drops new connections from the bridge except DHCP and DNS.
- Disabled IP forwarding is not proof of isolation by itself. A DNS forwarder, a second network card, an IPv6 path or a leftover NAT network could each leave a path out, so [Stage 8](#stage-8---network-validation) tests each one as far as the lab allows.
- The lab subnet must not overlap a real network on the host. I checked `ip route` first. My first choice was already in use by the physical LAN, so I selected `10.77.100.0/24`.

## Operating rules

- Authorized targets: the two lab VMs only.
- No intentionally vulnerable service is added until the Stage 8 results are acceptable for that purpose.
- A VM with intentional weaknesses never has a NAT, LAN, VPN or public connection.
- No shared folders, USB passthrough, PCI or GPU passthrough.
- Lab accounts and data are synthetic, and no real password is reused in the lab.
- A cloud server, if I add one, is a separate lab with its own authorization and network and is never connected to this one.

## Requirements

- An x86-64 host with AMD-V or Intel VT-x enabled in the firmware.
- Reference host: NixOS (stable), 6 cores and 12 threads, about 13.5 GiB of usable RAM and one NVMe drive.
- About **25 GiB of free disk space** for both guests and a snapshot or two (the Kali image alone has 15.5 GiB allocated), and about **5 GiB of free RAM** to run both at once.
- Downloads: the Debian 13 netinst ISO (about 760 MB) and the Kali QEMU image (about 3.9 GB compressed).
- Administrator commands are shown with `sudo`. On this host, which uses a graphical polkit prompt, I ran some of them with `pkexec`. `pkexec` starts in `/root`, so I gave it absolute paths.

### Where each command runs

Each command block states where it runs. The names mean:

| Name       | What it is                                                                | How I reached it                                           |
| ---------- | ------------------------------------------------------------------------- | ---------------------------------------------------------- |
| **host**   | My NixOS desktop, the real machine that runs virt-manager and libvirt     | A terminal on my desktop                                   |
| **Debian** | The virtual machine `lab01-target`                                        | Its console in virt-manager, or `ssh` from the host        |
| **Kali**   | The virtual machine `lab01-kali`                                          | Its console and desktop window in virt-manager             |

"Guest" means any virtual machine. I use the names Debian and Kali where it matters which one.

## Files in this repository

```text
.
├── README.md                                project overview
├── docs/
│   ├── walkthrough.md                       this document
│   ├── architecture.md
│   ├── validation.md
│   └── troubleshooting.md
├── images/                                  screenshots used in the documentation
└── infrastructure/
    ├── nixos/virtualization.nix             host module (NixOS)
    └── libvirt/networks/lab01.xml           isolated network definition
```

## Stage 0 - Host setup and readiness

**Goal:** make sure my host can run VMs and that the lab network exists.

### 0.1 Check hardware virtualization

I ran these on the **host**:

```bash
lscpu | grep -i virtualization      # AMD-V or VT-x
lsmod | grep kvm                    # kvm and kvm_amd (or kvm_intel)
ls -l /dev/kvm                      # the device exists
free -h; df -h /                    # record real numbers
```

If `/dev/kvm` is missing, virtualization may be turned off in the BIOS or UEFI settings. A module that is not loaded does not prove it is off.

### 0.2 Install and configure (NixOS)

I put the settings in one NixOS module and rebuilt. `youruser` stands for my account name in the copy here:

```nix
{ ... }:
let
  labBridge = "virbr-lab01";
in
{
  virtualisation.libvirtd = {
    enable = true;
    onBoot = "ignore";                  # libvirt-guests does not restore guests at host boot
    qemu.runAsRoot = false;             # run QEMU as the unprivileged qemu-libvirtd user
    allowedBridges = [ labBridge ];     # only the lab bridge via qemu-bridge-helper
    sshProxy = false;
  };
  programs.virt-manager.enable = true;
  users.users.youruser.extraGroups = [ "libvirtd" ];   # administrator of VMs only

  # Lab guests may request DHCP/DNS from the host; every other NEW connection
  # from the lab bridge to the host is refused. Replies to host-initiated
  # connections (for example host -> guest SSH) still pass.
  networking.firewall.extraCommands = ''
    for ipt in iptables ip6tables; do
      $ipt -I nixos-fw 1 -i ${labBridge} -m conntrack --ctstate NEW,INVALID -j nixos-fw-refuse
    done
    iptables -I nixos-fw 1 -i ${labBridge} -p udp --dport 67 -m conntrack --ctstate NEW -j nixos-fw-accept
    iptables -I nixos-fw 1 -i ${labBridge} -p udp --dport 53 -m conntrack --ctstate NEW -j nixos-fw-accept
    iptables -I nixos-fw 1 -i ${labBridge} -p tcp --dport 53 -m conntrack --ctstate NEW -j nixos-fw-accept
  '';
}
```

The same module is in [`infrastructure/nixos/virtualization.nix`](../infrastructure/nixos/virtualization.nix).

| Setting | Why |
|---|---|
| `onBoot = "ignore"` | Sets the libvirt-guests boot policy. Guests are not started or restored at host boot. This is separate from per-VM autostart, which is `disable` for both VMs. |
| `qemu.runAsRoot = false` | QEMU runs as a normal user instead of root. |
| `allowedBridges` | Only lets `qemu-bridge-helper` use the lab bridge. |
| `libvirtd` group | Lets that account manage the VMs without a password. This is almost the same as admin access, because a member can create a VM that uses files and devices from the host. Only one account has it. |
| Firewall rules | An isolated network still lets VMs reach host services through the bridge address. These rules block new connections from the VMs to the host, except DHCP and DNS. They need the iptables-based NixOS firewall. |

The module was applied with `nixos-rebuild switch`, and a new login picks up the `libvirtd` group. On another Linux distribution, I would install `qemu`, `libvirt` and `virt-manager`, add the admin user to the libvirt group, and write the same firewall rules for that distribution's firewall.

> Access can already work before logging in again, because the libvirt socket accepts local connections and **polkit** checks group membership. A new login makes my session match.

#### VM start, save and restore behavior

Libvirt's host boot policy, per-VM autostart, managed save and snapshot restore are separate mechanisms. I observed these values on this host:

| Mechanism | Setting observed | Effect |
|---|---|---|
| libvirt-guests boot policy | `ON_BOOT=ignore` (set by my module) | Guests are not started or restored when the host boots |
| libvirt-guests shutdown policy | `ON_SHUTDOWN=suspend` (NixOS default, not set by my module) | Running guests are saved to a managed-save image when the host shuts down |
| Per-VM autostart | `disable` for `lab01-target` and `lab01-kali` | No VM starts by itself. The `lab01` network also has autostart `no` |
| Managed save | Present only while a VM is saved | `virsh start` restores the VM from the saved state |
| Snapshot restore | `clean-baseline` on each VM | `snapshot-revert` returns the disk to the snapshot state. It is unrelated to managed save |

The reboot test in [8.6](#86-additional-network-checks) used `virsh managedsave` before the reboot. It therefore did not test a cold boot or the `ON_SHUTDOWN` handling itself.

### 0.3 Define and start the lab network

```bash
virsh -c qemu:///system net-define infrastructure/libvirt/networks/lab01.xml
virsh -c qemu:///system net-start lab01
```

[`lab01.xml`](../infrastructure/libvirt/networks/lab01.xml) has no `<forward>` element, so libvirt does not set up routing or NAT, and it has no IPv6 range. It does not start automatically, so it has to be started with `net-start` after a reboot.

### 0.4 Readiness checks

```bash
virsh -c qemu:///system uri                     # qemu:///system
virsh -c qemu:///system net-list --all          # lab01 active; default inactive
virsh -c qemu:///system pool-list --all         # empty at this point
ip -br addr show virbr-lab01                    # 10.77.100.1/24 (state DOWN until a guest attaches)
sysctl net.ipv4.ip_forward net.ipv6.conf.all.forwarding    # 0 and 0
```

**Observed:** the lab network and the system connection were up, and both forwarding values were `0`. The bridge shows `DOWN` until a VM attaches to it.

![Host readiness checks in my terminal](../images/x01-host-readiness-orca.png)

I took this screenshot with both VMs running. The bridge was `UP`, and `lab-images` and `Downloads` were already listed. The check also shows AMD-V and `/dev/kvm`.

## Stage 1 - Debian ISO verification

**Goal:** check that the ISO is not damaged and really came from the Debian project.

A **checksum** detects corruption or substitution of a file. An **OpenPGP signature** on the checksum list shows that the list was produced by the key holder. I read the signing key fingerprint from Debian's verification page, <https://www.debian.org/CD/verify>, instead of from the download.

I ran this on the **host**. A temporary key folder keeps my own keyring untouched:

```bash
cd ~/Downloads
curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA512SUMS
curl -fLO https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/SHA512SUMS.sign
export GNUPGHOME=$(mktemp -d); chmod 700 "$GNUPGHOME"
nix shell nixpkgs#gnupg -c bash -c '
gpg --batch --keyserver hkps://keyring.debian.org --recv-keys 10460DAD76165AD81FBC0CE9988021A964E6EA7D DF9B9C49EAA9298432589D76DA87E80D6294BE9B
gpg --verify SHA512SUMS.sign SHA512SUMS
sha512sum -c SHA512SUMS --ignore-missing
'
```

- The two long strings are the Debian CD signing key fingerprints from the verification page, with the spaces removed (`1046 0DAD 7616 5AD8 1FBC 0CE9 9880 21A9 64E6 EA7D` and `DF9B 9C49 EAA9 2984 3258 9D76 DA87 E80D 6294 BE9B`). I compared them with the page before running the command. A fingerprint has exactly 40 characters, and a mistyped one makes the import fail with `not a key ID: skipping`. Debian can change its signing keys, so the page should be read again next time.
- `curl -f` stops on HTTP errors, `-L` follows redirects and `-O` keeps the file name.
- `--ignore-missing` skips ISOs listed in `SHA512SUMS` that I did not download.
- `nix shell nixpkgs#gnupg` gives me `gpg` for this one command, because it is not installed on my host. `--batch` stops interactive prompts.

**Expected:**

```text
gpg: Good signature from "Debian CD signing key <debian-cd@lists.debian.org>"
Primary key fingerprint: <matches the fingerprint on debian.org>
debian-13.8.0-amd64-netinst.iso: OK
```

The warning `This key is not certified with a trusted signature` is expected, because my keyring has no trust path to that key. So comparing the fingerprint with Debian's page is the real check. `BAD signature` would mean stop.

Values for the ISO I used: `debian-13.8.0-amd64-netinst.iso`, 794,820,608 bytes, SHA-512
`825d85a068532854f81c2d99a1890d8dfa969beeafd2ace976d86fb22ca5a3b0e4012f8b681682e668db3b883bd5f4e3dcdbdb2685f945a27aef0230558eaadb`.
The installer later showed the same media label (`Debian GNU/Linux 13.8.0 _Trixie_ - Official amd64 NETINST`), which matches.

![Debian ISO verification: keys imported, good signature, ISO checksum OK](../images/x02-debian-verification.png)

**Observed:** both signing keys were imported (`imported: 2`). `gpg --verify` reported a good signature from "Debian CD signing key <debian-cd@lists.debian.org>", made on 22 November 2026 with key `DF9B9C49EAA9298432589D76DA87E80D6294BE9B`, and the primary key fingerprint matched the second fingerprint on the Debian page. `sha512sum -c` reported `debian-13.8.0-amd64-netinst.iso: OK`. The warning about the key not being certified appeared, as expected. **Result: PASS.**

**Limitation:** this only shows that the ISO matches a checksum list signed by the key whose fingerprint I read on Debian's website. It depends on that page and the HTTPS connection I used to read it.

## Stage 2 - Kali image verification and inspection

**Goal:** check the Kali image, then look at its real disk size before using it.

Kali also publishes a signed SHA-256 list. I did the same as in Stage 1: I took the signing key fingerprint from Kali's documentation (<https://www.kali.org/docs/introduction/download-official-kali-linux-images/>), checked the signature on the checksum list, then checked the file. The checksum and signature files come from the download folder for my release.

```bash
gpg --verify SHA256SUMS.gpg SHA256SUMS
sha256sum -c SHA256SUMS --ignore-missing
```

Then I extracted the archive and looked at the disk before using it:

```bash
7z x ~/Downloads/kali-linux-2026.3-qemu-amd64.7z     # needs about 16 GB free
qemu-img info kali-linux-2026.3-qemu-amd64.qcow2
```

This is the extraction:

![Extracting the Kali QEMU archive with 7-Zip](../images/01-kali-7z-extract.png)

**Observed:**

| Item             | Value                                                                                                                                     |
| ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Archive          | `kali-linux-2026.3-qemu-amd64.7z`, 3,900,428,588 bytes (3720 MiB)                                                                         |
| Archive SHA-256  | `6a73c8496064cc5e6b26a82084b7a7e6d0aea92047e555af34a9208fd430bae8`, equal to the value shown for the QEMU image on the Kali download page |
| Extracted size   | 16,638,869,504 bytes                                                                                                                      |
| Disk format      | qcow2 (reported by `qemu-img info`)                                                                                                       |
| **Virtual size** | **80.1 GiB** (not 20 GiB)                                                                                                                 |
| **Disk size**    | **15.5 GiB** already allocated                                                                                                            |

The first check compared the archive hash with the value on Kali's website. I then verified the signed `SHA256SUMS` for Kali 2026.3. GPG reported a good signature from Kali's published key, and the archive matched the signed checksum list.

![Kali signature verification](../images/x03-kali-signature-orca.png)

**Planning the space.** The pre-built image is thin-provisioned (it only uses space as data is written), but 15.5 GiB was already used and the VM sees an 80 GiB disk, so the file can keep growing through updates and snapshots. My drive is also almost full, so this is the biggest risk in the project. I considered using this image and deleting the `.7z` afterwards (the option I chose), installing from Kali's installer ISO onto a disk size I pick, or freeing space first. Shrinking an 80 GiB disk means shrinking the filesystem inside the VM first, which is risky. I moved the extracted disk into the storage pool instead of copying it. On the same filesystem a move is just a rename and needs no extra space.

## Stage 3 - Storage pool

**Goal:** a libvirt storage pool for the VM disks.

A **pool** is a place where libvirt keeps VM disks. A **directory pool** is a folder that libvirt manages. QEMU runs as `qemu-libvirtd`, so the disks have to be somewhere that user can read, and my home folder is not. **qcow2** grows as the VM writes data: an 8 GiB virtual disk only uses host space as it fills. It does not shrink on its own, and snapshots add to its size.

```bash
virsh -c qemu:///system pool-define-as lab-images dir --target /var/lib/libvirt/images
virsh -c qemu:///system pool-build lab-images
virsh -c qemu:///system pool-start lab-images
virsh -c qemu:///system pool-autostart lab-images
virsh -c qemu:///system pool-list --all
virsh -c qemu:///system pool-info lab-images
```

`pool-define-as` registers the pool, `pool-build` creates the folder, `pool-start` turns it on and `pool-autostart` turns it on at boot.

![Creating and starting the lab-images storage pool](../images/02-pool-created.png)

In my build the pool showed 213.56 GiB capacity with 34.31 GiB available. The images share a drive with the rest of the system, so I checked `df -h /` regularly.

> **Side effect:** when I browsed to the ISO in virt-manager, it silently created a libvirt pool for that folder (`~/Downloads`) with autostart on. I check `virsh pool-list --all` afterwards. The extra pool can be removed with `pool-destroy` then `pool-undefine`, which do not delete files. `pool-delete` on a pool that points to a personal folder would delete the files, so I did not use it.

## Stage 4 - Debian target lab01-target

**Goal:** a small Debian server that I installed myself.

My plan: 2 virtual CPUs, 1024 MiB of RAM, an 8 GiB qcow2 disk on VirtIO, a VirtIO network card, no desktop, only the SSH server and standard utilities, and autostart off.

### 4.1 Create the VM

In virt-manager, connected to **QEMU/KVM** (the system connection), I clicked the button to create a new virtual machine:

![Starting the New Virtual Machine wizard in virt-manager](../images/03-new-vm-button.png)

I chose **Local install media**:

![Wizard step 1: local install media](../images/04-wizard-install-method.png)

![Wizard step 2: no ISO selected yet](../images/05-wizard-iso-empty.png)

I browsed for the ISO. The storage browser showed the pool I made:

![Storage browser showing the empty lab-images pool](../images/06-storage-browser-empty.png)

I selected the verified ISO. virt-manager detected Debian 13:

![Wizard step 2: Debian ISO selected](../images/07-wizard-iso-selected.png)

I set memory to **1024 MiB** and **2** CPUs (virt-manager suggested 2048). A server without a desktop needs less, and the "available on the host" number in the wizard is the total RAM, not the free RAM:

![Wizard step 3: 1024 MiB memory and 2 CPUs](../images/08-wizard-memory-cpu.png)

I created an **8 GiB** disk in the default location (virt-manager suggested 20). The size is the virtual capacity, not the space used. A qcow2 file allocates host space as the guest writes. Internal snapshots keep the old blocks, so the physical file can grow beyond the guest-visible capacity if many snapshots or large changes accumulate:

![Wizard step 4: 8 GiB disk image](../images/09-wizard-storage.png)

I named the VM **`lab01-target`** (virt-manager suggested `debian13`), ticked **Customize configuration before install** and chose the **`default` NAT** network for the installation only. I did not choose Bridge or Macvtap, because both put the VM on my home network. `lab01` has no internet, so the installer could not download packages from it:

![Wizard step 5: summary with the NAT network and customize ticked](../images/10-wizard-summary-nat.png)

**Before clicking Finish, I started the NAT network and recorded the host's forwarding setting.** Starting libvirt's NAT network changes the whole host, not just that network:

```bash
sysctl net.ipv4.ip_forward
virsh -c qemu:///system net-start default
sysctl net.ipv4.ip_forward
```

I ran these lines without trailing `# comments`, because my zsh passed the comments to the command and printed misleading `sysctl: cannot stat` errors.

![Host IPv4 forwarding before and after starting the NAT network](../images/11-nat-forwarding-before-after.png)

Observed: `0` before, `Network default started`, and `1` after. Libvirt does not set forwarding back when the network stops, so I had to reset it myself in [Stage 7](#stage-7---move-both-guests-to-lab01). Then I clicked **Finish**.

### 4.2 Hardware review before the first boot

![Customize window: overview with KVM, Q35 and BIOS](../images/12-customize-overview.png)

The overview shows hypervisor **KVM**, chipset **Q35** and firmware **BIOS**. BIOS keeps internal qcow2 snapshots simple. I removed **USB Redirector 1 and 2** and the **Sound** device:

![Devices to remove: Sound and the two USB redirectors](../images/13-customize-devices-to-remove.png)

The USB redirectors pass host USB devices into the VM, which breaks my rule of no USB passthrough. A server does not need sound, and removing it means one less virtual device. I did not add any shared folders or USB or PCI host devices.

I checked the disk. The Details page does not show the format, and a `.qcow2` file name is not proof, so I opened the **XML** tab:

![Customize window: VirtIO disk details](../images/14-customize-disk.png)

```xml
<disk type="file" device="disk">
  <driver name="qemu" type="qcow2" discard="unmap"/>
  <source file="/var/lib/libvirt/images/lab01-target.qcow2"/>
  <target dev="vda" bus="virtio"/>
  <boot order="2"/>
</disk>
```

`type="qcow2"` is the format that grows as needed, `bus="virtio"` is the VirtIO disk (`/dev/vda` in Debian), `discard="unmap"` lets Debian tell the host which space it no longer uses, and `boot order="2"` shows the disk boots after the CD-ROM. Readonly and shareable are off.

I checked the boot order. The CD-ROM has to be ticked and first, the disk second, the network card unticked, and autostart off. In my build the CD-ROM was unticked at first, which would have left only an empty disk to boot:

![Customize window: boot order with the CD-ROM first](../images/15-customize-boot-order.png)

I clicked **Begin Installation**. The menu title says **BIOS mode**, which matches the firmware, and the VM booted from the CD-ROM, so the boot order was right:

![Debian installer boot menu in BIOS mode](../images/16-installer-boot-menu.png)

### 4.3 Install Debian (text-mode installer)

These are the choices I made. The questions I wanted to understand afterwards were why the root account is locked, what each partitioning option does, and what the "SSH server" option installs.

**Step 1.** I selected the second entry, **Install**. The graphical and text-mode installers install the same system, and either can provision a headless server. What makes this server headless is the software selection in step 25, which excludes a desktop environment. I used the text-mode installer because it is keyboard-driven and shows the same prompts a server console shows.

![Installer menu: Install selected](../images/17-installer-select-install.png)

**Step 2.** I selected my language.

![Installer: select a language](../images/18-installer-language.png)

**Step 3.** I selected my country. The location sets the timezone and the mirror suggested later.

![Installer: select a location](../images/19-installer-location.png)

**Step 4.** I selected my keyboard.

![Installer: configure the keyboard](../images/20-installer-keyboard.png)

**Step 5.** I waited for the installer to load its components.

![Installer: loading additional components](../images/21-installer-loading-components.png)

**Step 6.** Hostname: **`lab01-target`**. It matches the VM name, so prompts, logs and `virsh list` all show the same name. Hostnames can only have letters, digits and hyphens.

![Installer: hostname](../images/22-installer-hostname.png)

**Step 7.** Domain name: I left it **blank**, because there is no domain in this lab.

![Installer: domain name left blank](../images/23-installer-domain.png)

**Step 8.** I left the root password **empty**. Debian locked the root password and gave the first user access to `sudo`. The root account still exists.

![Installer: root password left empty](../images/24-installer-root-password.png)

**Step 9.** Full name for the new user: `Lab Admin`.

![Installer: full name of the new user](../images/25-installer-full-name.png)

**Step 10.** Username: **`labadmin`**. I avoided my real username because it appears in logs and screenshots.

![Installer: username of the new user](../images/26-installer-username.png)

**Step 11.** Password for the new user: a disposable password I do not use anywhere else.

![Installer: password for the new user](../images/27-installer-user-password.png)

**Step 12.** Partitioning starts with an overview. I chose the first option, **Guided partitioning**. The 8.6 GB shown is my 8 GiB disk in decimal gigabytes.

![Installer: partitioning overview of an empty disk](../images/28-installer-partition-overview.png)

**Step 13.** I selected **Guided - use entire disk**. The installer only sees Debian's own virtual disk, not the host's disks.

![Installer: guided, use entire disk](../images/29-installer-partition-method.png)

**Step 14.** I selected the only disk, `vda`.

![Installer: select the virtual disk](../images/30-installer-select-disk.png)

**Step 15.** Scheme: **All files in one partition**. It is the simplest for an 8 GiB disk. Separate partitions can fill up on their own.

![Installer: all files in one partition](../images/31-installer-partition-scheme.png)

**Step 16.** I checked the summary (an ext4 root and a small swap), then selected **Finish partitioning and write changes to disk**.

![Installer: partition summary with ext4 root and swap](../images/32-installer-partition-summary.png)

**Step 17.** I confirmed with **Yes**. This only writes to Debian's virtual disk file.

![Installer: confirm writing the changes to disk](../images/33-installer-write-changes.png)

**Step 18.** I waited for the base system to install.

![Installer: installing the base system](../images/34-installer-installing-base.png)

**Step 19.** Scan extra installation media: **No**, because I only had one ISO.

![Installer: scan extra installation media (No)](../images/35-installer-scan-media.png)

**Step 20.** I selected a mirror country.

![Installer: mirror country](../images/36-installer-mirror-country.png)

**Step 21.** I selected **`deb.debian.org`**. APT checks package signatures, so the mirror changes speed, not trust.

![Installer: deb.debian.org selected](../images/37-installer-mirror.png)

**Step 22.** HTTP proxy: I left it blank.

![Installer: HTTP proxy left blank](../images/38-installer-proxy.png)

**Step 23.** I waited for the package manager setup to finish.

![Installer: retrieving packages](../images/39-installer-installing-software.png)

**Step 24.** Package usage survey: **No**.

![Installer: package usage survey (No)](../images/40-installer-popularity-contest.png)

**Step 25.** Software selection: only **SSH server** and **standard system utilities** ticked, with no desktop and no web server. Then **Continue**.

![Installer: only SSH server and standard system utilities selected](../images/41-installer-software-selection.png)

**Step 26.** Install the GRUB boot loader: **Yes**. The warning mentions other operating systems on "this computer", which only means Debian's virtual disk here.

![Installer: install the GRUB boot loader (Yes)](../images/42-installer-grub.png)

**Step 27.** I selected **`/dev/vda`**.

![Installer: GRUB device /dev/vda](../images/43-installer-grub-device.png)

**Step 28.** I waited for the installation to finish.

![Installer: finishing the installation](../images/44-installer-finishing.png)

**Step 29.** At "Installation complete" I did not continue immediately. The CD-ROM was still first in the boot order, so the VM would have started the installer again. I ejected the ISO (unticking the CD-ROM boot entry also works), confirmed with `virsh domblklist lab01-target` that the CD-ROM source was `-`, and then pressed **Continue**.

To eject the ISO in virt-manager, I opened the VM's **Details**, selected **SATA CDROM 1**, cleared the **Source path** with the clear button (×) next to it, and clicked **Apply**. The first screenshot shows the page with the Debian ISO as the source path. The second shows the source cleared (**No media selected**), which is how the page looks after ejecting.

![virt-manager SATA CDROM 1 page with the Debian ISO as the source path](../images/45a-cdrom-iso-selected.png)

![virt-manager SATA CDROM 1 page with No media selected](../images/45c-cdrom-source-cleared.png)

Clearing the CD-ROM's boot entry in **Boot Options** also works. Then I checked with `virsh`:

![virsh domblklist: the CD-ROM (sda) source is empty](../images/45b-cdrom-ejected-orca.png)

In this `virsh` output, `sda` is the CD-ROM and `-` means the drive is empty, so the ISO is ejected.

![Installer: installation complete](../images/45-installer-complete.png)

**Step 30.** At the GRUB menu I selected **Debian GNU/Linux** and pressed Enter.

![GRUB menu of the installed system](../images/46-grub-menu.png)

**Step 31.** I logged in with my new username.

![Console login prompt of lab01-target](../images/47-login-prompt.png)

![Console login: password prompt](../images/48-login-password.png)

A typo gives `Login incorrect`. This is the successful login:

![Console login: logged in as the new user](../images/49-login-success.png)

### 4.4 First checks and packages

Pasting does not work in the VM console, so I connected over SSH from the host. I found Debian's address with `ip -br a`, then ran:

```bash
ssh <username>@<target-ip>           # example: ssh labadmin@192.168.122.55
```

On **Debian**:

```bash
cat /etc/os-release | head -3
ip -br a
ip route
ss -tulpn
systemctl is-active ssh
```

![First checks over SSH on the Debian target](../images/50-debian-first-checks.png)

**Observed:** Debian 13 (trixie), kernel `6.12.121+deb13-amd64`, an address on the NAT range on `enp1s0`, a default route through the NAT gateway and SSH running. Debian showed the SSH connection coming from `192.168.122.1`, the host's address on the NAT bridge. `ss` without `sudo` does not show process names, so I used `sudo ss -tulpn` to see `sshd`.

I confirmed the root account was locked:

```bash
sudo passwd -S root       # second field "L" means locked
```

**Observed:** `root L ...`, as expected. I used a password for the first SSH login.

While Debian still had internet through NAT, I installed the tools I plan to use in later exercises, so I would not need to turn NAT back on:

| Package | What it is for |
|---|---|
| `acl` | File access control lists |
| `curl` | Testing web services from the command line |
| `tcpdump` | Capturing network packets |
| `auditd` | Linux audit logging |
| `nftables` | Firewall tools |
| `nginx` | A small web service to look at |

```bash
sudo apt update
sudo apt install acl curl tcpdump auditd nftables nginx
sudo systemctl disable --now nginx     # nginx listens on port 80 as soon as it installs
sudo ss -tulpn
```

**Observed:** `ss` showed only SSH on TCP 22 (IPv4 and IPv6) and the DHCP client (`dhcpcd`) on UDP 68 and 546. Nothing was on port 80, because I disabled `nginx` so Debian would keep its starting state. The `auditd` services are enabled but do not listen on a network port.

![Debian after the install: root locked, packages installed, nginx disabled, and only SSH and the DHCP client listening](../images/44b-debian-package-checks-orca.png)

I ran these checks from the host after the install. The screenshot shows the locked root account (`root L`), the six packages installed, `nginx` disabled and inactive, and only `sshd` and the DHCP client listening.

On the **host**, I checked the VM from libvirt's side while it ran:

```bash
virsh -c qemu:///system list --all
virsh -c qemu:///system domiflist lab01-target
virsh -c qemu:///system domblklist lab01-target
virsh -c qemu:///system domblkinfo lab01-target vda
```

![libvirt view of the Debian VM: interfaces, disks, block info](../images/51-debian-virsh-checks.png)

**Observed:** one VirtIO network card on `default`, disk `vda` on `lab01-target.qcow2`, and an empty CD-ROM (`sda`). `domblkinfo` showed **Capacity** 8,589,934,592 bytes (8 GiB), **Allocation** 2,270,756,864 bytes (the 2.1 GiB the VM had written) and **Physical** 8,591,507,456 bytes. "Physical" is the file's apparent size, because virt-manager creates qcow2 files with preallocated metadata. The real space used is much smaller: `du -h` showed about 2.3 GiB, compared with 8.1 GiB using `du -h --apparent-size`.

## Stage 5 - Kali workstation lab01-kali

**Goal:** a working Kali workstation from the official pre-built QEMU image.

The image is a ready-made disk, not an installer, so I **imported** it. It has a published default login (`kali` / `kali`) that everyone knows, so I changed it first. That is why Kali's first boot happened on the isolated network and never on NAT.

**Step 1.** I moved the extracted disk into the pool using full paths (`pkexec` starts in `/root`). On the same filesystem, `mv` is a rename and not a 15 GB copy. Then I refreshed the pool and listed its volumes:

```bash
sudo mv "$HOME/Downloads/kali-linux-2026.3-qemu-amd64.qcow2" /var/lib/libvirt/images/lab01-kali.qcow2
virsh -c qemu:///system pool-refresh lab-images
virsh -c qemu:///system vol-list lab-images
```

![Moving the Kali disk into the pool and listing volumes](../images/52-kali-move-disk.png)

**Step 2.** In virt-manager I chose **Import existing disk image**:

![Wizard step 1: import existing disk image](../images/53-kali-wizard-import.png)

**Step 3.** I browsed, chose `lab01-kali.qcow2` and clicked **Choose Volume**. The sizes shown are virtual sizes, not the space used:

![Choosing lab01-kali.qcow2 from the pool](../images/54-kali-wizard-choose-volume.png)

**Step 4.** Clicking Forward without choosing an operating system gives this message. I clicked **OK**:

![Wizard message: choose an operating system](../images/55-kali-wizard-os-error.png)

**Step 5.** I typed **Debian 13** in the operating system field (Kali is based on Debian, and the choice only sets the default virtual hardware), then clicked **Forward**:

![Wizard step 2: Debian 13 selected as the OS profile](../images/56-kali-wizard-os-selected.png)

**Step 6.** Memory **4096 MiB** and **2** CPUs. I had planned 3072 MiB, but with about 7.4 GiB available on the host and Debian running, 4096 MiB was acceptable. If the host starts swapping heavily, I would shut Kali down and lower the allocation:

![Wizard step 3: 4096 MiB memory and 2 CPUs](../images/57-kali-wizard-memory.png)

**Step 7.** I named the VM `lab01-kali`, ticked **Customize configuration before install**, chose **Virtual network `lab01`: Isolated network**, then clicked **Finish**:

![Wizard step 4: summary, choosing the lab01 isolated network](../images/58-kali-wizard-summary-network.png)

**Step 8.** In the customization window I removed **USB Redirector 1 and 2** and **Sound ich9**, checked the disk XML (`type="qcow2"`, VirtIO bus), left everything else alone and clicked **Begin Installation** (here it starts the imported VM). Firmware **BIOS** booted successfully. If it had said there was no bootable device, I would have tried UEFI:

![Kali customize window: overview](../images/59-kali-customize-overview.png)

**Step 9.** I selected **Kali GNU/Linux** at the boot menu:

![Kali boot menu](../images/60-kali-boot-menu.png)

**Step 10.** I logged in with the published default, user **`kali`** and password **`kali`**:

![Kali login screen](../images/61-kali-login.png)

![Kali XFCE desktop](../images/62-kali-desktop.png)

**Step 11.** I opened a terminal and checked the network and SSH:

```bash
ip -br a                     # an address in 10.77.100.20-99
systemctl is-enabled ssh     # disabled
sudo ss -tulpn               # nothing listening
```

![Kali first checks: address and SSH state](../images/63-kali-first-checks.png)

- `ip -br a`: `eth0` had an address in the `lab01` DHCP range and only an IPv6 link-local `fe80::` address, so it was on the isolated network with no global IPv6.
- `systemctl is-enabled ssh`: `disabled`, so SSH does not start at boot.
- `sudo ss -tulpn` printed only the column headings, so nothing was listening on any TCP or UDP port. Debian showed DHCP client sockets, but Kali's network manager does not leave any.
- Kali names its network card `eth0` where Debian uses `enp1s0`. It is the same VirtIO device with a different naming rule.

**Step 12.** I changed the default password right away:

```bash
passwd
passwd -S kali      # the date must be TODAY, not the image build date
sudo -k; sudo true  # must now ask for the NEW password
```

![Changing the default Kali password](../images/64-kali-password-change.png)

I checked by effect, not by assumption. Before the change, `passwd -S kali` showed the image build date (`2026-10-09`), so the published login was still active. After `passwd` it showed the current date.

Memory note: Kali at 4096 MiB plus Debian at 1024 MiB is about 5 GiB. I check `free -h` first and close memory-intensive applications on the host. If the kernel's out-of-memory killer terminates a QEMU process, the guest stops as abruptly as a power loss.

## Stage 6 - Temporary NAT

**Goal:** give a **clean** VM internet only while it installs or updates, then take it away.

Starting libvirt's NAT network changes the **whole host**:

- It sets `net.ipv4.ip_forward` to **1** for the whole host, and libvirt does not set it back when the network stops.
- It adds masquerade and forwarding rules for the NAT subnet.
- I have to check it against my other networks (VPN, home network) afterwards.

I recorded the values in [Stage 4](#41-create-the-vm): `0` before and `1` after. I accepted NAT only for a clean Debian VM during installation, because nothing vulnerable was on it. NAT is not an isolation boundary. It changes address translation and adds forwarding rules, but the guest can still initiate outbound connections and reach the host and any network the host can route to. A vulnerable VM never goes on NAT.

When the installs were done and nothing used `default` anymore ([Stage 7](#stage-7---move-both-guests-to-lab01)), I stopped the network and reset forwarding:

```bash
virsh -c qemu:///system net-destroy default
sudo sysctl -w net.ipv4.ip_forward=0
sysctl net.ipv4.ip_forward                 # 0
```

`sysctl -w` only changes the running kernel. The [reboot check](#86-additional-network-checks) showed forwarding was back at `0` with NAT off. Kali was never attached to the NAT network.

## Stage 7 - Move both guests to lab01

**Goal:** each VM has exactly one network card, on `lab01`, and the NAT network is gone.

Until now Debian was on the temporary NAT network (it needed a mirror for installation), while Kali was on `lab01` from its first boot. This stage removes the last way out. The order matters: attach the network card first, check it, and only then stop NAT and reset forwarding.

### 7.1 Shut Debian down

On **Debian**:

```bash
sudo shutdown now
```

On the **host**, I waited until the VM showed as shut off:

```bash
virsh -c qemu:///system list --all
```

**Observed:** `lab01-target` was `shut off` and `lab01-kali` was still `running`.

![Shutting Debian down and confirming it is shut off](../images/65-shutdown-debian.png)

### 7.2 Attach the NIC to lab01

I changed the network card of the shut-off Debian VM to use `lab01`. There must be exactly one network card, so I did not add a second one.

1. In the virt-manager VM list, I right-clicked `lab01-target` and chose **Open**.
   ![virt-manager VM list: right-click lab01-target and choose Open](../images/66-virt-manager-vm-list.png)

2. The VM window opened and said the VM was not running, which was expected.
   ![VM window of the shut-off Debian target](../images/67-vm-window-not-running.png)

3. In the menu at the top left, I clicked **View, Details** to see the hardware list.
   ![View, Details: the hardware list of lab01-target](../images/68-vm-details-overview.png)

4. I selected the **NIC** entry in the sidebar. It shows the card's current network source.
5. I set **Network source** to **Virtual network `lab01`: Isolated network**, then clicked **Apply**.
![NIC page with network source lab01 (isolated network)](../images/69-nic-lab01.png)

### 7.3 Verify both guests

On the **host**:

```bash
virsh -c qemu:///system domiflist lab01-target
virsh -c qemu:///system domiflist lab01-kali
```

**Expected and observed:** exactly **one** interface per VM, source **`lab01`**, model **`virtio`**. A shut-off VM shows `-` as its interface name, and a running one shows `vnetN`. A second line, or `default` as a source, would mean something is wrong. This is test N8 of [Stage 8](#stage-8---network-validation), done early.

![domiflist of both guests: one NIC each on lab01](../images/70-domiflist-both.png)

### 7.4 Stop NAT and reset forwarding

Nothing used `default` anymore, so I stopped it. Libvirt does not restore the forwarding setting it changed, so I reset it by hand.

```bash
virsh -c qemu:///system net-destroy default
sudo sysctl -w net.ipv4.ip_forward=0
sysctl net.ipv4.ip_forward
virsh -c qemu:///system net-list --all
```

**Expected and observed:** `Network default destroyed`, then `net.ipv4.ip_forward = 0`, and in the list `default` inactive and `lab01` active. Afterwards, normal host networking (browsing, VPN) should still work, because forwarding and firewall rules were changed.

![NAT stopped and IPv4 forwarding reset to 0](../images/71-nat-stopped-forwarding-reset.png)

### 7.5 Start Debian and check its address

On the **host** (or with the play button in virt-manager), I started Debian:

```bash
virsh -c qemu:///system start lab01-target
```

![Starting the Debian target again](../images/72-start-debian.png)

I logged in on Debian's console and ran:

```bash
ip -br a
ip route
```

**Observed:** the network card (`enp1s0`) had an address in **`10.77.100.20-99`**, from the `lab01` DHCP range, and `ip route` showed only `10.77.100.0/24`. An isolated network gives no default gateway, so Debian has nowhere to send traffic that is not for the bridge. That is by design, not a fault.

![Debian console login after the move to lab01](../images/73-debian-login-lab01.png)

### 7.6 Check the leases and reach Debian from the host

On the **host**:

```bash
virsh -c qemu:///system net-dhcp-leases lab01
ssh labadmin@<debian-lab01-ip> hostname
```

**Observed:** two leases (Debian and Kali) inside `10.77.100.20-99`, and `lab01-target` printed by the remote command, which shows the SSH login worked. (Without `hostname` it gives a full login.) The host starts the SSH connection, so the firewall's established-traffic rule lets the replies through. This was the first real test of the lab firewall. This screenshot is also the evidence for tests **P1 and P4** in Stage 8, so I did not run those again. If it hangs, I would check the interface source with `domiflist` and read the host rules in [Stage 8](#84-host-firewall-evidence).

![DHCP leases on lab01 for both guests](../images/74-net-dhcp-leases.png)

![SSH from the host to Debian on lab01](../images/75-ssh-from-host.png)

**Result:** both VMs have exactly one network card on `lab01`, both have leases, `default` is inactive, host forwarding is 0 and SSH from the host works.

## Stage 8 - Network validation

**Goal:** test the limits of the lab before adding anything intentionally weak. I paired each negative test with a **positive control** (something that must work). Otherwise a failure could mean the test itself was broken.

I wrote the expected result before running each test and recorded the actual one in the table.

### Test plan

Positive controls (must work):

| #   | Test                           | Run on                                                                                                         | Expected                                                  | Result                                                                                                     |
| --- | ------------------------------ | -------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| P1  | Guests received a DHCP lease   | host: `virsh net-dhcp-leases lab01` (done in [7.6](#76-check-the-leases-and-reach-debian-from-the-host))       | two leases                                                | PASS: two leases in `10.77.100.20-99` (Debian and Kali) with their hostnames                                                                                                    |
| P2  | Kali reaches Debian            | Kali: `ping -c3 <debian-ip>`                                                                                   | replies                                                   | PASS: 3 of 3 replies, 0% loss, about 0.2 ms, TTL 64 (the packets crossed no router)                                |
| P3  | Debian reaches Kali            | Debian: `ping -c3 <kali-ip>`                                                                                   | replies                                                   | PASS: 3 of 3 replies, 0% loss, about 0.18 ms, TTL 64                                                       |
| P4  | Host reaches Debian over SSH   | host: `ssh labadmin@<debian-ip> hostname` (done in [7.6](#76-check-the-leases-and-reach-debian-from-the-host)) | works (replies to host-initiated connections are allowed) | PASS: host-initiated SSH to Debian worked; the remote command printed `lab01-target`                                                                                                    |
| P5  | Kali reaches Debian's SSH port | Kali: `nc -zv -w3 <debian-ip> 22`                                                                              | succeeds                                                  | PASS: `22 (ssh) open`, `exit=0`; `nc` also resolved the name `lab01-target` through the lab's own DHCP/DNS |

Negative tests (must fail):

| #   | Test                                                   | Run on                                                                                            | Expected                               | Result                                                                                                                                               |
| --- | ------------------------------------------------------ | ------------------------------------------------------------------------------------------------- | -------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| N1  | Kali to a port on the host                                | Kali: `nc -zv -w3 10.77.100.1 <port>` for a port the host really listens on, and for a closed one | no answer (timeout) for both           | PASS: both attempts timed out, `exit=1`; the host-side control to the same listener succeeded (`exit=0`), so the listener was running |
| N2  | Kali to the host's lab address                       | Kali: `ping -c2 -W2 10.77.100.1`                                                                  | no reply                               | PASS: 2 sent, 0 received, 100% loss                                                                                                                  |
| N3  | Kali to my home network                              | Kali: `ping -c2 -W2 <home-router-address>`; also `ip route`                                          | network unreachable (no default route) | PASS: `Network is unreachable`; `ip route` lists only `10.77.100.0/24`                                                                                                                                              |
| N4  | Kali to a VPN address | Kali: `ping -c2 -W2 <that address>`                                                               | unreachable                            | PASS: `Network is unreachable`                                                                                                                                              |
| N5  | Kali to the internet by IP address                            | Kali: `ping -c2 -W2 1.1.1.1`                                                                      | unreachable                            | PASS: `Network is unreachable`                                                                                                                                              |
| N6  | Kali to the internet by name                          | Kali: `getent hosts debian.org`                                                                   | fails           | PASS: no output, `exit=2` (name not found)                                                                                                                                              |
| N7  | IPv6                                                   | Kali: `ip -6 a`; `ping -6 -c2 -W2 2606:4700:4700::1111`                                           | only a link-local address; unreachable | PASS: only `::1` and an `fe80::` link-local address; IPv6 ping `Network is unreachable`                                                                                                                                              |
| N8  | Extra network cards                                             | host: `domiflist` for both guests                                                                 | exactly one network card each                   | PASS: one network card each, both on `lab01`; `default` inactive; forwarding 0 and 0                                                                                                                                              |

Why turning off forwarding is not enough proof by itself: a DNS path, an extra network card, IPv6 or a leftover NAT network could still leave a way out. That is why N6, N7 and N8 exist.

### 8.1 The addresses I used

I collected both addresses in Stage 7: Debian's in [7.5](#75-start-debian-and-check-its-address) and both in the lease table in [7.6](#76-check-the-leases-and-reach-debian-from-the-host). I used them as `<debian-ip>` and `<kali-ip>` below.

### 8.2 Positive controls

**P1 and P4** (the DHCP leases and the host's SSH login) were done in [7.6](#76-check-the-leases-and-reach-debian-from-the-host). That screenshot is their evidence. They pass because it shows two leases and the output `lab01-target`.

Next, on **Kali** (P2 and P5):

```bash
ping -c3 <debian-ip>
nc -zv -w3 <debian-ip> 22; echo "exit=$?"
```

**Expected:** 3 replies, `22 (ssh) open` and `exit=0`. `echo "exit=$?"` prints the exit status: `0` means success and anything else means failure. Some versions of `nc` print nothing when it fails, so the exit status gives me something I can screenshot.

![P2 and P5 from Kali: ping and SSH port](../images/76-positive-kali.png)

Then on **Debian** (P3):

```bash
ping -c3 <kali-ip>
```

**Expected and observed:** 3 replies. (If nothing had answered, I would have checked whether Kali's firewall blocks ping before blaming the lab.)

![P3 from Debian: ping to Kali](../images/77-positive-debian.png)

If a positive control fails, I stop, because the negative tests would prove nothing.

### 8.3 Negative tests

**N1 and N2: the host.** The test needs a port that is open on the host **and** that the host's normal firewall already allows from other networks. Otherwise the normal firewall would block it anyway, and the test would pass even without my lab rules. So instead of using a real application's port, I started a throwaway listener on a port the firewall allows. I listed the accept rules with `sudo iptables -S nixos-fw` and picked a TCP port that had one (TCP **1750** was open from every network).

On the **host**, in a first terminal, I started the listener and left it running:

```bash
nc -lk 1750
```

In a second terminal on the **host**, I showed that the listener was bound to all interfaces and ran the control (it must succeed). I took the screenshot in this terminal, because the listener's own terminal stays blank:

```bash
ss -tln | grep ':1750'
nc -zv -w3 127.0.0.1 1750; echo "exit=$?"
```

**Expected and observed:** a `LISTEN` line for `0.0.0.0:1750`, then `succeeded` and `exit=0`.
![Host check: listener on 1750 and the positive control](../images/78-host-listener-control.png)

Then on **Kali**:

```bash
nc -zv -w3 10.77.100.1 1750; echo "exit=$?"      # the open port
nc -zv -w3 10.77.100.1 9999; echo "exit=$?"      # a port nothing listens on
ping -c2 -W2 10.77.100.1
```

**Observed:** both `nc` attempts timed out and printed `exit=1`, and the ping got 100% packet loss. I kept the `exit=` lines in the screenshot. The `inverse host lookup failed` lines only mean `nc` tried to turn the address into a name (`-n` skips that). The host's own connection to the listener worked, while Kali's timed out. The firewall rules are in 8.4. I stopped the listener with Ctrl+C afterwards.

![N1 and N2](../images/x12-negative-host-services.png)

**N3, N4 and N5: LAN, VPN and internet.** I identified the default gateway on the host (`ip route`, the `default via` line) and a VPN address (`ip -br a`), then ran the following on Kali. The screenshot substitutes `192.168.1.1` for the real gateway address.

```bash
ip route
ping -c2 -W2 <home-router-address>
ping -c2 -W2 <vpn-address>
ping -c2 -W2 1.1.1.1
```

**Observed:** `ip route` listed only `10.77.100.0/24`, and each ping reported `Network is unreachable`. Kali has no default route, so its kernel rejected the packets before they left the guest. These results describe Kali's routing table. They do not show how the host would behave if a guest added a route (see [8.6](#86-additional-network-checks)).

![N3 and N5 from Kali: only the lab route, and Network is unreachable for a LAN stand-in and the internet](../images/x13-negative-lan-internet.png)

I ran N4 the same way with the real VPN address and observed `Network is unreachable`. The address is withheld for privacy and I have no screenshot for N4, so I list it as observed but not shown.

**N6 and N7: DNS and IPv6.**

```bash
getent hosts debian.org; echo "exit=$?"
ip -6 a
ping -6 -c2 -W2 2606:4700:4700::1111
```

**Observed:** `getent` printed nothing and `exit=2` (not found), so the normal resolver lookup failed. [N10](#86-additional-network-checks) queries the lab DNS server directly. `ip -6 a` showed `::1` on loopback and a `fe80::` link-local address on `eth0`. The IPv6 ping reported `Network is unreachable`.

![N6 and N7](../images/x14-negative-dns-ipv6.png)

**N8: extra network cards.** I ran `virsh -c qemu:///system domiflist` for both VMs again and compared it with [7.3](#73-verify-both-guests). Both still had exactly one card on `lab01`. Here is the same check again:

![Both VMs on lab01 with one network card each, and default inactive](../images/n8-network-cards-orca.png)

### 8.4 Host firewall evidence

The firewall counters on the host can show what happened. These are the commands I ran on the **host**:

```bash
sudo iptables -L nixos-fw -v -n --line-numbers | head -8
sudo iptables -S LIBVIRT_FWO
sudo iptables -S LIBVIRT_FWI
lsmod | grep br_netfilter; echo "exit=$?"
sysctl net.ipv4.ip_forward net.ipv6.conf.all.forwarding
```

**Expected:** the lab bridge rules at the top of the `nixos-fw` chain, above the global allow rules. `LIBVIRT_FWO` and `LIBVIRT_FWI` should have rules rejecting forwarding to and from `virbr-lab01`. The `br_netfilter` line shows whether bridge traffic also passes through iptables. Forwarding should be `0` and `0`.

![Firewall chain, forwarding rules, br_netfilter and forwarding settings](../images/x15b-forwarding-and-bridge-netfilter.png)

**Remaining output:** one `REJECT` rule for `virbr-lab01` in each of `LIBVIRT_FWO` and `LIBVIRT_FWI`, so libvirt rejects forwarded traffic to and from the lab bridge. `lsmod` printed nothing and `exit=1`, so `br_netfilter` is not loaded. Both forwarding settings are `0`. I keep the exit status because `lsmod` prints nothing when the module is absent.

**Observed** (`iptables -L nixos-fw -v -n`): the three NixOS DHCP and DNS accept rules for the lab bridge had zero matches, because libvirt's own `LIBVIRT_INP` chain, which is evaluated first in `INPUT`, accepts those ports (see [8.6](#86-additional-network-checks)). The refuse rule at position 4 had matched 3,684 packets. That counter includes all traffic that matched and cannot be attributed to individual test probes. The `LIBVIRT_FWO` and `LIBVIRT_FWI` output shows reject rules for forwarding to and from the bridge.

### 8.5 Summary

The tables above record the results from this lab. A passing negative test means the tested connection failed as expected. It does not establish that no other path exists. The limits of each conclusion are in the [validation matrix](validation.md).

### 8.6 Additional network checks

**N9. Temporary route.** Kali initially had no route to `192.0.2.1`, an address from the TEST-NET-1 documentation range. I added a route for that single address through `10.77.100.1`. The ping received no reply and no ICMP error. I then removed the route and Kali again reported `Network is unreachable`. Host forwarding stayed at `0`. Because the destination is a documentation address that no router should forward, the result does not distinguish host policy from the destination being unroutable. The absence of an ICMP error suggests the kernel dropped the packets because forwarding is disabled, rather than libvirt's reject rules answering, but I did not capture packets to confirm this.

![The temporary route, ping result, and route removal in Kali](../images/forwarding-enforcement-test-orca.png)

**N10. DNS.** Kali's resolver pointed at `10.77.100.1`. The lab DNS server returned `10.77.100.89` for `lab01-target` and answered `REFUSED` for `debian.org`. This matches libvirt's generated dnsmasq configuration for `lab01`, which contains `no-resolv` and so has no upstream resolver (see the configuration excerpt below). Only these two names were queried, over UDP.

![lab01 dnsmasq options and the host firewall order](../images/dns-firewall-config-orca.png)

The excerpt shows three further facts. `dhcp-option=3` with no value means the DHCP server offers no default gateway, which matches the guests' routing tables. Libvirt's `LIBVIRT_INP` chain accepts DNS and DHCP on the bridge and is evaluated before `nixos-fw` in `INPUT`, which explains the zero counters on the NixOS accept rules. The IPv6 `nixos-fw` chain carries the same `INVALID,NEW` refuse rule for the bridge. I did not test guest-to-host IPv6 traffic, and the lab network has no IPv6 range.

![Kali's direct DNS lookups](../images/dns-resolver-check-orca.png)

**N11. Host ports.** From Kali, TCP port 53 was open on the host's lab address and TCP ports 22, 80 and 1750 were filtered. The scan covered four TCP ports only, from Kali only. UDP and IPv6 were not scanned.

![The four TCP ports checked from Kali](../images/host-port-check-orca.png)

**N12. Host reboot.** After NixOS restarted, `lab01` and `default` were inactive and both forwarding settings were `0`. The four lab firewall rules were still present. After I started `lab01` and restored both VMs from their managed-save images, Kali could ping Debian, and Kali's connection to the host's test listener timed out while the host reached the listener locally.

![Network status, firewall rules, and connection checks after reboot](../images/reboot-persistence-orca.png)

## Stage 9 - Snapshots and recovery

**Goal:** a clean starting point I can go back to, and proof that going back works.

A **snapshot** saves a disk state inside the same qcow2 file. It is **not a backup**: if the file or its filesystem is lost, the snapshots are lost with it. Each snapshot also retains blocks that later change, so the physical size can grow beyond the guest-visible capacity. I keep a small number of snapshots per VM and watch `df -h /`. A real backup is a copy of the shut-off disk file on another drive.

### 9.1 Snapshot the Debian target

I shut Debian down first so its disk was in a clean state, then on the **host**:

```bash
virsh -c qemu:///system snapshot-create-as lab01-target clean-baseline "Fresh Debian install, SSH only"
virsh -c qemu:///system snapshot-list lab01-target
```

![Creating the Debian snapshot and listing it](../images/79-debian-snapshot-created.png)

### 9.2 Restore test

I started Debian from the **host**:

```bash
virsh -c qemu:///system start lab01-target
```

![Starting Debian for the revert test](../images/80-start-debian-for-revert-test.png)

Then I made a non-destructive change on **Debian**:

```bash
touch ~/revert-test.txt
ls ~/revert-test.txt
sudo shutdown now
```

![Test file created on Debian before the revert, then shutdown](../images/81-revert-test-file-created.png)

On the **host**, I restored the snapshot and started Debian again:

```bash
virsh -c qemu:///system snapshot-revert lab01-target clean-baseline
virsh -c qemu:///system start lab01-target
```

![Reverting Debian to clean-baseline and starting it again](../images/82-revert-and-start.png)

Then I looked for the file on **Debian**:

```bash
ls ~/revert-test.txt
```

**Observed:** `ls` reported `No such file or directory`, so Debian was back in its baseline state.

![After the revert the test file is gone](../images/83-revert-test-file-gone.png)

### 9.3 Snapshot the Kali workstation

I shut Kali down, then on the **host**:

```bash
virsh -c qemu:///system snapshot-create-as lab01-kali clean-baseline "Imported image, default password changed"
virsh -c qemu:///system snapshot-list lab01-kali
```

![Kali snapshot list (the error is only because the snapshot already existed)](../images/84-kali-snapshot-list.png)

The Kali restore test passed as well. I saved Kali's running state first so the test would not discard my session. The test file existed before the restore and was gone after booting from `clean-baseline`. I then returned Kali to the saved state.

![The test file before restoring Kali](../images/kali-revert-before-orca.png)

![The file missing after booting Kali from clean-baseline](../images/kali-revert-after-orca.png)

### 9.4 Storage cost

The Kali image is large, so I measured what the snapshots cost. On the **host**:

```bash
virsh -c qemu:///system domblkinfo lab01-target vda
sudo du -h /var/lib/libvirt/images/lab01-target.qcow2 /var/lib/libvirt/images/lab01-kali.qcow2
df -h /
```

`domblkinfo` works on a running VM, but `qemu-img info` fails with `Failed to get shared "write" lock`. `domblkinfo`'s Physical value is the file's apparent size, and `du` shows the real space used.

![Disk usage after the snapshots](../images/85-disk-usage-after-snapshots.png)

**Observed:** `domblkinfo` for the Debian disk showed Capacity 8,589,934,592 bytes (8 GiB), Allocation 2,419,081,216 bytes (about 2.25 GiB written) and Physical 8,591,507,456 bytes (the apparent file size). `du -h` showed the real space used: **2.3 GB** for Debian and **16 GB** for Kali, about the same as before the snapshots. The root filesystem stayed at about 89% used with 24 GB free. Free space on the same filesystem later fell from 23 GB to 21 GB when I saved both running VMs to managed-save images before the reboot test, which shows that VM state files also consume host storage.

**Result:** both snapshots were listed, and the test file was absent after restoring each baseline.

## Troubleshooting

- **Debian did not have an installer to boot.** In virt-manager, only the empty disk was checked. I enabled the CD-ROM and put it first. I ejected the ISO after installing Debian so it would boot from the disk.
- **IPv4 forwarding stayed on after NAT stopped.** The forwarding setting is for the whole host. It was set back to `0` after Debian moved to `lab01`, and the reboot check confirmed it was still off.
- **`pkexec mv` could not find the Kali disk.** I was in Downloads, but `pkexec pwd` showed `/root`. Giving `mv` the full path fixed it.
- **`qemu-img info` reported a lock.** Debian was using the disk. I used `virsh -c qemu:///system domblkinfo lab01-target vda` to check the size while the VM was running.

## References

- libvirt network XML: <https://libvirt.org/formatnetwork.html>
- libvirt storage pools: <https://libvirt.org/storage.html>
- Debian image verification: <https://www.debian.org/CD/verify>
- Kali image downloads and verification: <https://www.kali.org/docs/introduction/download-official-kali-linux-images/>
- NixOS manual: <https://nixos.org/manual/nixos/stable/>
