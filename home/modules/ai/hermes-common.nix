{
  inputs,
  config,
  pkgs,
  ...
}:
let
  # hermes-agent v1.0.0 pins a stale nix/pnpm-deps-hash: apps/desktop/package.json
  # changed in 47aa998ad9 (2026-12-05) after the hash was last regenerated, so
  # `hermes-agent-pnpm-deps` fails its fixed-output check ("specified:
  # sha256-3i6pd3…, got: sha256-1vjeGj…") and the desktop/TUI/web frontends
  # cannot build. The value below is what fetching v1.0.0's own lockfile
  # produces; upstream refreshed it only 34 commits after the tag, and that
  # revision's hash is stale again. Drop this block once a released tag ships a
  # hash that matches its lockfile.
  pnpmDepsHash = "sha256-1vjeGjq9WRgVFvdCnkXhMfb5apuwP9tTDPlswMxtF+w=";
  # The package reads the hash with `lib.fileContents ./pnpm-deps-hash`
  # (nix/lib.nix), so swap only that lookup's result and leave every other
  # file read alone. Based on the input's own nixpkgs lib so the package keeps
  # the version it was written against.
  lib' = inputs.hermes-agent.inputs.nixpkgs.lib.extend (
    _final: prev: {
      fileContents =
        path:
        if builtins.match ".*/pnpm-deps-hash" (toString path) != null then
          pnpmDepsHash + "\n"
        else
          prev.fileContents path;
    }
  );
  hermesAgent =
    inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override
      (prev: {
        lib = lib';
        # hermes-agent.nix callPackage's nix/lib.nix itself, which would otherwise
        # pick up nixpkgs' unmodified `lib` for the hash lookup.
        callPackage = path: args: prev.callPackage path (args // { lib = lib'; });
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
