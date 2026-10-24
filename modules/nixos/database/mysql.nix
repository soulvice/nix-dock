# modules/mysql-performance.nix
#
# High-performance, low-latency MariaDB NixOS module.
#
# Tuning philosophy:
#   - InnoDB buffer pool sized to a configurable fraction of RAM (default 70%)
#   - Redo log throughput tuned for write-heavy workloads
#   - Networking hardened for minimal round-trip latency
#   - OS-level kernel/scheduler hints applied via systemd overrides
#   - Optional Galera cluster support (3-node)
#
# Usage:
#   imports = [ ./modules/mysql-performance.nix ];
#   modules.mysqlPerformance = {
#     enable    = true;
#     memoryGiB = 10;
#     dataDir   = "/data/mysql";
#   };

{ config, lib, pkgs, ... }:

let
  cfg = config.modules.mysqlPerformance;

  # ── RAM-proportional sizing ────────────────────────────────────────────────
  bufferPoolMiB =
    lib.max 128 (builtins.floor (cfg.memoryGiB * 1024 * cfg.bufferPoolRatio));

  redoLogMiB =
    lib.min 8192 (builtins.floor (bufferPoolMiB * 0.25));

  # ── Galera gcomm URI ──────────────────────────────────────────────────────
  gcommURI = lib.concatStringsSep "," cfg.galera.clusterNodes;

  # ── my.cnf ────────────────────────────────────────────────────────────────
  # Only variables that exist in MariaDB 11.4 are included.
  # Removed in 11.4 (fatal unknown variable): innodb-change-buffer-max-size
  # Removed in 11.4 (warnings only):          innodb-buffer-pool-instances
  #                                            innodb-log-files-in-group
  #                                            innodb-change-buffering
  mysqlConfig = ''
    [mysqld]
    user                          = mysql
    basedir                       = ${cfg.package}
    datadir                       = ${cfg.dataDir}
    socket                        = /run/mysqld/mysqld.sock
    pid-file                      = /run/mysqld/mysqld.pid
    port                          = ${toString cfg.port}

    # ── Character set ──────────────────────────────────────────────────────
    character-set-server          = utf8mb4
    collation-server              = utf8mb4_unicode_ci
    init-connect                  = 'SET NAMES utf8mb4'

    # ── Networking ─────────────────────────────────────────────────────────
    bind-address                  = ${cfg.bindAddress}
    max-connections               = ${toString cfg.maxConnections}
    back-log                      = 512
    wait-timeout                  = 600
    interactive-timeout           = 600
    skip-name-resolve

    # ── Thread pool ────────────────────────────────────────────────────────
    thread-handling               = pool-of-threads
    thread-pool-size              = ${toString cfg.threadPoolSize}
    thread-pool-max-threads       = ${toString (cfg.threadPoolSize * 2)}
    thread-pool-idle-timeout      = 60
    thread-cache-size             = ${toString cfg.threadPoolSize}

    # ── InnoDB ─────────────────────────────────────────────────────────────
    innodb-buffer-pool-size       = ${toString bufferPoolMiB}M
    innodb-log-file-size          = ${toString redoLogMiB}M
    innodb-log-buffer-size        = 64M
    innodb-flush-method           = O_DIRECT
    innodb-flush-log-at-trx-commit = ${toString cfg.flushLogAtTrxCommit}
    innodb-read-io-threads        = ${toString cfg.innodbIOThreads}
    innodb-write-io-threads       = ${toString cfg.innodbIOThreads}
    innodb-use-native-aio         = ON
    innodb-purge-threads          = 4
    innodb-adaptive-flushing      = ON
    innodb-adaptive-flushing-lwm  = 10
    innodb-read-ahead-threshold   = 56
    innodb-random-read-ahead      = OFF
    innodb-stats-persistent       = ON
    innodb-stats-auto-recalc      = ON
    innodb-stats-persistent-sample-pages = 20
    innodb-file-per-table         = ON
    innodb-default-row-format     = dynamic
    innodb-open-files             = 65536

    # ── Query cache (disabled) ─────────────────────────────────────────────
    query-cache-type              = 0
    query-cache-size              = 0

    # ── Session memory ─────────────────────────────────────────────────────
    sort-buffer-size              = 2M
    read-buffer-size              = 2M
    read-rnd-buffer-size          = 4M
    join-buffer-size              = 4M
    tmp-table-size                = 64M
    max-heap-table-size           = 64M
    table-open-cache              = 8192
    table-definition-cache        = 4096
    table-open-cache-instances    = 8

    # ── Binary log ─────────────────────────────────────────────────────────
    ${lib.optionalString cfg.binlog.enable ''
    log-bin                       = ${cfg.dataDir}/mysql-bin
    log-bin-index                 = ${cfg.dataDir}/mysql-bin.index
    binlog-format                 = ROW
    binlog-row-image              = MINIMAL
    binlog-cache-size             = 4M
    max-binlog-size               = 512M
    expire-logs-days              = ${toString cfg.binlog.retentionDays}
    sync-binlog                   = 1
    server-id                     = ${toString cfg.binlog.serverId}
    ''}

    # ── Slow query log ─────────────────────────────────────────────────────
    ${lib.optionalString cfg.slowLog.enable ''
    slow-query-log                = ON
    slow-query-log-file           = ${cfg.dataDir}/slow.log
    long-query-time               = ${toString cfg.slowLog.longQueryTime}
    log-queries-not-using-indexes = ON
    min-examined-row-limit        = 1000
    ''}

    # ── Performance schema ─────────────────────────────────────────────────
    performance-schema            = ${if cfg.performanceSchema then "ON" else "OFF"}
    explicit-defaults-for-timestamp = ON

    # ── Galera ─────────────────────────────────────────────────────────────
    ${lib.optionalString cfg.galera.enable ''
    wsrep-on                      = ON
    wsrep-provider                = ${pkgs.mariadb-galera}/lib/galera/libgalera_smm.so
    wsrep-cluster-name            = ${cfg.galera.clusterName}
    wsrep-cluster-address         = gcomm://${gcommURI}
    wsrep-node-name               = ${cfg.galera.nodeName}
    wsrep-node-address            = ${cfg.galera.nodeAddress}
    wsrep-sync-wait               = 1
    wsrep-slave-threads           = ${toString (lib.min 8 cfg.threadPoolSize)}
    wsrep-log-conflicts           = ON
    wsrep-max-ws-size             = 2G
    wsrep-sst-method              = mariabackup
    wsrep-provider-options        = "gcache.size=512M; gmcast.listen_addr=tcp://0.0.0.0:4567"
    default-storage-engine        = InnoDB
    binlog-format                 = ROW
    ''}

    [mysql]
    default-character-set         = utf8mb4

    [client]
    default-character-set         = utf8mb4
    socket                        = /run/mysqld/mysqld.sock
    port                          = ${toString cfg.port}
  '';

in {

  # ── Options ───────────────────────────────────────────────────────────────
  options.modules.mysqlPerformance = {

    enable = lib.mkEnableOption "high-performance MariaDB service";

    package = lib.mkOption {
      type    = lib.types.package;
      default = pkgs.mariadb;
    };

    memoryGiB = lib.mkOption {
      type        = lib.types.int;
      default     = 4;
      description = "Physical RAM of this host in GiB. Sizes the InnoDB buffer pool.";
    };

    bufferPoolRatio = lib.mkOption {
      type        = lib.types.float;
      default     = 0.70;
      description = "Fraction of memoryGiB allocated to innodb-buffer-pool-size.";
    };

    dataDir = lib.mkOption {
      type    = lib.types.str;
      default = "/var/lib/mysql";
    };

    bindAddress = lib.mkOption {
      type    = lib.types.str;
      default = "0.0.0.0";
    };

    port = lib.mkOption {
      type    = lib.types.port;
      default = 3306;
    };

    maxConnections = lib.mkOption {
      type    = lib.types.int;
      default = 500;
    };

    threadPoolSize = lib.mkOption {
      type        = lib.types.int;
      default     = 8;
      description = "thread-pool-size. Match vCPU count for CPU-bound, vCPU×2 for I/O-bound.";
    };

    innodbIOThreads = lib.mkOption {
      type    = lib.types.int;
      default = 8;
      description = "innodb-read-io-threads and innodb-write-io-threads.";
    };

    flushLogAtTrxCommit = lib.mkOption {
      type    = lib.types.enum [ 0 1 2 ];
      default = 1;
      description = "0=no durability, 1=full ACID, 2=durable commits/batched flushes.";
    };

    performanceSchema = lib.mkOption {
      type    = lib.types.bool;
      default = false;
    };

    openFirewall = lib.mkOption {
      type    = lib.types.bool;
      default = false;
    };

    binlog = {
      enable = lib.mkOption {
        type    = lib.types.bool;
        default = false;
      };
      serverId = lib.mkOption {
        type    = lib.types.int;
        default = 1;
      };
      retentionDays = lib.mkOption {
        type    = lib.types.int;
        default = 7;
      };
    };

    slowLog = {
      enable = lib.mkOption {
        type    = lib.types.bool;
        default = true;
      };
      longQueryTime = lib.mkOption {
        type    = lib.types.float;
        default = 1.0;
      };
    };

    galera = {
      enable = lib.mkOption {
        type    = lib.types.bool;
        default = false;
      };
      nodeName = lib.mkOption {
        type    = lib.types.str;
        default = config.networking.hostName;
      };
      nodeAddress = lib.mkOption {
        type    = lib.types.str;
        default = "";
      };
      clusterName = lib.mkOption {
        type    = lib.types.str;
        default = "galera_cluster";
      };
      clusterNodes = lib.mkOption {
        type    = lib.types.listOf lib.types.str;
        default = [];
      };
    };

    extraConfig = lib.mkOption {
      type    = lib.types.lines;
      default = "";
      description = "Extra lines appended to the [mysqld] section.";
    };
  };

  # ── Implementation ────────────────────────────────────────────────────────
  config = lib.mkIf cfg.enable {

    environment.etc."mysql/my.cnf".text = mysqlConfig + "\n" + cfg.extraConfig;

    users.users.mysql = {
      isSystemUser = true;
      group        = "mysql";
      description  = "MariaDB service user";
      home         = cfg.dataDir;
    };
    users.groups.mysql = {};

    environment.systemPackages = [ cfg.package ];

    systemd.services.mysql = {
      description = "MariaDB (high-performance)";
      after       = [ "network.target" "local-fs.target" ];
      wantedBy    = [ "multi-user.target" ];

      serviceConfig = {
        Type  = "notify";
        User  = "mysql";
        Group = "mysql";

        ExecStartPre = [
          # Runs as root (+ prefix) — create dirs and fix ownership
          "+${pkgs.writeShellScript "mysql-prestart-dirs" ''
            set -euo pipefail
            install -d -m 0750 -o mysql -g mysql ${lib.escapeShellArg cfg.dataDir}
            install -d -m 0755 -o mysql -g mysql /run/mysqld
          ''}"
          # Runs as mysql — initialise datadir if needed
          "${pkgs.writeShellScript "mysql-prestart-init" ''
            set -euo pipefail
            if [ ! -d ${lib.escapeShellArg "${cfg.dataDir}/mysql"} ]; then
              echo "[mysql-prestart] Initialising data directory..."
              ${lib.escapeShellArg "${cfg.package}/bin/mariadb-install-db"} \
                --user=mysql \
                --basedir=${lib.escapeShellArg cfg.package} \
                --datadir=${lib.escapeShellArg cfg.dataDir} \
                --auth-root-authentication-method=normal \
                --skip-auth-anonymous-user \
                --skip-test-db
            fi
          ''}"
        ];

        ExecStart  = "${cfg.package}/bin/mariadbd --defaults-file=/etc/mysql/my.cnf";
        ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
        ExecStop   = "${cfg.package}/bin/mariadb-admin --socket=/run/mysqld/mysqld.sock shutdown";

        Restart         = "on-failure";
        RestartSec      = "5s";
        TimeoutStartSec = "120";
        TimeoutStopSec  = "120";

        LimitMEMLOCK        = "infinity";
        LimitNOFILE         = 1048576;
        CPUSchedulingPolicy = "batch";
        OOMScoreAdjust      = -900;
        PrivateTmp          = true;
      };
    };

    boot.kernel.sysctl = {
      "vm.swappiness"                = 10;
      "vm.dirty_ratio"               = 15;
      "vm.dirty_background_ratio"    = 5;
      "net.core.somaxconn"           = 65535;
      "net.ipv4.tcp_max_syn_backlog" = 65535;
      "net.ipv4.tcp_keepalive_time"  = 300;
      "net.ipv4.tcp_keepalive_intvl" = 30;
      "net.ipv4.tcp_keepalive_probes" = 5;
      "net.ipv4.tcp_tw_reuse"        = 1;
      "fs.file-max"                  = 2097152;
    };

    boot.kernelParams = [ "transparent_hugepage=madvise" ];

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts =
        [ cfg.port ]
        ++ lib.optionals cfg.galera.enable [ 4567 4568 4444 ];
    };

    assertions = [
      {
        assertion = cfg.galera.enable -> cfg.binlog.enable;
        message   = "modules.mysqlPerformance: Galera requires binlog.enable = true.";
      }
      {
        assertion = cfg.galera.enable -> cfg.galera.nodeAddress != "";
        message   = "modules.mysqlPerformance: galera.nodeAddress must be set.";
      }
      {
        assertion = cfg.galera.enable -> builtins.length cfg.galera.clusterNodes >= 1;
        message   = "modules.mysqlPerformance: galera.clusterNodes must not be empty.";
      }
      {
        assertion = cfg.bufferPoolRatio > 0.0 && cfg.bufferPoolRatio < 1.0;
        message   = "modules.mysqlPerformance: bufferPoolRatio must be between 0 and 1.";
      }
    ];
  };
}
