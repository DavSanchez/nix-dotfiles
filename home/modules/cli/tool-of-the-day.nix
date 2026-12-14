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

  # Catalog generated at build time by walking each package's bin/ output.
  # One TSV line per package: package<TAB>description<TAB>binary...
  # The flagship binary (meta.mainProgram / pname) is listed first.
  catalog = pkgs.runCommand "tool-of-the-day-catalog" { } (
    ''
      set -euo pipefail
      mkdir -p "$out"
      : > "$out/catalog.tsv"
      declare -A seen_binary=()

      ignore_binaries=(
    ''
    + lib.concatMapStringsSep "\n" (pat: "    ${lib.escapeShellArg pat}") cfg.ignoreBinaries
    + ''
      )

      is_ignored_binary() {
        local name=$1 pattern
        for pattern in "''${ignore_binaries[@]}"; do
          if [[ $name == $pattern ]]; then
            return 0
          fi
        done
        return 1
      }
    ''
    + lib.concatMapStringsSep "\n" (
      p:
      let
        pname = p.pname or p.name or "";
        rawDesc = (p.meta or { }).description or "";
        cleanedDesc = sanitize rawDesc;
        desc = if cleanedDesc == "" then "no description available" else cleanedDesc;
        binDir = "${lib.getBin p}/bin";
        main = (p.meta or { }).mainProgram or pname;
      in
      ''
        if [ -d ${lib.escapeShellArg binDir} ]; then
          bins=()
          add_bin() {
            local name=$1
            if is_ignored_binary "$name"; then return; fi
            if [[ -n ''${seen_binary[$name]:-} ]]; then return; fi
            seen_binary[$name]=1
            bins+=("$name")
          }

          if [[ -n ${lib.escapeShellArg main} && -x ${lib.escapeShellArg "${binDir}/${main}"} && ! -d ${lib.escapeShellArg "${binDir}/${main}"} ]]; then
            add_bin ${lib.escapeShellArg main}
          fi

          while IFS= read -r name; do
            if [[ $name == ${lib.escapeShellArg main} ]]; then continue; fi
            add_bin "$name"
          done < <(
            cd ${lib.escapeShellArg binDir}
            for f in *; do
              if [[ -x $f && ! -d $f ]]; then printf '%s\n' "$f"; fi
            done | LC_ALL=C sort
          )

          if [ "''${#bins[@]}" -gt 0 ]; then
            {
              printf '%s\t%s' ${lib.escapeShellArg pname} ${lib.escapeShellArg desc}
              printf '\t%s' "''${bins[@]}"
              printf '\n'
            } >> "$out/catalog.tsv"
          fi
        fi
      ''
    ) packagesToScan
  );

  haskellSource =
    builtins.replaceStrings [ "__TOOL_OF_THE_DAY_CATALOG__" ] [ "${catalog}/catalog.tsv" ]
      (builtins.readFile ./tool-of-the-day.hs);

  tool = pkgs.writers.writeHaskellBin "tool-of-the-day" { } haskellSource;
in
{
  options.programs.toolOfTheDay = {
    enable = lib.mkEnableOption "a one-line tool suggestion in fresh interactive shells";
    ignorePackages = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "coreutils"
        "uutils-coreutils"
        "binutils"
        "binutils-wrapper"
        "grc"
      ];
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
      description = "Shell glob patterns for executable names to leave out of the catalog.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      home.file.".local/bin/tool-of-the-day".source = lib.getExe tool;
    })
    (lib.mkIf (cfg.enable && config.programs.zsh.enable) {
      programs.zsh.initContent = lib.mkOrder 10000 ''
        ${lib.getExe tool} --on-shell-start
      '';
    })
    (lib.mkIf (cfg.enable && config.programs.fish.enable) {
      programs.fish.interactiveShellInit = lib.mkAfter ''
        ${lib.getExe tool} --on-shell-start
      '';
    })
    (lib.mkIf (cfg.enable && config.programs.bash.enable) {
      programs.bash.initExtra = lib.mkAfter ''
        ${lib.getExe tool} --on-shell-start
      '';
    })
    (lib.mkIf (cfg.enable && config.programs.nushell.enable) {
      programs.nushell.extraConfig = lib.mkAfter ''
        if $nu.is-interactive {
          ^${lib.getExe tool} --on-shell-start
        }
      '';
    })
  ];
}
