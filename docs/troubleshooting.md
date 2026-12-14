# Troubleshooting

These are the problems I met while building the lab. Each entry lists the symptom, the cause, the resolution and the evidence I have.

## 1. The new VM had nothing to boot

**Symptom.** In the customize screen only the empty virtual disk was ticked in the boot list.
**Cause.** The firmware tries boot devices in order, and the install CD-ROM was not selected.
**Resolution.** I ticked the CD-ROM and moved it above the disk. After the installation I ejected the ISO so the VM would boot from its disk and not restart the installer.
**Evidence.** [Boot order](../images/15-customize-boot-order.png), [installer menu](../images/16-installer-boot-menu.png), [ejected CD-ROM](../images/45b-cdrom-ejected-orca.png).

## 2. Host IPv4 forwarding stayed on after NAT stopped

**Symptom.** `net.ipv4.ip_forward` changed from 0 to 1 when libvirt's `default` network started and stayed at 1 after it stopped.
**Cause.** libvirt enables forwarding for NAT and does not restore the previous value. The setting applies to the whole host.
**Resolution.** After Debian moved to `lab01`, I stopped the network and set the value back with `sysctl -w`. The host reboot test later showed 0 again.
**Evidence.** [Before and after](../images/11-nat-forwarding-before-after.png), [reset](../images/71-nat-stopped-forwarding-reset.png).

## 3. `pkexec mv` could not find the Kali disk

**Symptom.** `pkexec mv kali-linux-2026.3-qemu-amd64.qcow2 ...` failed with `No such file or directory`, although the file was in the current directory.
**Cause.** `pkexec` starts in `/root`, so the relative file name did not exist there.
**Resolution.** I used the absolute path.
**Evidence.** [Successful move](../images/52-kali-move-disk.png). I have no screenshot of the failure.

## 4. `qemu-img info` refused to open a running VM's disk

**Symptom.** `qemu-img info` reported `Failed to get shared "write" lock`.
**Cause.** QEMU holds a lock on the image while the VM runs.
**Resolution.** I used `virsh domblkinfo`, which works on a running VM.
**Evidence.** [Disk usage](../images/85-disk-usage-after-snapshots.png). I have no screenshot of the error.

## 5. The Kali disk was larger than planned

**Symptom.** I planned for a disk of about 20 GiB. `qemu-img info` reported 80.1 GiB virtual size with 15.5 GiB already allocated.
**Cause.** The pre-built image is thin provisioned with a large virtual capacity.
**Resolution.** I moved the file into the pool instead of copying it, kept one snapshot per VM and checked `df -h /` after changes. I did not shrink the disk.
**Evidence.** [Extraction](../images/01-kali-7z-extract.png), [disk usage](../images/85-disk-usage-after-snapshots.png).

## 6. A storage pool I did not create appeared

**Symptom.** `virsh pool-list --all` listed a `Downloads` pool with autostart on.
**Cause.** virt-manager created it when I browsed to the ISO in that folder.
**Resolution.** VM disks stay in `lab-images`. The extra pool remains defined and can be removed with `pool-destroy` and `pool-undefine`, which do not delete files.
**Evidence.** [Storage browser](../images/54-kali-wizard-choose-volume.png), [readiness check](../images/x01-host-readiness-orca.png).

## 7. A negative test printed nothing

**Symptom.** A blocked `nc` test can print no message.
**Cause.** Some `nc` versions print nothing on timeout, but the exit status is still set.
**Resolution.** I added `echo "exit=$?"` after each command and kept the `exit=` lines in the evidence.
**Evidence.** [N1 and N2](../images/x12-negative-host-services.png).

## 8. Re-running a snapshot command failed

**Symptom.** `snapshot-create-as` reported that `clean-baseline` already exists.
**Cause.** Snapshot names are unique per VM, and I had already created it.
**Resolution.** I used `snapshot-list` to confirm the snapshot. The restore test, not the creation message, is the evidence that it is usable.
**Evidence.** [Kali snapshot list](../images/84-kali-snapshot-list.png).

## 9. Inline comments broke a command in zsh

**Symptom.** `sysctl: cannot stat` errors appeared for a command that had a trailing `# comment`.
**Cause.** My interactive zsh passed the comment text to the command as arguments.
**Resolution.** I ran the lines without trailing comments.
**Evidence.** The walkthrough notes it in [Stage 4.1](walkthrough.md#41-create-the-vm). I have no screenshot of the error.
