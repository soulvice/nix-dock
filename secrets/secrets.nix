{
  lib,
  config,
  pkgs,
  inputs,
  mysecrets,
  username,
  ...
}:
with lib;
let
  cfg = config.modules.secrets;

  #username = "whale"; # This needs to be changed to dynamic users

  enabledServerSecrets = cfg.docker.enable || cfg.storage.enable;

  noaccess = {
    mode = "0000";
    owner = "root";
  };
  high_security = {
    mode = "0500";
    owner = "root";
  };
  user_readable = {
    mode = "0500";
    owner = username;
  };
  gh-runner = {
    mode = "0500";
    owner = "github-runner-default";
  };
in
{
  imports = [
    inputs.ragenix.nixosModules.default
  ];

  options.modules.secrets = {
    docker.enable = mkEnableOption "NixOS Secrets for Docker Servers";
    storage.enable = mkEnableOption "NixOS Secrets for Storage Servers";
    preservation.enable = mkEnableOption "whether use preservation and ephemeral root file system";
    runners.enable = mkEnableOption "Enable Github Runners";
  };

  config = mkIf (enabledServerSecrets) (mkMerge [
    {
      environment.systemPackages = [
        inputs.ragenix.packages."${pkgs.system}".default
      ];

      # if you changed this key, you need to regenerate all encrypt files from the decrypt contents!
      age.identityPaths =
        if cfg.preservation.enable then
          [
            # To decrypt secrets on boot, this key should exists when the system is booting,
            # so we should use the real key file path(prefixed by `/persistent/`) here, instead of the path mounted by preservation.
            "/persist/etc/ssh/ssh_host_ed25519_key" # Linux
          ]
        else
          [
            "/etc/ssh/ssh_host_ed25519_key"
          ];

      # secrets that are used by all nixos hosts
      age.secrets = {
        "nix-access-tokens" = {
          file = "${mysecrets}/nix-access-tokens.age";
        }
        # access-token needs to be readable by the user running the `nix` command
        // user_readable;

        "tailscale-auth-key" = {
          file = "${mysecrets}/tailscale-auth-key-server.age";
        }
        // high_security;
      };

      assertions = [
        {
          # This expression should be true to pass the assertion
          assertion = !(cfg.docker.enable && cfg.storage.enable);
          message = "Enable either docker or storage secrets, not both!";
        }
      ];
    }

    (mkIf cfg.docker.enable {
      age.secrets = {
        # ---------------------------------------------
        # user can read this file.
        # ---------------------------------------------

        "ssh-key-docker" = {
          file = "${mysecrets}/ssh-key-docker.age";
        }
        // user_readable;

        "ssh-identity-key-docker" = {
          file = "${mysecrets}/ssh-identity-key-docker.age";
        }
        // user_readable;

      };

      # place secrets in /etc/
      environment.etc = {
        #  "/ragenix/ssh-key-docker" = {
        #    source = config.age.secrets."ssh-key-docker".path;
        #    mode = "0600";
        #    user = username;
        #  };

        "/ragenix/ssh-identity-key-docker" = {
          source = config.age.secrets."ssh-identity-key-docker".path;
          mode = "0600";
          user = username;
        };
      };

      systemd.tmpfiles.rules = [
        "d /etc/ssh/authorized_keys.d 0755 root root -"
        "L+ /etc/ssh/authorized_keys.d/${username} - - - - ${config.age.secrets."ssh-key-docker".path}"
      ];

      services.openssh = {
        enable = true;
        authorizedKeysFiles = lib.mkForce [
          "/etc/ssh/authorized_keys.d/%u"
        ];
      };
    })

    (mkIf cfg.runners.enable {
      age.secrets = {
        "github-runner" = {
          file = "${mysecrets}/github-runner.age";
        }
        // gh-runner;
      };
    })

    (mkIf cfg.storage.enable {
      age.secrets = {
        "ssh-key-storage" = {
          file = "${mysecrets}/ssh-key-storage.age";
        }
        // user_readable;

        # ADD: private key for storage→storage SSH (used by modules/nixos/server/storage/ssh.nix)
        "ssh-identity-key-storage" = {
          file = "${mysecrets}/ssh-identity-key-storage.age";
        }
        // user_readable;
      };

      environment.etc = {
        "/ragenix/ssh-key-storage" = {
          source = config.age.secrets."ssh-key-storage".path;
          mode = "0600";
          user = username;
        };

        # ADD: deploy private key to /etc/ragenix/ssh-identity-key-storage
        "/ragenix/ssh-identity-key-storage" = {
          source = config.age.secrets."ssh-identity-key-storage".path;
          mode = "0600";
          user = username;
        };
      };

      services.openssh = {
        enable = true;
        authorizedKeysFiles = lib.mkForce [
          "/etc/ssh/authorized_keys.d/%u"
        ];
      };

      systemd.tmpfiles.rules = [
        "d /etc/ssh/authorized_keys.d 0755 root root -"
        "L+ /etc/ssh/authorized_keys.d/${username} - - - - ${config.age.secrets."ssh-key-storage".path}"
      ];
    })
  ]);
}
