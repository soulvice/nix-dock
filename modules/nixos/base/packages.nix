{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [

    # Disk
    parted
    nfs-utils

    # Diagnostics
    htop
    btop
    dig

    # Editing
    vim

    just
  ];
}
