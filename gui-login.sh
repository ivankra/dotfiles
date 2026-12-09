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
# Default terminal {{{

# Once per login, as the VM's 3D acceleration can come and go: bin/terminal
# only reuses the pick
~/.dotfiles/bin/terminal --install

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
# VM host's shared folders {{{

# ~/Downloads -> the host's Downloads folder (if missing, first shared folder).
# If ~/Downloads has files in it, ~/share is used instead.
# ~/Documents, etc -> the host's folder of that name.
# Folders: in vm-share's views of the shares
media="/run/media/$USER"
folders=()
for d in "$media"/{vz,hgfs}/*/ "$media"/{virtiofs,9p}/*/; do
  d=${d%/}
  # In a mounted view, not an empty mountpoint left behind
  if [[ -d "$d" && "$(findmnt -n -o TARGET -T "$d")" == "$media"/* ]]; then
    folders+=("$d")
  fi
done

# The shared folder by that name, any case
shared() {
  local d b
  for d in "${folders[@]}"; do
    b=${d##*/}
    if [[ "${b,,}" == "${1,,}" ]]; then
      echo "$d"
      return
    fi
  done
}

# link <path> <dir>: path -> dir, over a symlink or an empty directory, never
# one with files in it; fails then. Without dir: removes a symlink of ours
# (into $media) or a broken one, then makes it an empty directory again
link() {
  local lnk=$1 dir=$2
  if [[ -z "$dir" ]]; then
    if [[ -L "$lnk" && ( ! -e "$lnk" || "$(readlink "$lnk")" == "$media"/* ) ]]; then
      rm -f "$lnk" && echo "Removed $lnk"
      [[ "${lnk##*/}" == share ]] || mkdir "$lnk"
    fi
  elif [[ "$(readlink "$lnk")" != "$dir" ]]; then
    if [[ -L "$lnk" ]] || rmdir "$lnk" 2>/dev/null || ! [[ -e "$lnk" ]]; then
      ln -sfn "$dir" "$lnk" && echo "Linked $lnk -> $dir"
    else
      return 1
    fi
  fi
}

main=$(shared Downloads)
main=${main:-${folders[0]:-}}
if [[ -n "$main" ]] && link ~/Downloads "$main"; then
  link ~/share ""  # no need
else
  [[ -n "$main" ]] || link ~/Downloads ""
  link ~/share "$main"
fi
for name in Documents Music Videos; do
  link "$HOME/$name" "$(shared "$name")"
done

bookmarks=~/.config/gtk-3.0/bookmarks
mkdir -p "${bookmarks%/*}"
: >>"$bookmarks"
for name in Downloads share Documents Music Videos; do
  lnk="$HOME/$name"
  # Its bookmark, in place of any by its path or label (older layouts')
  entry=""
  [[ -d "$lnk" ]] && entry="file://$lnk $name"
  awk -v entry="$entry" -v path="file://$lnk" -v name="$name" '
    $1 == path || (NF > 1 && $NF == name) {
      if (entry != "" && !done++) print entry
      next
    }
    { print }
    END { if (entry != "" && !done) print entry }' "$bookmarks" >"$bookmarks.new"
  cmp -s "$bookmarks" "$bookmarks.new" || cat "$bookmarks.new" >"$bookmarks"
  rm -f "$bookmarks.new"
done

echo en_US >~/.config/user-dirs.locale
if [[ -f ~/.config/user-dirs.dirs ]]; then
  sed -i -e 's|XDG_DOWNLOAD_DIR=.*|XDG_DOWNLOAD_DIR="$HOME/Downloads"|' ~/.config/user-dirs.dirs
  for var in MUSIC:Music VIDEOS:Videos PUBLICSHARE:share; do
    if [[ -d "$HOME/${var#*:}" ]]; then
      sed -i -e "s|XDG_${var%%:*}_DIR=.*|XDG_${var%%:*}_DIR=\"\$HOME/${var#*:}\"|" ~/.config/user-dirs.dirs
    fi
  done
fi

# }}}
# Disable Remmina's applet autostart {{{

# Disable, not delete: Remmina recreates it when missing
applet=~/.config/autostart/remmina-applet.desktop
if [[ -f "$applet" ]] && ! grep -qx 'Hidden=true' "$applet"; then
  echo 'Hidden=true' >>"$applet" && echo "Disabled $applet"
fi

# }}}
# Run ~/.local/dotfiles/gui-login.sh {{{

if [[ -x ~/.local/dotfiles/gui-login.sh ]]; then
  ~/.local/dotfiles/gui-login.sh
fi

# }}}

# vim: fdm=marker
