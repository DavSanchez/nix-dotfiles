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

  tool = pkgs.writeShellApplication {
    name = "tool-of-the-day";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
    ];
    text = ''
      catalog=${lib.escapeShellArg "${catalog}/catalog.tsv"}
      state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/tool-of-the-day"
      seen_file="$state_dir/seen"

      usage() {
        cat <<'EOF'
      Usage: tool-of-the-day [OPTION]

      Print one tool declared in your Home Manager configuration, chosen without
      repeats until every tool has had a turn. Also runs automatically in fresh
      interactive shells (skipped in nested shells).

        (no option)       Print the next suggested tool
        --on-shell-start  Same, but stay silent in nested shells and non-TTYs
        --all             List every tool in the catalog
        --seen            List tools already shown in the current cycle
        --reset           Clear the current cycle
        -h, --help        Show this help

      Expand a suggestion with:  tldr <command>   or   <command> --help
      State: $state_dir
      EOF
      }

      on_shell_start=0
      case "''${1:-}" in
        -h|--help) usage; exit 0 ;;
        --on-shell-start) on_shell_start=1 ;;
        --all)
          awk -F'\t' '{ for (i = 3; i <= NF; i++) printf "%s (%s) — %s\n", $i, $1, $2 }' "$catalog"
          exit 0
          ;;
        --seen)
          if [[ ! -s $seen_file ]]; then
            echo "No tools seen yet in this cycle."
            exit 0
          fi
          while IFS=$'\t' read -r pkg bin; do
            printf '%s (%s)\n' "$bin" "$pkg"
          done < "$seen_file"
          exit 0
          ;;
        --reset)
          rm -f "$seen_file"
          echo "Cleared the tool-of-the-day cycle."
          exit 0
          ;;
        "")
          ;;
        *)
          echo "tool-of-the-day: unknown option: $1" >&2
          usage >&2
          exit 2
          ;;
      esac

      if [[ $on_shell_start -eq 1 ]]; then
        [[ -t 1 ]] || exit 0
        parent="$(ps -o comm= -p "$PPID" 2>/dev/null || true)"
        parent="''${parent##*/}"
        parent="''${parent#-}"
        case "$parent" in
          zsh|fish|nu|bash|sh|dash|ksh|mksh|tcsh|csh|pwsh|elvish|xonsh|osh|ysh)
            exit 0
            ;;
        esac
      fi

      if [[ ! -s $catalog ]]; then
        [[ $on_shell_start -eq 1 ]] && exit 0
        echo "tool-of-the-day: catalog is empty" >&2
        exit 1
      fi

      mkdir -p "$state_dir"

      pick() {
        local input=$1
        awk -F'\t' -v seen_path="$input" '
          FILENAME == seen_path {
            seen[$1 SUBSEP $2] = 1
            next
          }
          {
            pkg = $1
            for (i = 3; i <= NF; i++) {
              if (!seen[pkg SUBSEP $i]) {
                printf "%s\t%s\t%s\n", pkg, $2, $i
                break
              }
            }
          }
        ' "$input" "$catalog" | shuf -n 1
      }

      seen_input=/dev/null
      if [[ -f $seen_file ]]; then
        seen_input="$seen_file"
      fi

      choice="$(pick "$seen_input")"
      if [[ -z $choice ]]; then
        rm -f "$seen_file"
        choice="$(pick /dev/null)"
      fi

      IFS=$'\t' read -r pkg desc bin <<< "$choice"
      printf '%s\t%s\n' "$pkg" "$bin" >> "$seen_file"

      if [[ $bin == "$pkg" ]]; then
        printf '💡 %s — %s  ·  tldr %s\n' "$bin" "$desc" "$bin"
      else
        printf '💡 %s (%s) — %s  ·  tldr %s\n' "$bin" "$pkg" "$desc" "$bin"
      fi
    '';
  };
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
