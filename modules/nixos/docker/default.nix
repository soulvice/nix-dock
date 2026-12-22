{ ... }:
{
  imports = [
    ./docker.nix
    ./nfs.nix
    ./observer.nix
    ./users.nix
    ./networking.nix
    ./swarm-manager.nix
    ./gh-runner.nix
  ];
}
