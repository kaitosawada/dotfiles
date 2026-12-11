{
  config,
  lib,
  pkgs,
  system,
  inputs,
  ...
}:
let
  agentsMd = ''
    # Git 運用

    - 基本的に `develop` ブランチへ直接コミットする。作業ブランチを切るのは、ユーザーが明示的に指示した場合のみにする。
    - `develop` が存在しないリポジトリでは、そのリポジトリの既定ブランチに従う。
    - 実装が終わったら、実装範囲の変更を必ずコミットする。未コミットのまま作業を終えない。
    - コミットには実装範囲の変更だけを含め、無関係な変更や整形だけの差分を混ぜない。
    - コミット前に、そのリポジトリの AGENTS.md / CLAUDE.md に書かれた build・lint・format を実行する。
    - コミットメッセージは、そのリポジトリの既存のスタイルに合わせる。
  '';

  tuiConfig = builtins.toJSON {
    "$schema" = "https://opencode.ai/tui.json";
    keybinds = {
      editor_open = "ctrl+g";
      messages_first = "home";
    };
    theme = "system";
  };

  opencodeConfig = builtins.toJSON {
    "$schema" = "https://opencode.ai/config.json";
    model = "opencode-go/deepseek-v4.1-flash";
    update = "disable";
    share = "manual";
    websearch = {
      provider = "exa";
    };
    agents = {
      docs = {
        description = "Writes and edits documentation: README, design docs, guides, and comments. Use this agent whenever the work is documentation rather than implementation.";
        mode = "all";
        model = "opencode-go/gemini-3.8-flash";
      };

    };
    compaction = {
      auto = true;
    };
    mcp = {
      servers = {
        cloudflare = {
          type = "remote";
          url = "https://mcp.cloudflare.com/mcp";
        };
        sentry = {
          type = "remote";
          url = "https://mcp.sentry.dev/mcp";
        };
        # notion = {
        #   type = "remote";
        #   url = "https://mcp.notion.com/mcp";
        # };
        # google-drive = {
        #   type = "remote";
        #   url = "https://drivemcp.googleapis.com/mcp/v1";
        # };
      };
    };
    permissions = [
      {
        action = "edit";
        resource = "/nix/store/**";
        effect = "deny";
      }
      {
        action = "external_directory";
        resource = "/nix/store/**";
        effect = "allow";
      }
      {
        action = "external_directory";
        resource = "/private/tmp/**";
        effect = "allow";
      }
      {
        action = "external_directory";
        resource = "/tmp/**";
        effect = "allow";
      }
      {
        action = "external_directory";
        resource = "/var/folders/**";
        effect = "allow";
      }
      {
        action = "question";
        resource = "*";
        effect = "allow";
      }
      {
        action = "webfetch";
        resource = "*";
        effect = "allow";
      }
      {
        action = "websearch";
        resource = "*";
        effect = "allow";
      }
    ];
    watcher = {
      ignore = [
        "node_modules/**"
        "dist/**"
        ".git/**"
        "target/**"
        "result/**"
        "*.tmp"
      ];
    };
  };
  # llm-agents の hashes.json はまだ 2.5.0 のため、upstream が追従するまで
  # 同じ形式で 2.5.1 のバージョンとハッシュを上書きする。
  opencode2Platforms = {
    aarch64-darwin = "darwin-arm64";
    aarch64-linux = "linux-arm64";
    x86_64-linux = "linux-x64";
  };
  opencode2Version = "2.5.1";
  opencode2Hashes = {
    aarch64-darwin = "sha256-/sa675IrN84Ob5uLwB+hWnRQkaxMp4DS7d4ZFzBw6kc=";
    aarch64-linux = "sha256-ydQUJVOesl1VJw75erjqJCdfUz000usIznEB+0EgexQ=";
    x86_64-linux = "sha256-FhnSJyoUMbL+NASmMNkWs1iXmvJN6Qix7fAQSPhJ4wg=";
  };
  opencode2Platform = opencode2Platforms.${system};
  opencode2 = inputs.llm-agents.packages.${system}.opencode2.overrideAttrs (_: {
    version = opencode2Version;
    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/@opencode/cli-${opencode2Platform}/-/cli-${opencode2Platform}-${opencode2Version}.tgz";
      hash = opencode2Hashes.${system};
    };
  });
  exaKeyFile = config.sops.secrets."exa-api-key".path;
in
{
  sops.secrets."exa-api-key" = {
    sopsFile = ../secrets/home.yaml;
  };

  home.packages = [
    (pkgs.writeShellScriptBin "opencode2" ''
      export EDITOR="nvim-minimal"

      if [ -z "''${EXA_API_KEY:-}" ] && [ -r ${lib.escapeShellArg exaKeyFile} ]; then
        EXA_API_KEY=$(cat ${lib.escapeShellArg exaKeyFile})
        export EXA_API_KEY
      fi

      exec ${opencode2}/bin/opencode2 "$@"
    '')
  ];

  xdg.configFile."opencode/AGENTS.md".text = agentsMd;

  xdg.configFile."opencode/tui.json".text = tuiConfig;

  xdg.configFile."opencode/opencode.jsonc".text = opencodeConfig;
}
