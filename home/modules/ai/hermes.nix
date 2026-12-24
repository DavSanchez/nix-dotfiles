{
  inputs,
  config,
  lib,
  pkgs,
  ...
}:
let
  basePackage = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default;
  # The nixpkgs the package itself is evaluated against, so the wrapped fetcher
  # below is the same one its own callPackage would supply.
  upstreamPkgs = inputs.hermes-agent.inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system};

  # Upstream files a single nix/pnpm-deps-hash for every platform, but pnpm's
  # macOS-only directory-clone probe creates links/.pacquet-dir-clone-probe-<pid>
  # and leaves the parent behind, so the archived store carries an empty
  # v11/links on darwin that linux never has (upstream #150713). Everything else
  # agrees — the fetch runs with --force --ignore-scripts and
  # force_ignores_platform, and the store index keys match — so removing that
  # directory makes darwin produce the linux archive byte for byte and the
  # pinned hash applies unchanged. Without it `hermes-agent-pnpm-deps` fails its
  # fixed-output check, and the TUI, webapp, desktop frontends and the whole
  # home profile cannot build.
  #
  # This is upstream PR #150967 verbatim. Four checks make it announce its own
  # expiry instead of silently becoming a no-op: two at evaluation (the argument
  # the override needs disappearing, and upstream landing the fix textually) and
  # two in the build (the directory gone, or no longer empty). Delete the whole
  # `let` block once any of them fires.
  dropEmptyCloneProbeDir =
    fetchPnpmDeps: fetchArgs:
    (fetchPnpmDeps fetchArgs).overrideAttrs (
      prev:
      # Linux never gets the directory and needs no change at all, so leave its
      # derivation byte-identical to upstream's.
      lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
        preFixup = (prev.preFixup or "") + ''
          # Once upstream drops the directory itself (PR #150967, or a pnpm that
          # stops probing), this workaround is dead weight: fail so it is deleted.
          if [ ! -d "$storePath/v11/links" ]; then
            echo "hermes-agent-pnpm-deps: the empty v11/links store directory this" >&2
            echo "workaround removes is gone, so upstream has probably fixed #150713." >&2
            echo "Delete dropEmptyCloneProbeDir in home/modules/ai/hermes.nix." >&2
            exit 1
          fi
          # Only an empty directory is expected. A non-empty one means the store
          # changed shape, so the assumption behind the hash no longer holds.
          if ! rmdir "$storePath/v11/links" 2>/dev/null; then
            echo "hermes-agent-pnpm-deps: v11/links is not empty, so this workaround" >&2
            echo "no longer applies. Re-check home/modules/ai/hermes.nix." >&2
            exit 1
          fi
        '';
      }
    );

  # The override reaches pnpmDeps by replacing the fetchPnpmDeps argument of
  # nix/lib.nix, which the package callPackage's itself. Were upstream to stop
  # declaring that argument, the wrapper would be skipped silently and the build
  # would fail later with a bare hash mismatch, so fail here and say what to do.
  hermesLib = inputs.hermes-agent + "/nix/lib.nix";
  canWrapFetcher =
    builtins.pathExists hermesLib && (lib.functionArgs (import hermesLib)) ? fetchPnpmDeps;

  # The build-time checks only run when the store is actually built, and that
  # artifact is shared with linux (same fixed-output hash), so a cache
  # substitution can skip them. A text check on the pinned source cannot be
  # substituted away, so use it as the primary expiry signal — it is the line the
  # upstream fix adds.
  upstreamDropsProbeDir =
    builtins.pathExists hermesLib
    && lib.any (line: lib.hasInfix "rmdir" line && lib.hasInfix "v11/links" line) (
      lib.splitString "\n" (builtins.readFile hermesLib)
    );

  hermesAgent =
    if !canWrapFetcher then
      throw ''
        hermes-agent no longer takes fetchPnpmDeps as a callPackage argument in
        nix/lib.nix, so the pnpm store workaround in
        home/modules/ai/hermes.nix cannot apply. Check whether the
        aarch64-darwin hermes-agent-pnpm-deps hash still mismatches (upstream
        #150713), then delete or rewrite dropEmptyCloneProbeDir.''
    else if upstreamDropsProbeDir then
      throw ''
        hermes-agent now drops the empty v11/links directory itself in nix/lib.nix
        (upstream #150713 / PR #150967), so the workaround in
        home/modules/ai/hermes.nix is dead weight. Delete
        dropEmptyCloneProbeDir and these guards.''
    else
      (basePackage.override (prev: {
        # Only nix/lib.nix declares fetchPnpmDeps, so the guard leaves every other
        # callPackage in the package untouched.
        callPackage =
          path: args:
          prev.callPackage path (
            args
            // lib.optionalAttrs ((lib.functionArgs (import path)) ? fetchPnpmDeps) {
              fetchPnpmDeps = dropEmptyCloneProbeDir upstreamPkgs.fetchPnpmDeps;
            }
          );
      })).overrideAttrs
        (prev: {
          # On macOS the TUI starts its own gateway as a one-off launchd job and
          # writes the inherited environment into the plist with plistlib, which
          # rejects XML-invalid control characters. Shells export ANSI-decorated
          # prompt/less variables (nushell's PROMPT_MULTILINE_INDICATOR, zsh's
          # LESS_TERMCAP_* from home/modules/zsh), so `hermes --tui` fails to
          # start that gateway and loops on reconnects
          # (gateway_launchd_runtime.py: plistlib ValueError). Unset every such
          # variable in the Hermes entry points until upstream strips control
          # characters itself.
          postFixup = (prev.postFixup or "") + ''
            for command in hermes hermes-agent hermes-acp; do
              wrapProgram "$out/bin/$command" --run '
                while IFS= read -r -d "" entry; do
                  name=''${entry%%=*}
                  value=''${entry#*=}
                  if [[ $value == *[[:cntrl:]]* ]]; then
                    unset "$name"
                  fi
                done < <(env -0)
              '
            done
          '';
        });
in
{
  imports = [
    inputs.hermes-agent.homeManagerModules.default
  ];

  sops = {
    defaultSopsFile = ../../../secrets/secrets.yaml;
    age.keyFile = "/Users/david/.config/sops/age/keys.txt";
    secrets."hermes/env" = { };
  };

  programs.hermes-agent = {
    package = hermesAgent;
    enable = true;
  };

  # Configuration only: no gateway or backend daemon runs. Upstream still gates
  # rendering config.yaml and .env on services.hermes-agent.enable, and with
  # gateway and backend at their defaults this starts no launchd agent.
  services.hermes-agent = {
    enable = true;
    package = hermesAgent;
    environmentFiles = [ config.sops.secrets."hermes/env".path ];

    settings = {
      # This block is deep-merged into the existing config.yaml, so a key
      # removed here survives on disk: every value that used to point at the
      # Nous Portal Tool Gateway is overwritten, never deleted.
      # `use_gateway = false` is that same constraint — it was the legacy
      # spelling of the "Nous Subscription" selection and a stale `true`
      # outranks the provider key (tools/tool_backend_helpers.read_selection).
      # Inference runs on the OpenCode Go subscription; the relay is pinned
      # explicitly because `base_url` cannot be dropped from the merge either.
      model = {
        default = "deepseek-v4.1-flash";
        provider = "opencode-go";
        base_url = "https://opencode.ai/zen/go/v1";
      };

      # OpenCode Go is the primary now and only OpenRouter is kept alongside
      # it, so the chain loses its old opencode-go rung. There is also no
      # managed Tool Gateway left to fall back to: every tool category below
      # names a direct or keyless provider instead.
      fallback_providers = [
        {
          provider = "openrouter";
          model = "~deepseek/deepseek-flash-latest";
        }
      ];

      web = {
        backend = "firecrawl"; # keyless when explicitly selected
        use_gateway = false;
      };
      browser = {
        cloud_provider = "local";
        use_gateway = false;
      };

      tts = {
        provider = "edge";
        use_gateway = false;
      };
      stt = {
        provider = "local";
        use_gateway = false;
      };

      image_gen = {
        provider = "openrouter";
        # model = "google/gemini-nano-banana-3";
        model = "openai/gpt-image-2.6-flare";
        use_gateway = false;
      };
      video_gen = {
        provider = "openrouter";
        model = "bytedance/seedance-2.5-flash";
        use_gateway = false;
      };

      plugins.enabled = [ "herdr-agent-state" ];

      # Upstream module defaults workingDirectory to $HOME and writes it into
      # config.yaml as terminal.cwd, which pins interactive CLI/TUI sessions
      # to $HOME even when launched from a project directory ("cd is the
      # configuration" — see NousResearch/hermes-agent#19214, #86411).
      # "." is a placeholder: upstream resolves it per-backend and local
      # sessions fall back to os.getcwd().
      terminal.cwd = ".";
    };
  };
}
