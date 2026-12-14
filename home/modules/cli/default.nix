{ lib, pkgs, ... }:
let
  tldrPackage = pkgs.tlrc;
in
{
  imports = [
    ./data.nix
    ./documents.nix
    ./multimedia.nix
    ./navigation.nix
    ./networking.nix
    ./nix.nix
    ./security.nix
    ./social.nix
    ./system.nix
    ./television.nix
    ./terminal.nix
    ./tool-of-the-day.nix
  ];

  programs.toolOfTheDay.enable = lib.mkDefault true;

  home.packages =
    with pkgs;
    [
      ## Utils
      coreutils
      uutils-coreutils
      binutils
      pciutils

      w3m

      tldrPackage
    ]
    ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [ m-cli ]
    ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
      elfutils
      uutils-procps
      # patchelf # present in ./nix.nix
    ];

  services.tldr-update = {
    enable = true;
    package = tldrPackage;
  };
}
