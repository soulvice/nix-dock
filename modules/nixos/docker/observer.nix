{ config, lib, ... }:
let
  cfg = config.modules.observer;
in
{
  config = lib.mkIf cfg.enable {
    modules.observer._supplementaryGroups = lib.mkAfter [ "docker" ];

    environment.etc."alloy/docker.alloy".text = ''
      discovery.docker "swarm" {
        host             = "unix:///var/run/docker.sock"
        refresh_interval = "5s"
      }

      discovery.relabel "docker" {
        targets = discovery.docker.swarm.targets

        rule {
          source_labels = ["__meta_docker_container_name"]
          regex         = "/(.*)"
          target_label  = "container"
        }
        rule {
          source_labels = ["__meta_docker_container_image"]
          target_label  = "image"
        }
        rule {
          source_labels = ["__meta_docker_container_id"]
          target_label  = "container_id"
        }
        rule {
          source_labels = ["__meta_docker_container_log_stream"]
          target_label  = "stream"
        }
        rule {
          source_labels = ["__meta_docker_swarm_service_name"]
          target_label  = "service"
        }
        rule {
          source_labels = ["__meta_docker_stack_namespace"]
          target_label  = "stack"
        }
        rule {
          source_labels = ["__meta_docker_swarm_node_hostname"]
          target_label  = "node"
        }
      }

      loki.source.docker "containers" {
        host       = "unix:///var/run/docker.sock"
        targets    = discovery.relabel.docker.output
        forward_to = [loki.write.default.receiver]
      }
    ''
    + lib.optionalString cfg.cadvisor.enable ''

      prometheus.exporter.cadvisor "docker" {}

      prometheus.scrape "cadvisor" {
        targets    = prometheus.exporter.cadvisor.docker.targets
        forward_to = [prometheus.remote_write.default.receiver]
      }
    ''
    + lib.optionalString config.modules.docker.enableGPU ''

      prometheus.scrape "nvidia_gpu" {
        targets    = [{"__address__" = "localhost:${toString config.modules.docker.metrics-gpu-port}"}]
        forward_to = [prometheus.remote_write.default.receiver]
      }
    '';

    # GPU exporter — no Alloy equivalent, keep as a separate NixOS service
    services.prometheus.exporters.nvidia-gpu = lib.mkIf config.modules.docker.enableGPU {
      enable = true;
      port = config.modules.docker.metrics-gpu-port;
      openFirewall = true;
    };
  };
}
