{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib) mkIf mkOption;

  cfg = config.programs.stablebar;

  jsonFormat = pkgs.formats.json { };

  settingsPath = "${config.xdg.configHome}/stablebar/config.json";

  generatedSettings = jsonFormat.generate "stablebar-config.json" cfg.settings;
  # Match mkImpureConfigMerger's pretty-printed JSON so unchanged mutable files
  # can be replaced by a store link when mutableSettings is disabled.
  settingsSource = pkgs.runCommand "stablebar-config.json" { } ''
    ${lib.getExe pkgs.jaq} '.' ${generatedSettings} > "$out"
  '';

  manageImmutableSettings = !cfg.mutableSettings && cfg.settings != { };

  mutableSettingsActivation = lib.hm.generators.mkImpureConfigMerger {
    inherit pkgs;
    format = "json";
    empty = "{}";
    jqOperation = "$dynamic * $static";
    path = settingsPath;
    staticSettings = settingsSource;
    mode = "600";
  };
in
{
  meta.maintainers = with lib.maintainers; [ davsanchez ];

  options.programs.stablebar = {
    enable = lib.mkEnableOption "the StableBar menu bar app";

    package = lib.mkPackageOption pkgs "stablebar" { nullable = true; };

    mutableSettings = mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to merge declared settings into a writable
        {file}`$XDG_CONFIG_HOME/stablebar/config.json` during activation,
        preserving settings added by StableBar or the user. Declared values take
        precedence. Removing a declaration does not remove it from the file.
        The default keeps the configuration file immutable. Switching back to
        immutable settings automatically replaces the writable file only when
        it is byte-identical to the declared settings. Changed files use Home
        Manager's normal collision and backup handling. Empty settings leave
        the file unmanaged.
      '';
    };

    settings = mkOption {
      inherit (jsonFormat) type;
      default = { };
      example = lib.literalExpression ''
        {
          bar = {
            height = 40;
            position = "top";
          };
          widgets = [
            {
              id = "clock";
              type = "clock";
              position = "right";
            }
          ];
        }
      '';
      description = ''
        Configuration written to
        {file}`$XDG_CONFIG_HOME/stablebar/config.json`.

        StableBar saves changes made in its Settings window, setup and the
        command line into this file, including `$schema`, widget definitions and
        `widgetOverrides`, so those edits cannot persist while the file is
        immutable. With {option}`programs.stablebar.mutableSettings` enabled,
        declared values are merged into the app-managed file during activation;
        declared arrays, such as `widgets`, replace arrays saved by the app.
        Files listed in `includes` are watched but never edited by StableBar.

        See
        <https://github.com/stablebox/StableBar/blob/main/docs/configuration.md>
        for the available options.
      '';
    };

    launchd.enable = mkOption {
      type = lib.types.bool;
      default = true;
      example = false;
      description = ''
        Whether to manage StableBar with a launchd agent. Use this instead of
        StableBar's in-app **Open at login** setting, which is unavailable when
        the app is installed outside an Applications folder. Requires
        {option}`programs.stablebar.package` to be non-null.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      (lib.hm.assertions.assertPlatform "programs.stablebar" pkgs [ "aarch64-darwin" ])
    ];

    home.packages = mkIf (cfg.package != null) [ cfg.package ];

    launchd.agents.stablebar = mkIf (cfg.launchd.enable && cfg.package != null) {
      enable = true;
      config = {
        ProgramArguments = [ "${cfg.package}/Applications/StableBar.app/Contents/MacOS/StableBar" ];
        KeepAlive = {
          Crashed = true;
          SuccessfulExit = false;
        };
        RunAtLoad = true;
        ProcessType = "Interactive";
      };
    };

    home.activation.stablebarMutableSettings = mkIf (cfg.mutableSettings && cfg.settings != { }) (
      lib.hm.dag.entryAfter [ "linkGeneration" ] mutableSettingsActivation
    );

    home.activation.stablebarImmutableSettings = mkIf manageImmutableSettings (
      lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] (
        lib.hm.generators.mkImpureConfigCleanup {
          file = config.xdg.configFile."stablebar/config.json";
        }
      )
    );

    xdg.configFile."stablebar/config.json" = mkIf manageImmutableSettings {
      source = settingsSource;
    };
  };
}
