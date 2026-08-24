# modules/mysql-performance.nix
#
# High-performance, low-latency MySQL/MariaDB NixOS module.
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
#     enable = true;
#     memoryGiB = 16;            # Physical RAM of this host
#     dataDir = "/data/mysql";   # Should be on fast local NVMe
#     galera = {
#       enable = true;
#       nodeName   = "db01";
#       nodeAddress = "10.0.10.11";
#       clusterName = "wolf_galera";
#       clusterNodes = [
#         "gcomm://10.0.10.11"
#         "gcomm://10.0.10.12"
#         "gcomm://10.0.10.13"
#       ];
#     };
#   };

{ config, lib, pkgs, ... }:

let
  cfg = config.modules.mysqlPerformance;

  # ── RAM-proportional defaults ──────────────────────────────────────────────
  # Buffer pool: 70% of RAM, floored at 128 MiB, expressed in MiB for clarity.
  bufferPoolMiB =
    let raw = builtins.floor (cfg.memoryGiB * 1024 * cfg.bufferPoolRatio);
    in builtins.max 128 (builtins.floor raw);

  # Number of buffer pool instances: 1 per GiB, capped at 64.
  bufferPoolInstances = builtins.min 64 (builtins.max 1 cfg.memoryGiB);

  # InnoDB log capacity: ~25% of buffer pool, capped at 8 GiB.
  redoLogMiB = builtins.min 8192 (builtins.floor (bufferPoolMiB * 0.25));

  # ── Helper: join Galera nodes into a gcomm:// URI ─────────────────────────
  gcommURI = lib.concatStringsSep "," cfg.galera.clusterNodes;

  # ── MySQL configuration text ───────────────────────────────────────────────
  mysqlConfig = ''
    # ── Server identity ──────────────────────────────────────────────────────
    [mysqld]
    user            = mysql
    basedir         = ${pkgs.mariadb}/share/mysql
    datadir         = ${cfg.dataDir}
    socket          = /run/mysqld/mysqld.sock
    pid-file        = /run/mysqld/mysqld.pid
    port            = ${toString cfg.port}

    # ── Character set ────────────────────────────────────────────────────────
    character-set-server  = utf8mb4
    collation-server      = utf8mb4_unicode_ci
    init-connect          = 'SET NAMES utf8mb4'

    # ── Networking ───────────────────────────────────────────────────────────
    bind-address          = ${cfg.bindAddress}
    max-connections       = ${toString cfg.maxConnections}
    # Back-pressure queue; excess connections get ETIMEDOUT instead of silent hang.
    back-log              = 512
    # Latency: keep connections alive to avoid TCP handshake per query.
    wait-timeout          = 600
    interactive-timeout   = 600
    # Disable reverse DNS lookups — eliminates a blocking gethostbyaddr() per connect.
    skip-name-resolve

    # ── Thread pool (MariaDB-specific, better than one-thread-per-connection) ─
    thread-handling       = pool-of-threads
    thread-pool-size      = ${toString cfg.threadPoolSize}
    thread-pool-max-threads = ${toString (cfg.threadPoolSize * 4)}
    thread-pool-idle-timeout = 60

    # ── Connection cache ─────────────────────────────────────────────────────
    thread-cache-size     = ${toString (builtins.min 100 cfg.threadPoolSize)}

    # ══ InnoDB ═══════════════════════════════════════════════════════════════

    # Buffer pool: the single most important tunable.
    # Sized to ${toString bufferPoolMiB} MiB (${toString cfg.memoryGiB} GiB RAM × ${toString cfg.bufferPoolRatio}).
    innodb-buffer-pool-size      = ${toString bufferPoolMiB}M
    innodb-buffer-pool-instances = ${toString bufferPoolInstances}

    # Redo log: larger = fewer checkpoints = less I/O pressure.
    innodb-log-file-size         = ${toString redoLogMiB}M
    innodb-log-files-in-group    = 2
    innodb-log-buffer-size       = 64M

    # fsync strategy: O_DIRECT bypasses the page cache, avoids double-buffering
    # with InnoDB's own buffer pool.
    innodb-flush-method           = O_DIRECT

    # Flush policy: 2 = write+sync log at commit, flush data files once/second.
    # Gives durable commits while batching data-page flushes.
    innodb-flush-log-at-trx-commit = ${toString cfg.flushLogAtTrxCommit}

    # I/O threads: align with storage parallelism.
    innodb-read-io-threads        = ${toString cfg.innodbIOThreads}
    innodb-write-io-threads       = ${toString cfg.innodbIOThreads}

    # Async I/O — keep native for NVMe, avoids libaio overhead in some kernels.
    innodb-use-native-aio         = ON

    # Page size: 16K default is a good all-rounder; 8K reduces lock granularity
    # for OLTP. Changing requires reinitialising the datadir.
    innodb-page-size              = 16384

    # Purge threads: parallel undo purging reduces history list growth.
    innodb-purge-threads          = 4

    # Adaptive flushing prevents burst I/O spikes during checkpoint.
    innodb-adaptive-flushing      = ON
    innodb-adaptive-flushing-lwm  = 10

    # Change buffering: merge secondary-index changes in buffer pool before flush.
    innodb-change-buffering       = all
    innodb-change-buffer-max-size = 25

    # Read-ahead: enable for sequential scans, keep random-read-ahead off (OLTP).
    innodb-read-ahead-threshold   = 56
    innodb-random-read-ahead      = OFF

    # Stats: reduce background I/O from stats sampling.
    innodb-stats-persistent              = ON
    innodb-stats-auto-recalc             = ON
    innodb-stats-persistent-sample-pages = 20

    # File format / row format (MariaDB ≥ 10.2 defaults are fine, explicit is safer)
    innodb-file-per-table        = ON
    innodb-default-row-format    = dynamic

    # Open files: must be ≤ fs.file-max; large enough for innodb-file-per-table.
    innodb-open-files            = 65536

    # ══ Query cache (disabled — mutex contention kills high-concurrency OLTP) ═
    query-cache-type   = 0
    query-cache-size   = 0

    # ══ Memory pools ══════════════════════════════════════════════════════════
    # Per-session sort buffer: large buffers waste RAM when 1000 conns are open.
    sort-buffer-size           = 2M
    read-buffer-size           = 2M
    read-rnd-buffer-size       = 4M
    join-buffer-size           = 4M
    tmp-table-size             = 64M
    max-heap-table-size        = 64M

    # Table definition/open cache.
    table-open-cache           = 8192
    table-definition-cache     = 4096
    table-open-cache-instances = 8

    # ══ Binary log ════════════════════════════════════════════════════════════
    ${lib.optionalString cfg.binlog.enable ''
    log-bin                    = ${cfg.dataDir}/mysql-bin
    log-bin-index              = ${cfg.dataDir}/mysql-bin.index
    binlog-format              = ROW
    binlog-row-image           = MINIMAL
    binlog-cache-size          = 4M
    max-binlog-size            = 512M
    expire-logs-days           = ${toString cfg.binlog.retentionDays}
    sync-binlog                = 1
    server-id                  = ${toString cfg.binlog.serverId}
    ''}

    # ══ Slow query log ════════════════════════════════════════════════════════
    ${lib.optionalString cfg.slowLog.enable ''
    slow-query-log             = ON
    slow-query-log-file        = ${cfg.dataDir}/slow.log
    long-query-time            = ${toString cfg.slowLog.longQueryTime}
    log-queries-not-using-indexes = ON
    min-examined-row-limit     = 1000
    ''}

    # ══ General performance ════════════════════════════════════════════════════
    # Performance schema: off by default for minimum overhead;
    # enable for profiling sessions only.
    performance-schema         = ${if cfg.performanceSchema then "ON" else "OFF"}

    # Explicit defaults for timestamp — avoids implicit behaviour differences.
    explicit-defaults-for-timestamp = ON

    # ══ Galera cluster ════════════════════════════════════════════════════════
    ${lib.optionalString cfg.galera.enable ''
    # ── Galera provider ──────────────────────────────────────────────────────
    wsrep-on                   = ON
    wsrep-provider             = ${pkgs.mariadb-galera}/lib/galera/libgalera_smm.so
    wsrep-cluster-name         = ${cfg.galera.clusterName}
    wsrep-cluster-address      = gcomm://${gcommURI}
    wsrep-node-name            = ${cfg.galera.nodeName}
    wsrep-node-address         = ${cfg.galera.nodeAddress}

    # InnoDB settings required by wsrep
    wsrep-sync-wait            = 1
    wsrep-slave-threads        = ${toString (builtins.min 8 cfg.threadPoolSize)}
    wsrep-log-conflicts        = ON
    wsrep-max-ws-size          = 2G

    # SST method: mariabackup is crash-safe; rsync is faster but not safe.
    wsrep-sst-method           = mariabackup

    # Galera port (default 4567)
    wsrep-provider-options     = "gcache.size=512M; gmcast.listen_addr=tcp://0.0.0.0:4567"

    # Required: InnoDB must be the default engine.
    default-storage-engine     = InnoDB
    binlog-format              = ROW
    ''}

    [mysql]
    default-character-set      = utf8mb4

    [client]
    default-character-set      = utf8mb4
    socket                     = /run/mysqld/mysqld.sock
    port                       = ${toString cfg.port}
  '';

in {

  # ── Option declarations ────────────────────────────────────────────────────
  options.modules.mysqlPerformance = {

    enable = lib.mkEnableOption "high-performance MariaDB service";

    package = lib.mkOption {
      type    = lib.types.package;
      default = pkgs.mariadb;
      description = "MariaDB package to use.";
    };

    memoryGiB = lib.mkOption {
      type        = lib.types.int;
      default     = 4;
      description = "Physical RAM of this host in GiB. Used to size InnoDB buffer pool.";
    };

    bufferPoolRatio = lib.mkOption {
      type        = lib.types.float;
      default     = 0.70;
      description = "Fraction of memoryGiB to allocate to innodb-buffer-pool-size.";
    };

    dataDir = lib.mkOption {
      type        = lib.types.str;
      default     = "/var/lib/mysql";
      description = "MySQL data directory. Use a fast local NVMe path for best results.";
    };

    bindAddress = lib.mkOption {
      type        = lib.types.str;
      default     = "0.0.0.0";
      description = "Address mysqld listens on.";
    };

    port = lib.mkOption {
      type    = lib.types.port;
      default = 3306;
    };

    maxConnections = lib.mkOption {
      type    = lib.types.int;
      default = 500;
      description = "max-connections. Set based on expected concurrency, not maximum.";
    };

    threadPoolSize = lib.mkOption {
      type    = lib.types.int;
      default = 16;
      description = "MariaDB thread-pool-size. Typically nCPU or nCPU*2 for I/O-bound.";
    };

    innodbIOThreads = lib.mkOption {
      type    = lib.types.int;
      default = 8;
      description = "innodb-read-io-threads / innodb-write-io-threads.";
    };

    flushLogAtTrxCommit = lib.mkOption {
      type    = lib.types.enum [ 0 1 2 ];
      default = 1;
      description = ''
        0 = fastest, no durability (testing only)
        1 = full ACID (default, safe)
        2 = durable commits, 1-sec data-page flush window (good OLTP trade-off)
      '';
    };

    performanceSchema = lib.mkOption {
      type    = lib.types.bool;
      default = false;
      description = "Enable performance_schema. Adds ~200-400 MiB overhead.";
    };

    openFirewall = lib.mkOption {
      type    = lib.types.bool;
      default = false;
      description = "Open MySQL (and Galera) ports in the firewall.";
    };

    binlog = {
      enable = lib.mkOption {
        type    = lib.types.bool;
        default = false;
        description = "Enable binary logging (required for replication and Galera).";
      };
      serverId = lib.mkOption {
        type    = lib.types.int;
        default = 1;
        description = "Unique server-id for replication topology.";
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
        description = "Seconds. Queries slower than this are logged.";
      };
    };

    galera = {
      enable = lib.mkOption {
        type    = lib.types.bool;
        default = false;
        description = "Enable MariaDB Galera cluster (wsrep).";
      };
      nodeName = lib.mkOption {
        type    = lib.types.str;
        default = config.networking.hostName;
      };
      nodeAddress = lib.mkOption {
        type    = lib.types.str;
        default = "";
        description = "IP address this node advertises to the cluster.";
      };
      clusterName = lib.mkOption {
        type    = lib.types.str;
        default = "galera_cluster";
      };
      clusterNodes = lib.mkOption {
        type    = lib.types.listOf lib.types.str;
        default = [];
        description = "List of gcomm:// peer addresses, e.g. [ \"10.0.10.11\" \"10.0.10.12\" \"10.0.10.13\" ]";
      };
    };

    extraConfig = lib.mkOption {
      type    = lib.types.lines;
      default = "";
      description = "Additional [mysqld] config appended verbatim.";
    };
  };

  # ── Implementation ─────────────────────────────────────────────────────────
  config = lib.mkIf cfg.enable {

    # ── Write config file ────────────────────────────────────────────────────
    environment.etc."mysql/my.cnf".text = mysqlConfig + "\n" + cfg.extraConfig;

    # ── User/group ───────────────────────────────────────────────────────────
    users.users.mysql = {
      isSystemUser = true;
      group        = "mysql";
      description  = "MariaDB service user";
      home         = cfg.dataDir;
    };
    users.groups.mysql = {};

    # ── Packages ─────────────────────────────────────────────────────────────
    environment.systemPackages = [ cfg.package pkgs.mariadb-client ];

    # ── systemd service ───────────────────────────────────────────────────────
    systemd.services.mysql = {
      description = "MariaDB (high-performance)";
      after       = [ "network.target" "local-fs.target" ];
      wantedBy    = [ "multi-user.target" ];

      serviceConfig = {
        Type            = "notify";
        User            = "mysql";
        Group           = "mysql";
        ExecStartPre    = pkgs.writeShellScript "mysql-prestart" ''
          set -euo pipefail
          install -d -m 0750 -o mysql -g mysql "${cfg.dataDir}"
          install -d -m 0755 -o mysql -g mysql /run/mysqld

          # Initialise data directory if empty.
          if [ ! -d "${cfg.dataDir}/mysql" ]; then
            echo "[mysql-prestart] Initialising data directory..."
            ${cfg.package}/bin/mysql_install_db \
              --user=mysql \
              --datadir="${cfg.dataDir}" \
              --defaults-file=/etc/mysql/my.cnf
          fi
        '';
        ExecStart       = "${cfg.package}/bin/mysqld --defaults-file=/etc/mysql/my.cnf";
        ExecReload      = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
        ExecStop        = "${cfg.package}/bin/mysqladmin --socket=/run/mysqld/mysqld.sock shutdown";

        # Restart policy
        Restart         = "on-failure";
        RestartSec      = "5s";
        TimeoutStartSec = "120";
        TimeoutStopSec  = "120";

        # ── OS-level tuning applied via systemd ─────────────────────────────
        # Memory: allow the process to lock its buffer pool into RAM.
        LimitMEMLOCK    = "infinity";

        # File descriptors: needed for innodb-open-files.
        LimitNOFILE     = 1048576;

        # Scheduling: set to batch to avoid competing with network interrupts.
        # Switch to "fifo" + CPUSchedulingPriority=1 for latency-critical setups.
        CPUSchedulingPolicy = "batch";

        # OOM: protect mysqld from the OOM killer at the cost of other procs.
        OOMScoreAdjust  = -900;

        # Private /tmp avoids tmpfs contention from other services.
        PrivateTmp      = true;
      };

      # ── Kernel parameter hints ───────────────────────────────────────────
      # Applied within the service's own cgroup context where possible.
      # Node: transparent huge pages should be set globally — see boot.kernel section.
    };

    # ── Kernel / sysctl tunables ─────────────────────────────────────────────
    boot.kernel.sysctl = {
      # Virtual memory: MySQL manages its own page cache (InnoDB buffer pool),
      # so we want the OS to keep dirty pages longer and swap less aggressively.
      "vm.swappiness"                   = 10;
      "vm.dirty_ratio"                  = 15;
      "vm.dirty_background_ratio"       = 5;

      # Networking: reduce connection overhead.
      "net.core.somaxconn"              = 65535;
      "net.ipv4.tcp_max_syn_backlog"    = 65535;

      # TCP keepalive: detect dead connections faster.
      "net.ipv4.tcp_keepalive_time"     = 300;
      "net.ipv4.tcp_keepalive_intvl"    = 30;
      "net.ipv4.tcp_keepalive_probes"   = 5;

      # Reduce TIME_WAIT socket accumulation under heavy query load.
      "net.ipv4.tcp_tw_reuse"           = 1;

      # File handles
      "fs.file-max"                     = 2097152;
    };

    # Transparent huge pages: "madvise" is safer than "never" while still
    # avoiding the latency spikes of "always" (defrag stalls).
    boot.kernelParams = [ "transparent_hugepage=madvise" ];

    # ── Firewall ─────────────────────────────────────────────────────────────
    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts =
        [ cfg.port ]
        ++ lib.optionals cfg.galera.enable [ 4567 4568 4444 ];
      # Galera: 4567 = wsrep, 4568 = IST, 4444 = SST
    };

    # ── Assertions ───────────────────────────────────────────────────────────
    assertions = [
      {
        assertion = cfg.galera.enable -> cfg.binlog.enable;
        message   = "modules.mysqlPerformance: Galera requires binlog.enable = true.";
      }
      {
        assertion = cfg.galera.enable -> cfg.galera.nodeAddress != "";
        message   = "modules.mysqlPerformance: galera.nodeAddress must be set when galera.enable = true.";
      }
      {
        assertion = cfg.galera.enable -> builtins.length cfg.galera.clusterNodes >= 1;
        message   = "modules.mysqlPerformance: galera.clusterNodes must contain at least one address.";
      }
      {
        assertion = cfg.bufferPoolRatio > 0.0 && cfg.bufferPoolRatio < 1.0;
        message   = "modules.mysqlPerformance: bufferPoolRatio must be between 0 and 1 (exclusive).";
      }
    ];
  };
}
