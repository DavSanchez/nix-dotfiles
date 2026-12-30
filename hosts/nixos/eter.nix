{
  inputs,
  config,
  pkgs,
  lib,
  ...
}:
{
  imports = [
    inputs.sops-nix.nixosModules.sops

    ./modules/auditd.nix
    ./modules/deploy.nix
    ./modules/locale.nix
    ./modules/network.nix
    ./modules/nix.nix
    ./modules/node-exporter.nix
    ./modules/ssh.nix
    ./modules/user.nix

    ./eter/hardware-configuration.nix
    ./eter/fs_share.nix
    ./eter/zfs.nix
    ./eter/monitoring.nix
    ./eter/media.nix
    ./eter/livedns.nix
  ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking = {
    # Required for ZFS
    hostId = "bfbc2f21";
    hostName = "eter";
    firewall.allowedTCPPorts = [
      80
      443
    ]
    ++ lib.optionals config.services.nfs.server.enable [
      111
      2049
      4000
      4001
      4002
      20048
    ];
    firewall.allowedUDPPorts = lib.optionals config.services.nfs.server.enable [
      111
      2049
      4000
      4001
      4002
      20048
    ];
  };

  users.users.david = {
    isNormalUser = true;
    description = "David";
    extraGroups = [
      "networkmanager"
      "wheel"
      "multimedia"
    ];
    packages = [
      # firefox
      # thunderbird
    ];
  };
  users.groups = {
    multimedia = { };
  };

  environment.systemPackages = with pkgs; [
    bottom
    ethtool
    helix
  ];

  # journald defaults to SystemMaxUse=10% of the filesystem (~2.6 GiB on eter's
  # 26 GiB root), which competed with the Nix store; 500 MiB keeps ~a week of
  # logs. Smaller values mean less history for post-mortem debugging.
  services.journald.settings.Journal.SystemMaxUse = "500M";

  programs.yazi.enable = true;

  sops = {
    defaultSopsFile = ../../secrets/secrets.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets = {
      zfs_mail_pass = { };
      gandi_pat = { };
      lidarr_api_key = { };
      sonarr_api_key = { };
      radarr_api_key = { };
      jellyfin_api_key = { };
    };
  };

  system.stateVersion = "23.11";
}
