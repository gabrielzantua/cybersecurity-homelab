{ ... }:
let
  # Isolated libvirt network `lab01`; its definition is in
  # infrastructure/libvirt/networks/lab01.xml and is registered manually with virsh.
  labBridge = "virbr-lab01";
in
{
  # KVM/QEMU guests managed through system libvirt (qemu:///system).
  virtualisation.libvirtd = {
    enable = true;
    # libvirt-guests boot policy: do not start or restore guests at host boot.
    # Per-VM autostart is a separate setting and is disabled on both VMs.
    onBoot = "ignore";
    # The NixOS module defaults to running QEMU as root; use the
    # unprivileged qemu-libvirtd user instead.
    qemu.runAsRoot = false;
    # Only the lab bridge may be used through qemu-bridge-helper.
    allowedBridges = [ labBridge ];
    # Leave the user's ssh configuration untouched.
    sshProxy = false;
  };

  # GUI plus virt-install/virt-clone; preconfigured for qemu:///system.
  programs.virt-manager.enable = true;

  # Replace `youruser`. Membership grants passwordless access to system
  # libvirt through the module's polkit rule, which is effectively
  # root-equivalent on this host. Add only the account that administers VMs.
  users.users.youruser.extraGroups = [ "libvirtd" ];

  # Lab guests may only request DHCP/DNS from the host and receive replies to
  # connections the host started (for example host -> guest SSH). Every other
  # new connection from the lab bridge to the host is refused. Established
  # traffic still falls through to the standard conntrack accept rules.
  # Assumes the NixOS iptables-based firewall (networking.nftables.enable = false).
  networking.firewall.extraCommands = ''
    for ipt in iptables ip6tables; do
      $ipt -I nixos-fw 1 -i ${labBridge} -m conntrack --ctstate NEW,INVALID -j nixos-fw-refuse
    done
    iptables -I nixos-fw 1 -i ${labBridge} -p udp --dport 67 -m conntrack --ctstate NEW -j nixos-fw-accept
    iptables -I nixos-fw 1 -i ${labBridge} -p udp --dport 53 -m conntrack --ctstate NEW -j nixos-fw-accept
    iptables -I nixos-fw 1 -i ${labBridge} -p tcp --dport 53 -m conntrack --ctstate NEW -j nixos-fw-accept
  '';
}
