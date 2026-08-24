# modules/metrics/mysql-prometheus.nix
#
# Extends modules.metrics.prometheus with a mysqld_exporter instance.
# Requires modules.mysqlPerformance.enable = true on the same host.
#
# The exporter connects via the local Unix socket — no TCP credentials
# needed, no extra firewall rules for the exporter itself.
#
# Prometheus scrape target (add to your central prometheus.yml):
#   - job_name: mysql
#     static_configs:
#       - targets: [ '<host>:9104' ]
#         labels:
#           host: db01

{ config, lib, pkgs, ... }:

let
  promCfg  = config.modules.metrics.prometheus;
  mysqlCfg = config.modules.mysqlPerformance;

  exporterPort = 9104;

  # Minimal .my.cnf for the exporter user — connects via Unix socket,
  # no password needed when the exporter runs as the mysql system user.
  exporterMyCnf = pkgs.writeText "exporter-my.cnf" ''
    [client]
    socket = /run/mysqld/mysqld.sock
    user   = exporter
  '';

in
{
  config = lib.mkIf (promCfg.enable && mysqlCfg.enable) {

    # ── mysqld_exporter service ────────────────────────────────────────────
    systemd.services.mysqld-exporter = {
      description = "Prometheus mysqld_exporter";
      after       = [ "mysql.service" "network.target" ];
      requires    = [ "mysql.service" ];
      wantedBy    = [ "multi-user.target" ];

      serviceConfig = {
        # Run as mysql so it can reach the Unix socket without a password.
        User            = "mysql";
        Group           = "mysql";
        ExecStart       = lib.escapeShellArgs [
          "${pkgs.prometheus-mysqld-exporter}/bin/mysqld_exporter"
          "--config.my-cnf=${exporterMyCnf}"
          "--web.listen-address=:${toString exporterPort}"
          # Collect everything useful for InnoDB / Galera monitoring.
          "--collect.info_schema.innodb_metrics"
          "--collect.info_schema.innodb_tablespaces"
          "--collect.info_schema.innodb_cmp"
          "--collect.info_schema.innodb_cmpmem"
          "--collect.info_schema.processlist"
          "--collect.info_schema.query_response_time"
          "--collect.info_schema.tables"
          "--collect.info_schema.tables.databases=*"
          "--collect.info_schema.userstats"
          "--collect.info_schema.clientstats"
          "--collect.global_status"
          "--collect.global_variables"
          "--collect.slave_status"
          "--collect.engine_innodb_status"
          "--collect.perf_schema.eventsstatements"
          "--collect.perf_schema.eventsstatementssum"
          "--collect.perf_schema.eventswaits"
          "--collect.perf_schema.file_events"
          "--collect.perf_schema.indexiowaits"
          "--collect.perf_schema.tableiowaits"
          "--collect.perf_schema.tablelocks"
        ];
        Restart         = "on-failure";
        RestartSec      = "5s";
        PrivateTmp      = true;
        NoNewPrivileges = true;
      };
    };

    # ── Create the exporter DB user on first boot ──────────────────────────
    # Runs once after mysql.service is up; idempotent via IF NOT EXISTS.
    systemd.services.mysql-exporter-user = {
      description   = "Create Prometheus exporter DB user";
      after         = [ "mysql.service" ];
      requires      = [ "mysql.service" ];
      before        = [ "mysqld-exporter.service" ];
      wantedBy      = [ "multi-user.target" ];
      serviceConfig = {
        Type      = "oneshot";
        User      = "mysql";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "mysql-create-exporter-user" ''
          ${pkgs.mariadb}/bin/mysql \
            --socket=/run/mysqld/mysqld.sock \
            --user=root <<'SQL'
          CREATE USER IF NOT EXISTS 'exporter'@'localhost'
            IDENTIFIED VIA unix_socket;
          GRANT
            PROCESS,
            REPLICATION CLIENT,
            SELECT
          ON *.* TO 'exporter'@'localhost';
          GRANT SELECT ON performance_schema.* TO 'exporter'@'localhost';
          FLUSH PRIVILEGES;
          SQL
        '';
      };
    };

    # ── Open exporter port ─────────────────────────────────────────────────
    networking.firewall.allowedTCPPorts = [ exporterPort ];

    # ── Node exporter: add diskstats label for the mysql disk ─────────────
    # Ensures /data/mysql disk I/O is visible alongside mysql metrics.
    services.prometheus.exporters.node.enabledCollectors = lib.mkAfter [
      "diskstats"
      "filesystem"
      "perf"
    ];
  };
}
