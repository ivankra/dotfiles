#!/usr/bin/env bash
# macOS part of ~/.dotfiles/setup.sh, which sources this file and so its
# helpers (setup_ln...) and options apply here. Run directly, it runs that.

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  exec ~/.dotfiles/setup.sh "$@"
fi

# Terminal.app: disable per-window shell sessions (history, state).
# zsh: zshenv. bash: /etc/bashrc_Apple_Terminal checks this file before ~/.bashrc.
touch ~/.bash_sessions_disable
if [[ -d ~/.bash_sessions ]]; then
  rm -rf ~/.bash_sessions
  echo "Removed ~/.bash_sessions"
fi

# LinearMouse reads the first that exists: Application Support, then the
# older ~/.config. It saves to the link's target, so a link stays a link.
setup_ln mac/linearmouse.json ~/"Library/Application Support/linearmouse/linearmouse.json"
setup_ln mac/linearmouse.json ~/.config/linearmouse/linearmouse.json

# Karabiner watches the dir, so link it, not the file
setup_ln mac/karabiner ~/.config/karabiner

# Last: it restarts the Dock
~/.dotfiles/mac/defaults.sh
