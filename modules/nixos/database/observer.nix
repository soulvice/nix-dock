{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.observer;
  mysqlCfg = config.modules.mysqlPerformance;
  dataDir = mysqlCfg.dataDir;
  hostname = config.networking.hostName;

  exporterPort = 9104;

  exporterMyCnf = pkgs.writeText "exporter-my.cnf" ''
    [client]
    socket = /run/mysqld/mysqld.sock
    user   = exporter
  '';
in
{
  config = lib.mkIf (cfg.enable && mysqlCfg.enable) {

    modules.observer._unixCollectors = lib.mkAfter [ "perf" ];

    modules.observer._supplementaryGroups = lib.mkAfter [ "mysql" ];

    environment.etc."alloy/database.alloy".text = ''
      loki.source.file "mysql_error" {
        targets    = [{
          __path__ = "${dataDir}/*.err",
          job      = "mysql",
          log_type = "error",
          host     = "${hostname}",
        }]
        forward_to = [loki.process.mysql_error.receiver]
      }

      loki.process "mysql_error" {
        forward_to = [loki.write.default.receiver]

        stage.regex {
          expression = `(?P<timestamp>\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})\s+(?P<thread_id>\d+)\s+\[(?P<level>\w+)\]\s+(?P<message>.*)`
        }
        stage.labels {
          values = {
            level     = "",
            thread_id = "",
          }
        }
        stage.timestamp {
          source = "timestamp"
          format = "2006-01-02 15:04:05"
        }
      }

      loki.source.file "mysql_slow" {
        targets    = [{
          __path__ = "${dataDir}/slow.log",
          job      = "mysql",
          log_type = "slow_query",
          host     = "${hostname}",
        }]
        forward_to = [loki.process.mysql_slow.receiver]
      }

      loki.process "mysql_slow" {
        forward_to = [loki.write.default.receiver]

        stage.multiline {
          firstline     = `^#\s+(User@Host|Time)`
          max_wait_time = "3s"
          max_lines     = 128
        }
        stage.regex {
          expression = `# User@Host:\s+(?P<db_user>\S+)\s+@\s+(?P<db_host>\S*)\s+.*\n# Query_time:\s+(?P<query_time>[\d.]+)\s+Lock_time:\s+(?P<lock_time>[\d.]+)\s+Rows_sent:\s+(?P<rows_sent>\d+)\s+Rows_examined:\s+(?P<rows_examined>\d+)`
        }
        stage.labels {
          values = {
            db_user = "",
            db_host = "",
          }
        }
        stage.metrics {
          metric.histogram "mysql_slow_query_seconds" {
            description = "Slow query duration in seconds"
            source      = "query_time"
            buckets     = [0.1, 0.5, 1.0, 2.0, 5.0, 10.0, 30.0]
          }
        }
      }
    ''
    + lib.optionalString mysqlCfg.galera.enable ''

      loki.source.file "mysql_galera" {
        targets    = [{
          __path__ = "${dataDir}/*.err",
          job      = "mysql",
          log_type = "galera",
          host     = "${hostname}",
        }]
        forward_to = [loki.process.mysql_galera.receiver]
      }

      loki.process "mysql_galera" {
        forward_to = [loki.write.default.receiver]

        stage.drop {
          expression = `(?i)wsrep|galera|sst|ist|gcache|gcomm`
          negate     = true
        }
      }
    '';

    environment.etc."alloy/database-metrics.alloy".text = ''
      prometheus.scrape "mysql" {
        targets    = [{"__address__" = "localhost:${toString exporterPort}"}]
        forward_to = [prometheus.remote_write.default.receiver]
      }
    '';

    # mysqld_exporter — cannot use Alloy built-in; unix_socket auth requires running as the mysql OS user
    systemd.services.mysqld-exporter = {
      description = "Prometheus mysqld_exporter";
      after = [
        "mysql.service"
        "network.target"
      ];
      requires = [ "mysql.service" ];
      wantedBy = [ "multi-user.target" ];

      serviceConfig = {
        User = "mysql";
        Group = "mysql";
        ExecStart = lib.escapeShellArgs [
          "${pkgs.prometheus-mysqld-exporter}/bin/mysqld_exporter"
          "--config.my-cnf=${exporterMyCnf}"
          "--web.listen-address=:${toString exporterPort}"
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
        Restart = "on-failure";
        RestartSec = "5s";
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };

    systemd.services.mysql-exporter-user = {
      description = "Create Prometheus exporter DB user";
      after = [ "mysql.service" ];
      requires = [ "mysql.service" ];
      before = [ "mysqld-exporter.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        User = "mysql";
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

    networking.firewall.allowedTCPPorts = [ exporterPort ];
  };
}
