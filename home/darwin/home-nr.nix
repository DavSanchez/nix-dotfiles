{
  inputs,
  pkgs,
  ...
}:
{
  imports = [
    inputs.catppuccin.homeModules.catppuccin

    ../modules/ai
    ../modules/aws.nix
    ../modules/cli
    ../modules/dev
    ../modules/dev/java.nix
    ../modules/direnv.nix
    # ../modules/emacs
    ../modules/git
    ../modules/git/signing-nr.nix
    # ../modules/neovim
    ../modules/nu.nix
    ../modules/starship.nix
    ../modules/vscode
    # ../modules/zed
    ../modules/zsh
    ../modules/bash.nix
    ../modules/fish.nix
    ../modules/zellij
    ../modules/terminals
    ../modules/app.nix
    ../modules/fonts.nix
    ../modules/helix.nix
    ../modules/tmux.nix
    ../modules/nixpkgs.nix
    ../modules/theme.nix

    # Darwin specifics
    ./modules/window-management.nix
  ];

  home = {
    username = "davidsanchez";
    homeDirectory = "/Users/davidsanchez";
    sessionVariables = {
      DOTFILES = "$HOME/.dotfiles";
      EDITOR = "hx";
    };
  };

  programs.zsh.cdpath = [ "/Users/davidsanchez/Developer/NR-Repos" ];
  programs.zsh.shellAliases = {
    sshCAOS = "ssh -i ~/.ssh/caos-dev-arm.cer -o \"StrictHostKeyChecking no\"";
  };

  # Windows 11 dev VM (Parallels). Its DHCP address changes, so ask Parallels for the current one.
  programs.ssh.settings."windowsVM" = {
    User = "davidsanchez";
    ProxyCommand = "sh -c 'nc \"$(prlctl list -f -o ip \"Windows 11\" 2>/dev/null | tail -1 | cut -d\" \" -f1)\" %p'";
  };

  home.sessionPath = [
    "$HOME/.local/bin"
    "$HOME/.rd/bin"
  ];

  home.packages = with pkgs; [
    bruno
    bruno-cli

    obsidian
    obsidian-export

    trivy

    fluxcd
  ];

  programs.vscode.profiles.default.extensions = with pkgs.vscode-extensions; [
    github.vscode-github-actions
    github.vscode-pull-request-github

    redhat.java
    vscjava.vscode-java-pack
    vscjava.vscode-gradle
    vscjava.vscode-java-debug
    vscjava.vscode-java-dependency
    vscjava.vscode-java-test
    vscjava.vscode-maven
  ];

  programs.home-manager.enable = true;

  xdg.enable = true;

  # https://nixos.wiki/wiki/FAQ/When_do_I_update_stateVersion
  home.stateVersion = "25.11";
}
