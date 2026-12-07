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

cd ~/.dotfiles

# gedit
if [[ -x /usr/bin/gedit ]]; then
  dracula_xml=dracula.xml
  styles_dir=~/.local/share/gedit/styles
  if (($(gedit --version | grep -oP 'Version \K[0-9]+') >= 46)); then
    dracula_xml=dracula-46.xml
    styles_dir=~/.local/share/libgedit-gtksourceview-300/styles
  fi
  mkdir -p $styles_dir
  cp -f themes/dracula/$dracula_xml $styles_dir/dracula.xml
  dconf write /org/gnome/gedit/preferences/editor/scheme "'dracula'"
  dconf write /org/gnome/gedit/preferences/editor/style-scheme-for-dark-theme-variant "'dracula'"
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

# Ptyxis: install a custom palette
if hash ptyxis dconf >/dev/null 2>&1; then
  mkdir -p ~/.local/share/org.gnome.Ptyxis/palettes
  cp -f ~/.config/theme/ptyxis.palette ~/.local/share/org.gnome.Ptyxis/palettes/dracula-dark.palette
  uuid=$(dconf read /org/gnome/Ptyxis/default-profile-uuid | tr -d "'")
  if [[ -n "$uuid" ]]; then
    dconf write "/org/gnome/Ptyxis/Profiles/$uuid/palette" "'dracula-dark'"
  fi
fi
