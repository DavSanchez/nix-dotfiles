{
  inputs,
  config,
  lib,
  pkgs,
  ...
}:
let
  # Upstream's nix/pnpm-deps-hash is generated for x86_64-linux only — the
  # "pnpm deps hash" job in .github/workflows/nix.yml runs on ubuntu-2404 and
  # nothing validates the hash on darwin. A pnpm store is not
  # platform-independent (the lockfile resolves platform-specific optional
  # deps), so on aarch64-darwin `hermes-agent-pnpm-deps` fails its fixed-output
  # check and everything that links it — the TUI, webapp and desktop frontends,
  # then the whole home profile — cannot build.
  #
  # This is not upstream staleness, which is why a newer release does not fix
  # it: v1.0.1's tag hash is green in upstream's own linux CI (rev 1432f26,
  # "specified: sha256-K63XPu…, got: sha256-JjhpuD…"), and v1.0.3 ships a hash
  # that is fresh with respect to its lockfile yet still mismatches here.
  #
  # Every value below is the *aarch64-darwin* output of that rev's lockfile,
  # measured by building the FOD; on linux the same table would be wrong. Keyed
  # by upstream rev so a rev that is not listed is a no-op, and evaluation warns
  # to add it — use the "got:" hash from the failure. Hermes is imported only by
  # the darwin home configs (sierpe, solio), so keying by rev alone is sound;
  # add a `${system}` component to the lookup before importing this module on a
  # Linux host.
  pnpmHashFixes = {
    "2e0157dd930767521e3f9ed1a7f61a7b59a0576d" = "sha256-1vjeGjq9WRgVFvdCnkXhMfb5apuwP9tTDPlswMxtF+w="; # v1.0.0
    "1432f26bd6df5474ce36fb3c77acf4555de283c7" = "sha256-JjhpuDOffY/o5e2OHZ+xDc+7iraatFwXgu2VTdT/rFw="; # v1.0.1
    "0d1146454c1f98757ec420f14ab480c29dc8367e" = "sha256-3SikeidJH6lIOpni6QpL/5zg8ttYnU5B/nB/uqzjb4Y="; # v1.0.3
  };
  hermesRev = inputs.hermes-agent.rev or null;
  # The hash the tag itself pins, read straight off the input.
  upstreamPnpmHash = lib.strings.trim (
    builtins.readFile (inputs.hermes-agent + "/nix/pnpm-deps-hash")
  );
  fixedPnpmHash = if hermesRev == null then null else pnpmHashFixes.${hermesRev} or null;
  basePackage = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default;

  # The package reads the hash with `lib.fileContents ./pnpm-deps-hash`
  # (nix/lib.nix), so swap only that lookup's result and leave every other file
  # read alone. Based on the input's own nixpkgs lib so the package keeps the
  # version it was written against.
  patchedPackage =
    hash:
    basePackage.override (prev: {
      lib = patchedLib hash;
      # hermes-agent.nix callPackage's nix/lib.nix itself, which would otherwise
      # pick up nixpkgs' unmodified `lib` for the hash lookup.
      callPackage = path: args: prev.callPackage path (args // { lib = patchedLib hash; });
    });
  patchedLib =
    hash:
    inputs.hermes-agent.inputs.nixpkgs.lib.extend (
      _final: prev: {
        fileContents =
          path:
          if builtins.match ".*/pnpm-deps-hash" (toString path) != null then
            hash + "\n"
          else
            prev.fileContents path;
      }
    );

  hermesAgent =
    if fixedPnpmHash == null then
      lib.warnIf (hermesRev != null)
        "hermes-agent ${toString hermesRev} has no aarch64-darwin pnpm-deps hash override (see pnpmHashFixes in home/modules/ai/hermes-common.nix). Upstream's nix/pnpm-deps-hash is generated on x86_64-linux, so a darwin build of a newly pinned rev is expected to fail its fixed-output check: add this rev with the reported 'got' hash. If it builds, upstream started validating darwin — delete that entry."
        basePackage
    else if fixedPnpmHash == upstreamPnpmHash then
      throw ''
        hermes-agent ${toString hermesRev} now pins the same nix/pnpm-deps-hash this
        module injects (${fixedPnpmHash}), so the override is a no-op. Delete the
        pnpmHashFixes block in home/modules/ai/hermes-common.nix.''
    else
      patchedPackage fixedPnpmHash;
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
