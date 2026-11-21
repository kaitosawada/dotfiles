{
  pkgs,
  config,
  lib,
  system,
  inputs,
  ...
}:
let
  dsh = inputs.llm-agents.packages.${system}.dsh;

  # OpenCode Go subscription key, managed by `make edit-secrets`.
  opencodeKeyFile = config.sops.secrets."opencode-go-api-key".path;

  # Expose the Web UI on the NetBird address, like the em680 service.
  # dsh rejects wildcard binds, so resolve the address first. The token URL
  # is written to ~/Library/Logs/dsh-web.log.
  dshWebPort = 8787;

  dshWebScript = pkgs.writeShellScript "dsh-web-netbird" ''
    set -eu

    if [ -r ${lib.escapeShellArg opencodeKeyFile} ]; then
      OPENCODE_GO_API_KEY=$(cat ${lib.escapeShellArg opencodeKeyFile})
      export OPENCODE_GO_API_KEY
    fi

    ip=""
    i=0
    while [ "$i" -lt 60 ] && [ -z "$ip" ]; do
      if [ -x /usr/local/bin/netbird ]; then
        ip=$(/usr/local/bin/netbird status 2>/dev/null | awk '/^NetBird IP:/{print $3}' | cut -d/ -f1) || true
      fi
      if [ -z "$ip" ]; then
        ip=$(ifconfig 2>/dev/null | awk '/inet 100\./ { print $2; exit }') || true
      fi
      if [ -z "$ip" ]; then
        sleep 2
      fi
      i=$((i + 1))
    done

    if [ -z "$ip" ]; then
      echo "dsh-web: NetBird address not found (is NetBird connected?)" >&2
      exit 1
    fi

    exec ${lib.getExe dsh} web \
      --host "$ip" \
      --port ${toString dshWebPort} \
      --no-open \
      --public-url "http://$ip:${toString dshWebPort}" \
      --trusted-host "$ip:${toString dshWebPort}"
  '';

  # Same provider/model as machine-settings' em680 service. The opencode-go
  # route comes from pi-ai's catalog, so only the credential reference is
  # declared here.
  webProfilePatch = ''
    # Written by programs/dsh.nix on every switch: edit this file, not the UI.
    - id: llm-pi-ai
      name: "@deepseek-ai/dsh-llm-pi-ai"
      config:
        providers:
          opencode-go:
            apiKeyEnv: OPENCODE_GO_API_KEY
    - id: agent-default-model
      name: "@deepseek-ai/dsh-agent-default-model"
      config:
        provider: opencode-go
        model: deepseek-v4.1-flash
  '';
in
{
  sops.secrets."opencode-go-api-key" = {
    sopsFile = ../secrets/home.yaml;
  };

  home.packages = [
    (pkgs.writeShellScriptBin "dsh" ''
      export EDITOR="nvim-minimal"
      export VISUAL="nvim-minimal"

      if [ -z "''${OPENCODE_GO_API_KEY:-}" ] && [ -r ${lib.escapeShellArg opencodeKeyFile} ]; then
        OPENCODE_GO_API_KEY=$(cat ${lib.escapeShellArg opencodeKeyFile})
        export OPENCODE_GO_API_KEY
      fi

      exec ${lib.getExe dsh} "$@"
    '')
  ];

  # Rewrite the web profile's user layer on every switch, like the em680
  # service: the Nix file is the source of truth, so provider/model changes
  # made in the Web UI are reverted here.
  home.activation.dshWriteWebProfile =
    lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ]
      ''
        profile="$HOME/.dsh/profiles/web"
        run mkdir -p "$profile"
        run install -m 0644 ${pkgs.writeText "dsh-web-cordis.patch.yml" webProfilePatch} "$profile/cordis.patch.yml"
      '';

  # NetBird 越しに使う常駐 Web UI。URL（token 付き）は:
  #   tail -f ~/Library/Logs/dsh-web.log
  launchd.agents.dsh-web = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    config = {
      ProgramArguments = [ "${dshWebScript}" ];
      RunAtLoad = true;
      KeepAlive = true;
      WorkingDirectory = config.home.homeDirectory;
      ThrottleInterval = 10;
      EnvironmentVariables = {
        DSH_HOME = "${config.home.homeDirectory}/.dsh";
        HOME = config.home.homeDirectory;
        PATH = "${config.home.homeDirectory}/.nix-profile/bin:/etc/profiles/per-user/${config.home.username}/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
      };
      StandardOutPath = "${config.home.homeDirectory}/Library/Logs/dsh-web.log";
      StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/dsh-web.log";
    };
  };
}
