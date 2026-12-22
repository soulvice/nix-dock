{ config, lib, ... }:
let
  cfg = config.modules.observer;
in
{
  config = lib.mkIf cfg.enable {
    modules.observer._unixCollectors = lib.mkAfter [
      "nfs"
      "nfsd"
      "mountstats"
    ];

    environment.etc."alloy/storage.alloy".text = ''
      loki.source.file "nfs" {
        targets    = [{
          __path__ = "/var/log/nfs*",
          job      = "nfs-server",
          host     = "nixos-nfs",
        }]
        forward_to = [loki.write.default.receiver]
      }
    '';
  };
}
