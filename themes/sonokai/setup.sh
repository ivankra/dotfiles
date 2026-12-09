#!/usr/bin/env bash
set -e -u -o pipefail

# Point ~/.config/theme at this theme
theme_dir=$(cd "$(dirname "$0")" && pwd -P)
if [[ -L ~/.config/theme || ! -e ~/.config/theme ]] && ! [[ ~/.config/theme -ef "$theme_dir" ]]; then
  mkdir -p ~/.config
  ln -sfnr "$theme_dir" ~/.config/theme
  echo "Linked: ~/.config/theme -> $theme_dir"
fi
# Drop nvim's and vim's sticky :colorscheme (nvim/lua/plugins/colorscheme.lua, vim/plugin/colorscheme.vim)
rm -f "${XDG_STATE_HOME:-$HOME/.local/state}"/{nvim,vim}/colorscheme

# gedit: missing

# gnome-terminal
~/.dotfiles/themes/gnome-terminal.sh ~/.config/theme/gnome-terminal.dconf

# Guake
if hash guake dconf >/dev/null 2>&1; then
  for path in /org/guake/ /apps/guake/; do
    dconf load "$path" <~/.config/theme/guake.dconf
  done
fi

# Ptyxis: custom palette (built-in 'Sonokai' swaps blue/orange)
~/.dotfiles/themes/ptyxis.sh sonokai-default ~/.config/theme/ptyxis.palette
