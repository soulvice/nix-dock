let 
  root = {
    size = "100%";
    content = {
      type = "btrfs";
      extraArgs = [ "-f" ];
      subvolumes = {
        "@root" = {
          mountpoint = "/";
          #mountOptions = [
          #  "compress-force=zstd:1"
          #  "noatime"
          #];
        };
        "@nix" = {
          mountpoint = "/nix";
          mountOptions = [
            "compress-force=zstd:1" # Save space and reduce I/O on SSD
            "noatime"
          ];
        };
        "@home" = {
          mountpoint = "/home";
          mountOptions = [
            "compress-force=zstd:1" # Save space and reduce I/O on SSD
          ];
        };
        "@mysql" = {
          mountpoint = "/var/lib/mysql";
          mountOptions = [
            "compress-force=zstd:1" # Save space and reduce I/O on SSD
          ];
        };
      };
    };
  };

  mysql = {
    size = "100%";
    content = {
      type = "btrfs";
      extraArgs = [ "-f" ];
      subvolumes = {
        "@mysql" = {
          mountpoint = "/data/mysql";
          mountOptions = [
            "nodatacow"  # Disable CoW — critical for database workloads
            "noatime"    # No access time updates
            "nosuid"
            "nodev"
          ];
        };
      };
    };
  };

in {
  disko.devices = {
    disk = {
      db01 = {
        device = "/dev/sda";
        type = "disk";
        content = {
          type = "gpt";
          partitions = {
            inherit root;

            # -- Boot Device --
            boot = {
              size = "1M";
              type = "EF02";
            };
          };
        };
      };

      db01-mysql = {
        device = "/dev/sdb";
        type = "disk";
        content = {
          type = "gpt";
          partitions = {
            inherit mysql;
          };
        };
      };

    };
  };
}