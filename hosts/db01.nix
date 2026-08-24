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
    ../modules/nixos/base
    ../modules/nixos/database
    ../secrets/secrets.nix
    inputs.disko.nixosModules.default
    ../disks/db01.nix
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
  # HOST-SPECIFIC CONFIGURATION
  # ========================================
  # Bootloader for BIOS
  boot.loader.grub = {
    enable = true;
    device = "/dev/sda";
  };

  # ========================================
  # MODULE CONFIGURATION
  # ========================================
  modules.secrets.preservation.enable = false;
  modules.secrets.storage.enable = true;

  modules.metrics = {
    prometheus = {
      enable = true;
      port = 9100;
    };

    promtail = {
      enable = true;
      url = "https://loki.svc.w0lf.io/loki/api/v1/push";
    };
  };

  # Database Configuration
  modules.mysqlPerformance = {
    enable = true;
    memoryGiB = 10;            # Physical RAM of this host
    dataDir = "/data/mysql";   # Should be on fast local NVMe
    galera = {
      enable = false;
    #  nodeName   = "db01";
    #  nodeAddress = "10.0.10.11";
    #  clusterName = "wolf_galera";
    #  clusterNodes = [
    #    "gcomm://10.0.10.11"
    #    "gcomm://10.0.10.12"
    #    "gcomm://10.0.10.13"
    #  ];
    };
  };

  #modules.mysqlProvision = {
  #  enable = true;
  #  
  #  # -- Databases
  #  databases = {
  #    homeassistant = { characterSet = "utf8mb4"; collation = "utf8mb4_bin"; };
  #    analytics = { characterSet = "utf8mb4"; collation = "utf8mb4_bin"; };
  #  };
#
  #  # -- Users
  #  users = {
  #    hass = {
  #      passwordFile = config.age.secrets.appuser-db.path;
  #      host         = "%";          # optional, default "%"
  #      grants = {
  #        "homeassistant.*" = "ALL PRIVILEGES";
  #      };
  #    };
  #    readonly = {
  #      passwordFile = config.age.secrets.readonly-db.path;
  #      grants = {
  #        "homeassistant.*" = "SELECT";
  #        "analytics.*" = "SELECT";
  #      };
  #    };
  #  };
  #};

  # Hostname (unique per host)
  networking.hostName = "db01";

  # Network Configuration
  networking.useDHCP = false;
  networking.interfaces.ens18 = {
    useDHCP = true;
  };

  # Firewall configuration for NFS
  networking.firewall = {
    enable = true;
    allowedTCPPorts = [
      22 # SSH
      2049 # NFS
      111 # RPC
    ];
  };
}
