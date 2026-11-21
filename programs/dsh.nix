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
  home.activation.dshWriteWebProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    profile="$HOME/.dsh/profiles/web"
    run mkdir -p "$profile"
    run install -m 0644 ${pkgs.writeText "dsh-web-cordis.patch.yml" webProfilePatch} "$profile/cordis.patch.yml"
  '';
}
