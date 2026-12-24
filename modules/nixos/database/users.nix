{ config, ... }:
{
  # User Configuration
  users.users.dbadmin = {
    isNormalUser = true;
    description = "Database Admin";
    extraGroups = [
      "wheel"
      "networkmanager"
      "systemd-journal"
    ];
    hashedPassword = "!";
    createHome = true;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICTEcf9PnQ1sOEPiU4KF3lhAeS6niTVw8bM6YyB0mvfK docker-host 2026-05"
    ];
  };
}
