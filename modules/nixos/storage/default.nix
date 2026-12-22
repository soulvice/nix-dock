{ ... }:
{
  imports = [
    ./nfs.nix
    ./packages.nix
    ./observer.nix
    ./users.nix
    ./snapraid.nix
  ];
}
