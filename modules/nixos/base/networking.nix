{
  config,
  lib,
  pkgs,
  hostname,
  ...
}:

{

  networking = {
    hostName = hostname;

    useDHCP = lib.mkDefault false;

    timeServers = [ "10.0.0.1" ];

    # Was just 127.0.0.1
    nameservers =
      if hostname == "dock01" then
        [
          "10.0.0.1"
          "1.1.1.1"
        ]
      else
        [ "10.0.0.1" ];

    firewall = {
      enable = true;
      allowedTCPPorts = [ 22 ];
    };
    #resolveconf.useLocalresolver = lib.mkIf (hostname == "dock01") true;
  };

  services.resolved = lib.mkIf (hostname != "dock01") {
    enable = true;
    settings.Resolve = {
      # DNS defaults to networking.nameservers = ["10.0.0.1"] — no need to repeat
      FallbackDNS = [
        "1.1.1.1"
        "1.0.0.1"
      ];
      DNSSEC = false;
      DNSStubListener = "yes";
    };
  };
  services.avahi = {
    enable = false;
    openFirewall = true;
    settings = {
      reflector.enable-reflector = true;
      server.allow-interfaces = [
        "ens18"
      ]
      ++ lib.optionals (lib.hasPrefix "dock" config.networking.hostName) [
        "ens19"
        "docker0"
      ];
    };
  };

}
