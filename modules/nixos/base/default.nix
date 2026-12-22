{ ... }:
{
  imports = [
    ./hardware.nix
    ./locale.nix
    ./networking.nix
    ./packages.nix
    ./observer.nix
    ./system.nix
    ./tailscale.nix
    ./ssh.nix
  ];
}
