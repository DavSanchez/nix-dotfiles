{
  projectRootFile = "flake.nix";

  # Nix (RFC 166 style)
  programs.nixfmt.enable = true;

  # Shell scripts (*.sh / *.bash); shfmt does not parse zsh, so *.zsh is left out.
  programs.shfmt = {
    enable = true;
    indent_size = 2;
  };
  settings.formatter.shfmt.options = [ "-ci" ];

  # Haskell
  programs.ormolu.enable = true;

  # YAML: keep blank lines and the hand-wrapped folded scalars in CI workflows.
  programs.yamlfmt = {
    enable = true;
    settings.formatter = {
      type = "basic";
      retain_line_breaks = true;
      scan_folded_as_literal = true;
      eof_newline = true;
    };
  };

  # JSON (flake.lock is excluded by treefmt's default *.lock exclude)
  programs.jsonfmt.enable = true;

  # Markdown: keep sentence wrapping, but number ordered lists explicitly.
  programs.mdformat = {
    enable = true;
    settings = {
      number = true;
      wrap = "keep";
    };
  };

  # TOML
  programs.taplo.enable = true;

  # Justfile
  programs.just.enable = true;

  # Sops-encrypted secrets are managed exclusively through sops; never rewrite them.
  settings.excludes = [ "secrets/*" ];

  # Not covered by treefmt-nix: Doom Emacs .el files, Ghostty .glsl shaders, and
  # the stock Zellij .kdl templates (kdlfmt strips the blank lines between their
  # commented option blocks).
}
