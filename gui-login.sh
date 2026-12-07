#!/usr/bin/env bash
# GUI setup that can go stale between logins, e.g. launchers updates.
# On the first ever GUI login after setup.sh, also runs whole gui-setup.sh.
#
# setup.sh installs ~/.config/autostart/dotfiles-gui-login.desktop to run this
# on each login. For users with no GUI session yet (missing ~/.config/dconf/user
# or similar), it also creates ~/.config/dotfiles-gui-setup-pending to trigger
# gui-setup.sh being run on first GUI login here.

set -u -o pipefail

if [[ "$OSTYPE" == darwin* || $UID == 0 ]]; then
  exit 0
fi

# Under autostart there's no terminal to print to
if ! [[ -t 2 ]]; then
  log="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/gui-login.log"
  mkdir -p "$(dirname "$log")"
  if [[ "$(stat -c %s "$log" 2>/dev/null || echo 0)" -gt 100000 ]]; then
    mv -f "$log" "$log.old"
  fi
  exec >>"$log" 2>&1
  echo "== $(date '+%F %T') ${XDG_CURRENT_DESKTOP:-?} ${XDG_SESSION_TYPE:-?}"
fi

# Run gui-setup.sh on first ever GUI login after setup.sh {{{

pending=~/.config/dotfiles-gui-setup-pending
if [[ -e $pending && -z ${GUI_LOGIN_FIRST_TIME_SETUP:-} ]]; then
  rm -f "$pending"
  echo "First GUI login: running gui-setup.sh"
  export GUI_LOGIN_FIRST_TIME_SETUP=1
  exec ~/.dotfiles/gui-setup.sh  # will run us (gui-login.sh) at the end
fi

# }}}
# nvim-qt launcher {{{

# Launch nvim-qt through the qvim wrapper. The user copy shadows the system one
nvim_qt_desktop="$HOME/.local/share/applications/nvim-qt.desktop"
nvim_qt_system=
for dir in /usr/local/share/applications /usr/share/applications; do
  if [[ -f "$dir/nvim-qt.desktop" ]]; then
    nvim_qt_system="$dir/nvim-qt.desktop"
    break
  fi
done
if [[ -n "$nvim_qt_system" ]]; then
  mkdir -p "$(dirname "$nvim_qt_desktop")"
  tmp=$(mktemp)
  sed -e "s|^Exec=nvim-qt\\b|Exec=$HOME/.dotfiles/bin/qvim|" <"$nvim_qt_system" >"$tmp"
  if ! cmp -s "$tmp" "$nvim_qt_desktop"; then
    cat "$tmp" >"$nvim_qt_desktop"
    echo "Generated $nvim_qt_desktop"
  fi
  rm -f "$tmp"
elif grep -qs '/\.dotfiles/bin/qvim' "$nvim_qt_desktop"; then
  # nvim-qt got uninstalled, don't leave a launcher for it behind
  rm -f "$nvim_qt_desktop"
  echo "Removed $nvim_qt_desktop"
fi

# }}}
# IntelliJ launcher {{{

# IntelliJ only draws its integrated title bar on X11 when it thinks it's
# running under GNOME, which X-Cinnamon isn't. Toolbox names its launchers
# jetbrains-idea-<uuid>.desktop and rewrites them on every update, so find them
# by the binary they run
idea_env=
if [[ "${XDG_CURRENT_DESKTOP:-}" == X-* || -x /usr/bin/cinnamon-session ]]; then
  idea_env='env XDG_CURRENT_DESKTOP=GNOME '
fi
for idea_desktop in ~/.local/share/applications/*.desktop ~/Desktop/*.desktop; do
  if grep -qs '^Exec.*=.*intellij-idea/bin/idea' "$idea_desktop"; then
    tmp=$(mktemp)  # avoid spurious sedXXXXXX files on desktop from sed -i
    # Exec[en_US]= and the like too. The first "=" on the line ends the key.
    # Drop whatever an earlier run prepended (incl. the old xdg-gnome-desktop
    # wrapper), then prepend idea_env, if any
    sed -e '/^Exec\(\[[^]]*\]\)\?=.*intellij-idea\/bin\/idea/ {
      s|="[^"]*/xdg-gnome-desktop" |=|
      s|=env XDG_CURRENT_DESKTOP=GNOME |=|
      s|=|='"$idea_env"'|
    }' <"$idea_desktop" >"$tmp"
    if ! cmp -s "$tmp" "$idea_desktop"; then
      cat "$tmp" >"$idea_desktop"
      echo "Patched $idea_desktop"
    fi
    rm -f "$tmp"
  fi
done

# }}}
# Run ~/.local/dotfiles/gui-login.sh {{{

if [[ -x ~/.local/dotfiles/gui-login.sh ]]; then
  ~/.local/dotfiles/gui-login.sh
fi

# }}}

# vim: fdm=marker
