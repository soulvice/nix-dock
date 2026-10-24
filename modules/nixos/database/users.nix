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
    #openssh.authorizedKeys.keyFiles = [
    #  "${config.age.secrets.ssh-key-storage.path}"
    #];
  };
}
