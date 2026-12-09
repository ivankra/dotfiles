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

# gedit
if [[ -x /usr/bin/gedit ]]; then
  styles_dir=~/.local/share/gedit/styles
  if (($(gedit --version | grep -oP 'Version \K[0-9]+') >= 46)); then
    styles_dir=~/.local/share/libgedit-gtksourceview-300/styles
  fi
  mkdir -p $styles_dir
  cp -f ~/.config/theme/gedit.xml $styles_dir/gruvbox-dark-hard.xml
  dconf write /org/gnome/gedit/preferences/editor/scheme "'gruvbox-dark-hard'"
  dconf write /org/gnome/gedit/preferences/editor/style-scheme-for-dark-theme-variant "'gruvbox-dark-hard'"
  dconf write /org/gnome/gedit/preferences/ui/theme-variant "'dark'"
fi

# gnome-terminal
~/.dotfiles/themes/gnome-terminal.sh ~/.config/theme/gnome-terminal.dconf

# Guake
if hash guake dconf >/dev/null 2>&1; then
  for path in /org/guake/ /apps/guake/; do
    dconf load "$path" <~/.config/theme/guake.dconf
  done
fi

# Ptyxis: custom palette (built-in 'Gruvbox' is medium contrast)
~/.dotfiles/themes/ptyxis.sh gruvbox-dark-hard ~/.config/theme/ptyxis.palette
