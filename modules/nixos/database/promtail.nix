# modules/metrics/mysql-promtail.nix
#
# Extends modules.metrics.promtail with MySQL log scrape configs.
# Tails the MariaDB error log and slow query log, forwarding to Loki
# with structured labels for filtering in Grafana.
#
# Depends on:
#   modules.metrics.promtail.enable = true
#   modules.mysqlPerformance.enable = true

{ config, lib, ... }:

let
  promtailCfg = config.modules.metrics.promtail;
  mysqlCfg    = config.modules.mysqlPerformance;
  dataDir     = mysqlCfg.dataDir;
  hostname    = config.networking.hostName;

in
{
  config = lib.mkIf (promtailCfg.enable && mysqlCfg.enable) {

    services.promtail.configuration.scrape_configs = [

      # ── MariaDB error log ────────────────────────────────────────────────
      # Captures startup events, InnoDB status, Galera state transitions,
      # and any warnings/errors from the engine.
      {
        job_name = "mysql-error";
        static_configs = [
          {
            targets = [ "localhost" ];
            labels = {
              job      = "mysql";
              log_type = "error";
              host     = hostname;
              __path__ = "${dataDir}/*.err";
            };
          }
        ];
        pipeline_stages = [
          # MariaDB error log format:
          #   YYYY-MM-DD HH:MM:SS <thread_id> [Note|Warning|Error] <msg>
          {
            regex = {
              expression = ''(?P<timestamp>\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})\s+(?P<thread_id>\d+)\s+\[(?P<level>\w+)\]\s+(?P<message>.*)'';
            };
          }
          {
            labels = {
              level     = null; # promoted from regex capture
              thread_id = null;
            };
          }
          {
            timestamp = {
              source = "timestamp";
              format = "2006-01-02 15:04:05";
            };
          }
        ];
      }

      # ── Slow query log ───────────────────────────────────────────────────
      # Each slow query entry is multi-line; the multiline stage collapses
      # them so Loki receives one log entry per query.
      {
        job_name = "mysql-slow";
        static_configs = [
          {
            targets = [ "localhost" ];
            labels = {
              job      = "mysql";
              log_type = "slow_query";
              host     = hostname;
              __path__ = "${dataDir}/slow.log";
            };
          }
        ];
        pipeline_stages = [
          # Collapse multi-line slow query entries into a single stream event.
          # A new entry always starts with "# User@Host" or "# Time".
          {
            multiline = {
              firstline     = "^#\\s+(User@Host|Time)";
              max_wait_time = "3s";
              max_lines     = 128;
            };
          }
          # Extract the key fields from the header comment block.
          {
            regex = {
              expression = ''# User@Host:\s+(?P<db_user>\S+)\s+@\s+(?P<db_host>\S*)\s+.*\n# Query_time:\s+(?P<query_time>[\d.]+)\s+Lock_time:\s+(?P<lock_time>[\d.]+)\s+Rows_sent:\s+(?P<rows_sent>\d+)\s+Rows_examined:\s+(?P<rows_examined>\d+)'';
            };
          }
          {
            labels = {
              db_user       = null;
              db_host       = null;
            };
          }
          # Promote query_time as a metric for histogram alerting.
          {
            metrics = {
              mysql_slow_query_seconds = {
                type        = "Histogram";
                description = "Slow query duration in seconds";
                source      = "query_time";
                config = {
                  buckets = [ 0.1 0.5 1.0 2.0 5.0 10.0 30.0 ];
                };
              };
            };
          }
        ];
      }

      # ── Galera / wsrep log ───────────────────────────────────────────────
      # Galera writes state-change events into the main error log, but also
      # to a separate grastate file. We tail the error log filtered to wsrep.
      # This job is defined only when Galera is enabled.
    ] ++ lib.optionals mysqlCfg.galera.enable [
      {
        job_name = "mysql-galera";
        static_configs = [
          {
            targets = [ "localhost" ];
            labels = {
              job      = "mysql";
              log_type = "galera";
              host     = hostname;
              __path__ = "${dataDir}/*.err";
            };
          }
        ];
        pipeline_stages = [
          # Only forward lines that mention wsrep — avoids duplicating the
          # error log (mysql-error job handles the full stream).
          {
            match = {
              selector  = ''{job="mysql", log_type="galera"}'';
              pipeline_stages = [
                {
                  regex = {
                    expression = "(?i)wsrep|galera|sst|ist|gcache|gcomm";
                  };
                }
              ];
            };
          }
          {
            labels = {
              log_type = null; # keep as "galera"
            };
          }
        ];
      }
    ];
  };
}
