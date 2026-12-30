{ pkgs, lib, ... }:
{
  home.packages = with pkgs; [
    bfg-repo-cleaner
    git-quick-stats
    git-crypt
    tangled-cli
  ];

  programs = {
    git = {
      enable = true;

      # Move to localconf? Currently specifying on separate files
      # signing = {
      #   key = "...";
      #   signByDefault = true;
      # };

      includes = [ { path = "~/.config/git/localconf"; } ];

      ignores = [
        ".vscode/"
        "**/*.davs*/" # Put not-to-commit stuff in this directory
        "*.local"
        # direnv
        ".envrc"
        ".direnv/"
      ]
      ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
        ".DS_Store"
      ];

      settings = {
        user = {
          name = "David Sánchez";
          email = "davidslt+git@pm.me";
        };

        alias = {
          pushall = "!git remote | xargs -L1 git push --all";
          graph = "log --decorate --oneline --graph";
          add-nowhitespace = "!git diff -U0 -w --no-color | git apply --cached --ignore-whitespace --unidiff-zero -";
        };

        init.defaultBranch = "master";
        branch.sort = "-committerdate";
        merge.conflictStyle = "zdiff3";

        pull = {
          ff = "only";
          rebase = true;
        };

        diff.sopsdiffer.textconv = "sops decrypt"; # `sopsdiffer` is an arbitrary name. See <https://github.com/getsops/sops#48showing-diffs-in-cleartext-in-git>

      };
    };

    gh = {
      enable = true;
      gitCredentialHelper.enable = true;
      settings = {
        git_protocol = "ssh";
      };
      extensions = with pkgs; [
        gh-dash
        gh-stack
      ];
    };

    gitui.enable = false;

    # Git-compatible DVCS that is both simple and powerful
    jujutsu = {
      enable = true;
      settings = {
        user = {
          email = "davidslt+jj@pm.me";
          name = "David Sánchez";
        };
      };
    };
    jjui.enable = true;

    # diffs

    delta = {
      enable = true;
      enableGitIntegration = true;
      options = {
        navigate = true;
      };
    };

    difftastic = {
      enable = true;
    };

    git-cliff = {
      enable = true;
    };
  };
}
