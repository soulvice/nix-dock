

set shell := [ "bash", "-c" ]

default:
    @just --list

switch host:
    nixos-rebuild switch --flake .#{{host}}

rebuild:
    nixos-rebuild switch --flake .#$(hostname)

[group('nix')]
shell:
    nix develop .#default

[linux]
[group('services')]
list-inactive:
    systemctl list-units -all --state=inactive

[linux]
[group('services')]
list-failed:
    systemctl list-units -all --state=failed

[linux]
[group('services')]
list-systemd:
    systemctl list-units systemd-*

[linux]
[group('docker')]
d-stats:
    docker stats

[linux]
[group('docker')]
d-cd:
    cd /docker

[linux]
[group('nix')]
up:
    nix flake update --commit-lock-file
