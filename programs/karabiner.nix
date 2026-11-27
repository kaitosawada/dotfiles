{ pkgs, lib, ... }:

let
  src = ../karabiner/karabiner.json;
in
{
  # home.file だと nix store への読み取り専用 symlink になり、
  # Karabiner-Elements から設定を保存できないので activation でコピーする
  home.activation.karabinerJson = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    after = [ "writeBoundary" ];
    before = [ ];
    data = ''
      configDir="$HOME/.config/karabiner"
      target="$configDir/karabiner.json"
      mkdir -p "$configDir"
      if [ -L "$target" ]; then
        rm "$target"
      fi
      if [ ! -e "$target" ]; then
        cp "${src}" "$target"
        chmod 0644 "$target"
        echo "Copied karabiner.json from dotfiles"
      elif ! cmp -s "${src}" "$target"; then
        echo "warning: ~/.config/karabiner/karabiner.json differs from dotfiles; keeping the local file" >&2
      fi
    '';
  };
}
