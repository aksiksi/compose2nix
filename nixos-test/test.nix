{ pkgs, ... }:

let
  # Use pre-pulled image to avoid having to pull images inside the test VMs.
  # https://nixos.org/manual/nixpkgs/stable/#ssec-pkgs-dockerTools-fetchFromRegistry
  nginxImage = pkgs.dockerTools.pullImage {
    imageName = "docker.io/library/nginx";
    finalImageTag = "stable-alpine-slim";
    imageDigest = "sha256:f5fb3bd2fc68f768b81bccad0161f8100ac52b2de4d7b6128421edd2ce136296";
    sha256 = "sha256-yRDW3G/JA4WjVOul4zCHE/Xnpk+7qPGtkueiFje6EOE=";
  };
  sops-nix = builtins.fetchTarball {
    url = "https://github.com/Mic92/sops-nix/archive/f1406619a3884cd5c47992a70b8b35c9c0fcb4c9.tar.gz";
    sha256 = "1iswdpzlyngqlipy14mjmpazx9yybvidpm4sfk74ww9jg3r849b8";
  };
  common = {
    virtualisation.graphics = false;
    virtualisation.oci-containers.containers."myproject-service-a".imageFile = nginxImage;
    virtualisation.oci-containers.containers."service-b".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-no-restart".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-entrypoint".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependency-delayed-health".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependent-started-consumer".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependent-healthy-consumer".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependent-missing-health-optional".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependency-success-job".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependent-success-consumer".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependency-failure-job".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependent-failure-consumer".imageFile = nginxImage;
    virtualisation.oci-containers.containers."myproject-dependent-optional-failure-consumer".imageFile = nginxImage;
    environment.systemPackages = [ pkgs.jq ];
    system.stateVersion = "23.05";
  };
in
{
  name = "basic";
  nodes = {
    docker =
      { pkgs, lib, ... }:
      {
        imports = [
          ./docker-compose.nix
        ];

        custom.prefix.myproject.enable = true;

        # Override restart value and ensure it takes effect.
        systemd.services."docker-service-b" = {
          serviceConfig = {
            Restart = lib.mkForce "on-success";
          };
        };
      }
      // common;
    podman =
      { pkgs, lib, ... }:
      {
        imports = [
          ./podman-compose.nix
          ./sops/podman-compose.nix
          "${sops-nix}/modules/sops"
        ];

        # Override restart value and ensure it takes effect.
        systemd.services."podman-service-b" = {
          serviceConfig = {
            Restart = lib.mkForce "on-success";
          };
        };

        virtualisation.oci-containers.containers."sopstest-app".imageFile = nginxImage;

        # Copy age key early in boot to ensure the sops-secrets service will
        # have access to it for decryption.
        #
        # nixpkgs now enables the systemd stage-1 initrd by default, which does
        # not support boot.initrd.postDeviceCommands. Keep using the scripted
        # initrd so the command below still runs.
        boot.initrd.systemd.enable = false;
        boot.initrd.postDeviceCommands = ''
          cp ${./sops/age-key.txt} /run/age-key.txt
          chmod 700 /run/age-key.txt
        '';

        sops = {
          age.keyFile = "/run/age-key.txt";
          defaultSopsFile = ./sops/secrets.yaml;
          secrets = {
            "api.env" = {};
            "env/env-1.env" = {};
          };
        };
      }
      // common;
  };
  # https://nixos.org/manual/nixos/stable/index.html#sec-nixos-tests
  testScript = ''
    d = {"docker": docker, "podman": podman}

    start_all()

    # Create required directories for Docker Compose volumes and bind mounts.
    for runtime, m in d.items():
      m.succeed("mkdir -p /mnt/media")
      m.succeed("mkdir -p /mnt/media/Books")
      m.succeed("mkdir -p /var/volumes/service-a")
      m.succeed("mkdir -p /var/volumes/service-b")

      # Create the runtime env file shared by the generated containers.
      m.succeed("echo 'ABC=100' > /tmp/test.env")

    for runtime, m in d.items():
      # Wait for root Compose service to come up.
      m.wait_for_unit(f"{runtime}-compose-myproject-root.target")

      # A service_started consumer starts while its dependency is still warming
      # up; only the service_healthy consumer waits for the healthcheck.
      m.systemctl(
        f"stop {runtime}-myproject-dependency-delayed-health.service {runtime}-myproject-dependent-started-consumer.service {runtime}-myproject-dependent-healthy-consumer.service"
      )
      m.systemctl(f"start {runtime}-myproject-dependency-delayed-health.service")
      m.wait_until_succeeds(
        f"{runtime} inspect myproject-dependency-delayed-health --format '{{{{.State.Health.Status}}}}' | grep starting",
        timeout=30,
      )
      m.systemctl(f"start {runtime}-myproject-dependent-started-consumer.service")
      m.wait_for_unit(f"{runtime}-myproject-dependent-started-consumer.service")
      m.succeed(f"{runtime} inspect myproject-dependency-delayed-health --format '{{{{.State.Health.Status}}}}' | grep starting")
      m.wait_for_unit(f"{runtime}-myproject-dependent-healthy-consumer.service", timeout=60)
      m.wait_until_succeeds(f"{runtime} inspect myproject-dependency-delayed-health --format '{{{{.State.Health.Status}}}}' | grep healthy", timeout=60)

      # Wait for container services.
      m.wait_for_unit(f"{runtime}-myproject-service-a.service")
      m.wait_for_unit(f"{runtime}-service-b.service")
      m.wait_for_unit(f"{runtime}-myproject-no-restart.service")

      # Wait until the health check succeeds.
      m.wait_until_succeeds(f"{runtime} inspect service-b | jq .[0].State.Health.Status | grep healthy", timeout=30)

      # Completion is specific to its edge and uses the actual container exit
      # code even though NixOS removes the container after stopping the unit.
      m.systemctl(f"start {runtime}-myproject-dependent-success-consumer.service")
      m.wait_for_unit(f"{runtime}-myproject-dependent-success-consumer.service", timeout=60)
      result_dir = f"/run/compose2nix/{runtime}"
      result_file = f"{result_dir}/myproject-dependency-success-job.result"
      m.succeed(f"test -f {result_file}")
      m.succeed(f"test \"$(stat -c '%U:%G:%a' {result_dir})\" = 'root:root:755'")
      m.succeed(f"systemctl start {runtime}-myproject-dependent-optional-failure-consumer.service")
      m.wait_for_unit(f"{runtime}-myproject-dependent-optional-failure-consumer.service", timeout=60)
      m.succeed(f"systemctl is-failed --quiet {runtime}-myproject-dependency-failure-job.service")
      m.fail(f"systemctl start {runtime}-myproject-dependent-failure-consumer.service")
      m.succeed(f"systemctl is-failed --quiet {runtime}-myproject-dependent-failure-consumer.service")
      m.systemctl(f"start {runtime}-myproject-dependent-missing-health-optional.service")
      m.wait_for_unit(f"{runtime}-myproject-dependent-missing-health-optional.service")

      # Explicit restarts propagate over restart: true.
      before = m.succeed(f"systemctl show -p InvocationID --value {runtime}-myproject-dependent-healthy-consumer.service").strip()
      m.systemctl(f"restart {runtime}-myproject-dependency-delayed-health.service")
      m.wait_until_succeeds(
        f"test \"$(systemctl show -p InvocationID --value {runtime}-myproject-dependent-healthy-consumer.service)\" != \"{before}\"",
        timeout=60,
      )
      m.wait_for_unit(f"{runtime}-myproject-dependent-healthy-consumer.service", timeout=60)

      # Runtime recovery of the dependency must not propagate as an explicit
      # restart to the dependent.
      dependent_id = m.succeed(f"systemctl show -p InvocationID --value {runtime}-myproject-dependent-healthy-consumer.service").strip()
      m.succeed(f"{runtime} kill --signal=KILL myproject-dependency-delayed-health")
      m.wait_until_succeeds(
        f"test \"$(systemctl show -p NRestarts --value {runtime}-myproject-dependency-delayed-health.service)\" -gt 0",
        timeout=60,
      )
      m.succeed(
        f"test \"$(systemctl show -p InvocationID --value {runtime}-myproject-dependent-healthy-consumer.service)\" = \"{dependent_id}\""
      )
      m.wait_until_succeeds(
        f"{runtime} inspect myproject-dependency-delayed-health --format '{{{{.State.Health.Status}}}}' | grep healthy",
        timeout=60,
      )

      # Runtime env files must be loaded by each container, not just service-a.
      for container in ["myproject-service-a", "service-b", "myproject-no-restart"]:
        m.succeed(f"{runtime} exec {container} env | grep -x 'ABC=100'")

      # Ensure that services have correct systemd restart settings.
      m.succeed(f"systemctl show -p Restart {runtime}-myproject-service-a.service | grep -E '=no$'")
      m.succeed(f"systemctl show -p Restart {runtime}-service-b.service | grep -E '=on-success$'")
      m.succeed(f"systemctl show -p Restart {runtime}-myproject-no-restart.service | grep -E '=no$'")

      # Verify tmpfs mount exists and is writable.
      m.succeed(f"{runtime} exec -it service-b mount | grep '/run/cache' | grep tmpfs")
      m.succeed(f"{runtime} exec -it service-b sh -c 'echo tmpfs-ok > /run/cache/probe && cat /run/cache/probe'")

      # Ensure we can reach a container in the same network. Regression test
      # for DNS settings, especially for Podman.
      m.succeed(f"{runtime} exec -it myproject-service-a wget http://no-restart")

      # Verify UpheldBy behavior by stopping the volume service and ensuring
      # that the container goes down, then comes up after the volume is started.
      m.systemctl(f"stop {runtime}-volume-storage.service")
      m.wait_until_fails(f"{runtime}-myproject-service-a.service")
      m.systemctl(f"start {runtime}-volume-storage.service")
      m.wait_for_unit(f"{runtime}-myproject-service-a.service")

      # Stop the root unit.
      m.systemctl(f"stop {runtime}-compose-myproject-root.target")

    # Test sops integration, only for Podman.
    print("Testing sops integration...")

    # Wait for sops compose services to come up.
    podman.wait_for_unit(f"{runtime}-compose-sopstest-root.target")
    podman.wait_for_unit(f"{runtime}-sopstest-app.service")

    # Ensure that secret env files have been loaded by the container.
    m.succeed(f"{runtime} exec -it sopstest-app env | grep 'VERSION' | grep '10'")
    m.succeed(f"{runtime} exec -it sopstest-app env | grep 'APP' | grep 'myapp'")

    # Stop the sops root unit.
    podman.systemctl(f"stop {runtime}-compose-sopstest-root.target")
  '';
}
