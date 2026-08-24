# modules/mysql-provision.nix
#
# Thin declarative wrapper for MariaDB database/user/grant provisioning.
# Intentionally does NOT use services.mysql — it works alongside the
# custom modules.mysqlPerformance service.
#
# Mirrors the interface of services.mysql.ensureDatabases /
# ensureUsers so migration to the NixOS module is trivial if desired.
#
# Usage:
#   modules.mysqlProvision = {
#     enable = true;
#
#     databases = {
#       appdb     = {};
#       analytics = { characterSet = "utf8mb4"; collation = "utf8mb4_bin"; };
#     };
#
#     users = {
#       appuser = {
#         passwordFile = config.age.secrets.appuser-db.path;
#         host         = "%";          # optional, default "%"
#         grants = {
#           "appdb.*"     = "ALL PRIVILEGES";
#           "analytics.*" = "SELECT";
#         };
#       };
#       readonly = {
#         passwordFile = config.age.secrets.readonly-db.path;
#         grants = {
#           "appdb.*" = "SELECT";
#         };
#       };
#     };
#   };

{ config, lib, pkgs, ... }:

let
  cfg      = config.modules.mysqlProvision;
  mysqlCfg = config.modules.mysqlPerformance;
  mysql    = "${mysqlCfg.package}/bin/mariadb";
  socket   = "/run/mysqld/mysqld.sock";

  # ── Types ──────────────────────────────────────────────────────────────────

  databaseOpts = { name, ... }: {
    options = {
      name = lib.mkOption {
        type    = lib.types.str;
        default = name;
      };
      characterSet = lib.mkOption {
        type    = lib.types.str;
        default = "utf8mb4";
      };
      collation = lib.mkOption {
        type    = lib.types.str;
        default = "utf8mb4_unicode_ci";
      };
    };
  };

  userOpts = { name, ... }: {
    options = {
      name = lib.mkOption {
        type    = lib.types.str;
        default = name;
      };
      host = lib.mkOption {
        type    = lib.types.str;
        default = "%";
        description = ''
          Host component of the MariaDB account.
          "%" = any host (default). "localhost" = Unix socket / local only.
        '';
      };
      passwordFile = lib.mkOption {
        type        = lib.types.nullOr lib.types.path;
        default     = null;
        description = ''
          Path to a file containing the plaintext password (e.g. agenix secret).
          If null, the account uses unix_socket auth — no password required.
        '';
      };
      grants = lib.mkOption {
        type        = lib.types.attrsOf lib.types.str;
        default     = {};
        description = ''
          Attribute set mapping "database.table" targets to privilege strings.
          Mirrors services.mysql.ensureUsers[].ensurePermissions.
          e.g. { "appdb.*" = "ALL PRIVILEGES"; "analytics.*" = "SELECT"; }
        '';
        example = lib.literalExpression ''
          {
            "appdb.*"     = "ALL PRIVILEGES";
            "analytics.*" = "SELECT, INSERT";
            "*.*"         = "REPLICATION CLIENT";
          }
        '';
      };
    };
  };

  # ── SQL generation ─────────────────────────────────────────────────────────

  mkDatabaseSQL = db: ''
    CREATE DATABASE IF NOT EXISTS \`${db.name}\`
      CHARACTER SET ${db.characterSet}
      COLLATE ${db.collation};
  '';

  mkUserSQL = user: ''
    CREATE USER IF NOT EXISTS '${user.name}'@'${user.host}'
      ${if user.passwordFile != null
        then "IDENTIFIED BY '___PASS_${user.name}___'"
        else "IDENTIFIED VIA unix_socket"};
    ALTER USER '${user.name}'@'${user.host}'
      ${if user.passwordFile != null
        then "IDENTIFIED BY '___PASS_${user.name}___'"
        else "IDENTIFIED VIA unix_socket"};
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList (target: privs:
      "GRANT ${privs} ON ${target} TO '${user.name}'@'${user.host}';"
    ) user.grants)}
  '';

  # Full SQL template — passwords are placeholders, substituted at runtime.
  sqlTemplate =
    lib.concatMapStrings mkDatabaseSQL (lib.attrValues cfg.databases)
    + lib.concatMapStrings mkUserSQL   (lib.attrValues cfg.users)
    + "\nFLUSH PRIVILEGES;\n";

  # ── Provision script ───────────────────────────────────────────────────────
  provisionScript = pkgs.writeShellScript "mysql-ensure" ''
    set -euo pipefail

    # ── Wait for socket (up to 30s) ──────────────────────────────────────────
    for i in $(seq 1 30); do
      [ -S "${socket}" ] && break
      echo "[mysql-ensure] waiting for socket... ($i/30)"
      sleep 1
    done
    [ -S "${socket}" ] || { echo "[mysql-ensure] ERROR: socket never appeared"; exit 1; }

    # ── Build SQL from template ──────────────────────────────────────────────
    SQL=${lib.escapeShellArg sqlTemplate}

    # ── Substitute passwords at runtime from secret files ────────────────────
    ${lib.concatMapStrings (user:
      lib.optionalString (user.passwordFile != null) ''
        PASS=$(cat ${lib.escapeShellArg user.passwordFile})
        SQL=$(printf '%s' "$SQL" | sed "s|___PASS_${user.name}___|$PASS|g")
        unset PASS
      ''
    ) (lib.attrValues cfg.users)}

    # ── Execute ──────────────────────────────────────────────────────────────
    echo "[mysql-ensure] provisioning databases and users..."
    printf '%s' "$SQL" | ${mysql} --socket="${socket}" --user=root
    echo "[mysql-ensure] done."
  '';

in {

  # ── Options ────────────────────────────────────────────────────────────────
  options.modules.mysqlProvision = {

    enable = lib.mkEnableOption "declarative MariaDB database and user provisioning";

    databases = lib.mkOption {
      type        = lib.types.attrsOf (lib.types.submodule databaseOpts);
      default     = {};
      description = "Databases to ensure exist. Attribute name = database name.";
      example     = lib.literalExpression ''
        {
          appdb     = {};
          analytics = { collation = "utf8mb4_bin"; };
        }
      '';
    };

    users = lib.mkOption {
      type        = lib.types.attrsOf (lib.types.submodule userOpts);
      default     = {};
      description = "Users to ensure exist, with grants. Attribute name = username.";
      example     = lib.literalExpression ''
        {
          appuser = {
            passwordFile = config.age.secrets.appuser-db.path;
            grants       = { "appdb.*" = "ALL PRIVILEGES"; };
          };
        }
      '';
    };
  };

  # ── Implementation ─────────────────────────────────────────────────────────
  config = lib.mkIf (cfg.enable && mysqlCfg.enable) {

    systemd.services.mysql-ensure = {
      description     = "MariaDB — ensure databases and users";
      after           = [ "mysql.service" ];
      requires        = [ "mysql.service" ];
      wantedBy        = [ "multi-user.target" ];
      # Re-run on every activation so new declarations land automatically.
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
        User            = "root";
        ExecStart       = provisionScript;
        PrivateTmp      = true;
        NoNewPrivileges = true;
      };
    };

    # ── Assertions ─────────────────────────────────────────────────────────
    assertions =
      # Every grant target that specifies a named database must be declared.
      lib.flatten (lib.mapAttrsToList (userName: userCfg:
        lib.mapAttrsToList (target: _: {
          assertion =
            # Allow "*.*" global grants and wildcards unconditionally.
            lib.hasPrefix "*" target ||
            # Otherwise the database portion must be declared.
            cfg.databases ? ${lib.head (lib.splitString "." target)};
          message = ''
            modules.mysqlProvision: user "${userName}" has a grant on \
            "${target}" but that database is not declared in \
            modules.mysqlProvision.databases.
          '';
        }) userCfg.grants
      ) cfg.users);
  };
}
