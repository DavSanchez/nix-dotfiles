{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.toolOfTheDay;

  sanitize = s: lib.replaceStrings [ "\n" "\r" "\t" ] [ " " " " " " ] s;

  packagesToScan = builtins.filter (
    p:
    let
      pname = p.pname or p.name or "";
    in
    !(builtins.elem pname cfg.ignorePackages)
  ) config.home.packages;

  manifestLine =
    p:
    let
      pname = p.pname or p.name or "";
      rawDesc = (p.meta or { }).description or "";
      cleanedDesc = sanitize rawDesc;
      desc = if cleanedDesc == "" then "no description available" else cleanedDesc;
      binDir = "${lib.getBin p}/bin";
      main = (p.meta or { }).mainProgram or pname;
    in
    lib.concatStringsSep "\t" [
      pname
      desc
      main
      binDir
    ];

  manifest = pkgs.writeText "tool-of-the-day-manifest.tsv" (
    lib.concatStringsSep "\n" (map manifestLine packagesToScan)
  );

  ghcArgs = [
    "-Wall"
    "-Werror"
    "-O"
  ];

  catalogBuilder = pkgs.writers.writeHaskellBin "tool-of-the-day-catalog-builder" {
    inherit ghcArgs;
  } ./tool-of-the-day-catalog.hs;

  # Catalog generated at build time by walking each package's bin/ output.
  # One TSV line per package: package<TAB>description<TAB>binary...
  # The flagship binary (meta.mainProgram / pname) is listed first.
  catalog = pkgs.runCommand "tool-of-the-day-catalog" { } ''
    mkdir -p "$out"
    ${lib.getExe catalogBuilder} ${
      lib.escapeShellArgs ([ "${manifest}" ] ++ cfg.ignoreBinaries)
    } > "$out/catalog.tsv"
  '';

  toolUnwrapped = pkgs.writers.writeHaskellBin "tool-of-the-day" {
    inherit ghcArgs;
  } ./tool-of-the-day.hs;

  tool =
    pkgs.runCommandLocal "tool-of-the-day"
      {
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        meta.mainProgram = "tool-of-the-day";
      }
      ''
        makeWrapper ${lib.getExe toolUnwrapped} "$out/bin/tool-of-the-day" \
          --set TOOL_OF_THE_DAY_CATALOG ${lib.escapeShellArg "${catalog}/catalog.tsv"}
      '';
in
{
  options.programs.toolOfTheDay = {
    enable = lib.mkEnableOption "a one-line tool suggestion in fresh interactive shells";
    ignorePackages = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Package pnames to leave out of the catalog.";
    };
    ignoreBinaries = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "*-config"
        "*-wrapper"
        "*.so"
        "*.so.*"
        "*.dylib"
      ];
      description = "Glob patterns (`*` and `?`) for executable names to leave out of the catalog.";
    };
    enableBashIntegration = lib.hm.shell.mkBashIntegrationOption { inherit config; };
    enableFishIntegration = lib.hm.shell.mkFishIntegrationOption { inherit config; };
    enableNushellIntegration = lib.hm.shell.mkNushellIntegrationOption { inherit config; };
    enableZshIntegration = lib.hm.shell.mkZshIntegrationOption { inherit config; };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      home.file.".local/bin/tool-of-the-day".source = lib.getExe tool;
    })
    (lib.mkIf (cfg.enable && cfg.enableZshIntegration) {
      programs.zsh.initContent = lib.mkOrder 10000 ''
        ${lib.getExe tool} --on-shell-start
      '';
    })
    (lib.mkIf (cfg.enable && cfg.enableFishIntegration) {
      programs.fish.interactiveShellInit = lib.mkAfter ''
        ${lib.getExe tool} --on-shell-start
      '';
    })
    (lib.mkIf (cfg.enable && cfg.enableBashIntegration) {
      programs.bash.initExtra = lib.mkAfter ''
        ${lib.getExe tool} --on-shell-start
      '';
    })
    (lib.mkIf (cfg.enable && cfg.enableNushellIntegration) {
      programs.nushell.extraConfig = lib.mkAfter ''
        if $nu.is-interactive {
          # Nushell captures stdout for config-time external commands, so the
          # tool's isatty check would otherwise see a pipe and stay silent.
          ^${lib.getExe tool} --on-shell-start o> /dev/tty
        }
      '';
    })
  ];
}
