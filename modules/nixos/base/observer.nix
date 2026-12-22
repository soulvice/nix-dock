{
  config,
  lib,
  hostname,
  ...
}:
let
  cfg = config.modules.observer;
  collectorsStr = lib.concatStringsSep ", " (map (c: ''"${c}"'') cfg._unixCollectors);
in
{
  options.modules.observer = {
    enable = lib.mkEnableOption "Grafana Alloy observer" // {
      default = true;
    };

    lokiUrl = lib.mkOption {
      type = lib.types.str;
      description = "Loki push endpoint URL";
    };

    metricsUrl = lib.mkOption {
      type = lib.types.str;
      description = "Prometheus remote_write endpoint URL";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 12345;
      description = "Alloy HTTP management port";
    };

    cadvisor.enable = lib.mkEnableOption "cAdvisor metrics via Alloy";

    _unixCollectors = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      internal = true;
      default = [ ];
    };

    _supplementaryGroups = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      internal = true;
      default = [ ];
    };
  };

  config = lib.mkIf cfg.enable {
    modules.observer._unixCollectors = [
      "systemd"
      "processes"
      "cpu"
      "diskstats"
      "filesystem"
      "loadavg"
      "meminfo"
      "netdev"
      "netstat"
      "stat"
      "time"
      "uname"
      "vmstat"
    ];

    modules.observer._supplementaryGroups = [ "systemd-journal" ];

    services.alloy = {
      enable = true;
      extraFlags = [ "--server.http.listen-addr=0.0.0.0:${toString cfg.port}" ];
    };

    environment.etc."alloy/base.alloy".text = ''
      loki.write "default" {
        endpoint {
          url        = "${cfg.lokiUrl}"
          batch_wait = "5s"
          batch_size = 1048576
        }
        external_labels = {
          host = "${hostname}",
        }
      }

      prometheus.remote_write "default" {
        endpoint {
          url = "${cfg.metricsUrl}"
        }
      }

      prometheus.exporter.unix "node" {
        set_collectors = [${collectorsStr}]
      }

      prometheus.scrape "node" {
        targets    = prometheus.exporter.unix.node.targets
        forward_to = [prometheus.remote_write.default.receiver]
      }

      loki.relabel "journal" {
        forward_to = [loki.write.default.receiver]

        rule {
          source_labels = ["__journal__systemd_unit"]
          target_label  = "unit"
        }
        rule {
          source_labels = ["__journal__hostname"]
          target_label  = "hostname"
        }
        rule {
          source_labels = ["__journal_priority_keyword"]
          target_label  = "level"
        }
        rule {
          source_labels = ["__journal__comm"]
          target_label  = "command"
        }
      }

      loki.source.journal "system" {
        max_age    = "12h"
        forward_to = [loki.relabel.journal.receiver]
        labels = {
          job  = "systemd-journal",
          host = "${hostname}",
        }
      }

      loki.source.journal "sshd" {
        matches    = "_SYSTEMD_UNIT=sshd.service"
        forward_to = [loki.relabel.journal.receiver]
        labels = {
          job  = "sshd",
          host = "${hostname}",
        }
      }
    '';

    networking.firewall.allowedTCPPorts = [ cfg.port ];

    systemd.services.alloy = {
      after = [
        "network-online.target"
        "nss-lookup.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "nss-lookup.target" ];
      serviceConfig = {
        Restart = lib.mkForce "on-failure";
        RestartSec = lib.mkForce "10s";
        TimeoutStartSec = lib.mkForce "90s";
        TimeoutStopSec = lib.mkForce "30s";
        PrivateNetwork = lib.mkForce false;
        RestrictAddressFamilies = lib.mkForce [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SupplementaryGroups = lib.mkForce cfg._supplementaryGroups;
      };
    };
  };
}
