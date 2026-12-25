{ config, ... }:
{
  # User Configuration
  users.users.hoarder = {
    isNormalUser = true;
    description = "Storage Admin";
    extraGroups = [
      "wheel"
      "networkmanager"
      "systemd-journal"
    ];
    hashedPassword = "!";
    createHome = true;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGkdrjnOfJgtdCbs6Ai4j0jghU4I9VhULKWS9ONOPmvw dadmin@nixbook"
    ];
  };
}
