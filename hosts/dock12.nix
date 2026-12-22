{
  config,
  lib,
  pkgs,
  modulesPath,
  inputs,
  ...
}:

{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    ../secrets/secrets.nix
    ../modules/nixos/base
    ../modules/nixos/docker
    inputs.disko.nixosModules.default
    ../disks/dock12.nix
  ];

  # ========================================
  # HARDWARE CONFIGURATION (unique to this host)
  # ========================================
  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "virtio_scsi"
    "sd_mod"
    "sr_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ ];
  boot.extraModulePackages = [ ];

  swapDevices = [ ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

  # ========================================
  # MODULE CONFIGURATION
  # ========================================
  modules.secrets = {
    preservation.enable = false;
    docker.enable = true;
    runners.enable = true;
  };

  modules.runner.enable = true;

  modules.observer = {
    enable = true;
    lokiUrl = "https://loki.svc.w0lf.io/loki/api/v1/push";
    metricsUrl = "https://prometheus.svc.w0lf.io/api/v1/push";
    cadvisor.enable = true;
  };

  modules.docker = {
    metrics-port = 9323;
    mode = "manager";
    manager-addrs = [ "10.0.1.30" ]; # Empty list means create swarm (first manager)
    swarm-manager = {
      enable = true;
      port = 3535;
      interface = "0.0.0.0";
    };
  };

  # Hostname (unique per host)
  networking.hostName = "dock12";
}
