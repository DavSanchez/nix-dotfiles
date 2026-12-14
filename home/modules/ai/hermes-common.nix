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
  # This is upstream PR #150967 verbatim; delete the override once it lands.
  dropEmptyCloneProbeDir =
    fetchPnpmDeps: fetchArgs:
    (fetchPnpmDeps fetchArgs).overrideAttrs (prev: {
      preFixup = (prev.preFixup or "") + ''
        rmdir "$storePath/v11/links" 2>/dev/null || true
      '';
    });

  hermesAgent = basePackage.override (prev: {
    # The package callPackage's nix/lib.nix itself, and that file declares
    # fetchPnpmDeps, so replace exactly that one argument. The guard leaves every
    # other callPackage in the package alone, and if upstream stops declaring
    # fetchPnpmDeps this becomes a no-op — the build then fails with the hash
    # mismatch rather than something cryptic.
    callPackage =
      path: args:
      prev.callPackage path (
        args
        // lib.optionalAttrs ((lib.functionArgs (import path)) ? fetchPnpmDeps) {
          fetchPnpmDeps = dropEmptyCloneProbeDir upstreamPkgs.fetchPnpmDeps;
        }
      );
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

  # Config only — the service itself is enabled by hermes-server.nix (solio).
  services.hermes-agent = {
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
      # "." is a placeholder: the gateway resolves it per-backend and local
      # sessions fall back to os.getcwd(). Revisit if the solio gateway
      # daemon's Telegram sessions start in a wrong directory.
      terminal.cwd = ".";
    };
  };
}
