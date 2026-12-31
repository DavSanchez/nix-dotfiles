{
  pkgs,
  lib,
  config,
  ...
}:
{
  programs.go = {
    enable = true;
    env.GOPATH = toString (lib.path.append (/. + config.home.homeDirectory) ".go");
  };

  home.packages = with pkgs; [
    gopls # Langserver
    capslock
    go-task
    gotools
    go-tools
    gofumpt
    gomodifytags
    gotests
    gore
    godef
    delve
    gdlv
    impl
    golangci-lint
  ];
}
