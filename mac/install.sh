#!/usr/bin/env bash
# Installs or updates a Mac app directly from its vendor.
# Usage: install.sh [--user|--system] APP...
set -e -u -o pipefail

install_chrome() {
  local app
  app=$(app_path "Google Chrome.app")
  if [[ -d "$app" ]]; then
    echo "$app is installed; it updates itself (Google Updater)"
    return
  fi
  fetch https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg "Google Chrome.app"
  verify_and_move "Google Chrome.app" EQHXZ8M8AV "$app"  # Google LLC
}

install_ghostty() {
  local app url ver
  app=$(app_path Ghostty.app)
  # Its updater's feed: the last release is newest
  url=$(curl -fsSL https://release.files.ghostty.org/appcast.xml |
    grep -o 'https://release\.files\.ghostty\.org/[0-9.]*/Ghostty\.dmg' | tail -n 1)
  ver=${url%/*}
  ver=${ver##*/}
  up_to_date "$app" "$ver" && return
  not_running ghostty Ghostty
  fetch "$url" Ghostty.app
  verify_and_move Ghostty.app 24VZTF6M5V "$app"  # Mitchell Hashimoto
  link_cli "$app" ghostty
}

install_iterm2() {
  local app url ver
  app=$(app_path iTerm.app)
  # Settings from mac/com.googlecode.iterm2.plist, read at startup (only
  # non-default ones), never saved back: changes in iTerm2 last until it quits
  echo "Settings: $HERE/com.googlecode.iterm2.plist"
  defaults write com.googlecode.iterm2 PrefsCustomFolder -string "$HERE"
  defaults write com.googlecode.iterm2 LoadPrefsFromCustomFolder -bool true
  defaults write com.googlecode.iterm2 NoSyncNeverRemindPrefsChangesLostForFile -bool true
  defaults write com.googlecode.iterm2 NoSyncNeverRemindPrefsChangesLostForFile_selection -int 1  # never
  # .../stable/latest redirects to .../stable/iTerm2-3_7_9.zip
  url=$(redirect https://iterm2.com/downloads/stable/latest)
  ver=${url##*/iTerm2-}
  ver=${ver%.zip}
  ver=${ver//_/.}
  up_to_date "$app" "$ver" && return
  not_running iTerm2 iTerm2
  fetch "$url" iTerm.app
  verify_and_move iTerm.app H7V7XYVQ7D "$app"  # George Nachman
}

install_karabiner() {
  local app=/Applications/Karabiner-Elements.app tag
  # A .pkg: installs as root to /Applications and /Library (a driver,
  # daemons), whatever --user or --system says
  tag=$(redirect https://github.com/pqrs-org/Karabiner-Elements/releases/latest)
  tag=${tag##*/}  # vVERSION
  up_to_date "$app" "${tag#v}" && return
  fetch "https://github.com/pqrs-org/Karabiner-Elements/releases/download/$tag/Karabiner-Elements-${tag#v}.dmg" Karabiner-Elements.pkg
  verify_and_install_pkg Karabiner-Elements.pkg G43BCU2T37  # Fumihiko Takayama
  # The first time, it walks through allowing its driver and Input Monitoring
  echo "Opening $app"
  open "$app"
}

install_linearmouse() {
  local app tag
  app=$(app_path LinearMouse.app)
  tag=$(redirect https://github.com/linearmouse/linearmouse/releases/latest)
  tag=${tag##*/}  # vVERSION
  up_to_date "$app" "${tag#v}" && return
  not_running LinearMouse LinearMouse
  fetch "https://github.com/linearmouse/linearmouse/releases/download/$tag/LinearMouse.dmg" LinearMouse.app
  verify_and_move LinearMouse.app C5686NKYJ7 "$app"  # Jiahao Lu
}

install_tart() {
  local app ver
  app=$(app_path tart.app)
  ver=$(redirect https://github.com/cirruslabs/tart/releases/latest)
  ver=${ver##*/}
  up_to_date "$app" "$ver" && return
  fetch "https://github.com/cirruslabs/tart/releases/download/$ver/tart.tar.gz" tart.app
  verify_and_move tart.app 9M2P8L4D89 "$app"  # Cirrus Labs
  link_cli "$app" tart  # runs only from the app
}

install_utm() {
  local app tag ver
  app=$(app_path UTM.app)
  tag=$(redirect https://github.com/utmapp/UTM/releases/latest)
  tag=${tag##*/}  # vVERSION[-BUILD]
  ver=${tag#v}
  ver=${ver%%-*}
  up_to_date "$app" "$ver" && return
  not_running UTM UTM
  fetch "https://github.com/utmapp/UTM/releases/download/$tag/UTM.dmg" UTM.app
  verify_and_move UTM.app WDNLXAD4W8 "$app"  # Turing Software
  link_cli "$app" utmctl
}

# Helpers {{{

# app_path BUNDLE: where it goes: --user ~/Applications, --system /Applications
# (as an admin user), else where it is, else /Applications if writable, else
# ~/Applications
app_path() {
  case "$WHERE" in
    --user) echo ~/Applications/"$1" ;;
    --system) echo /Applications/"$1" ;;
    *)
      if [[ -d ~/Applications/$1 ]]; then
        echo ~/Applications/"$1"
      elif [[ -d /Applications/$1 || -w /Applications ]]; then
        echo /Applications/"$1"
      else
        echo ~/Applications/"$1"
      fi
      ;;
  esac
}

# up_to_date APP VER: true, saying so, if APP is VER
up_to_date() {
  local cur
  cur=$(defaults read "$1/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
  echo "Latest: $2, installed: ${cur:-none} ($1)"
  [[ -n "$2" && "$cur" == "$2" ]] || return 1
  echo "Up to date"
}

# not_running PROCESS NAME: exits if it is
not_running() {
  if pgrep -xq "$1"; then
    echo "Quit $2 first (for a terminal: run this from another one)" >&2
    exit 1
  fi
}

# redirect URL: the URL it redirects to
redirect() {
  curl -fsSLI -o /dev/null -w '%{url_effective}' "$1"
}

# fetch URL BUNDLE: downloads a .dmg, .zip or .tar.gz to $TMP/BUNDLE
# --norsrc: without resource forks, Finder info or xattrs (unsigned "detritus"
# that codesign --strict rejects, e.g. in Chrome's dmg)
fetch() {
  echo "Downloading $1"
  curl -fL --progress-bar -o "$TMP/download" "$1"
  echo "Extracting $2"
  case "$1" in
    *.dmg)
      hdiutil attach -quiet -nobrowse -readonly -mountpoint "$TMP/mnt" "$TMP/download"
      ditto --norsrc "$TMP/mnt/$2" "$TMP/$2"
      hdiutil detach -quiet "$TMP/mnt"
      ;;
    *.zip) ditto --norsrc -x -k "$TMP/download" "$TMP" ;;
    *.tar.gz) tar -xzf "$TMP/download" -C "$TMP" "$2" ;;
  esac
}

# verify_and_move BUNDLE TEAM APP: $TMP/BUNDLE to APP, if signed and notarized
verify_and_move() {
  echo "Checking it's signed by team $2 and notarized"
  codesign --verify --deep --strict \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$2\"" "$TMP/$1"
  spctl --assess --type execute "$TMP/$1"
  local sudo=
  if [[ -e "$3" && -n "$(find "$3" ! -user "$(id -u)" -print -quit)" ]]; then
    echo "$3 has files you don't own: replacing it with sudo"
    sudo=sudo
  fi
  echo "Installing to $3"
  mkdir -p "$(dirname "$3")"
  $sudo rm -rf "$3"
  $sudo mv "$TMP/$1" "$3"
  # Register it now so Spotlight, Launchpad and the Apps list see it
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$3"
  mdimport "$3"
  echo "Installed $3 $(defaults read "$3/Contents/Info" CFBundleShortVersionString)"
}

# verify_and_install_pkg PKG TEAM: installs $TMP/PKG, if signed and notarized
verify_and_install_pkg() {
  local sig
  echo "Checking it's signed by team $2 and notarized"
  sig=$(pkgutil --check-signature "$TMP/$1")
  if [[ "$sig" != *"Developer ID Installer: "*"($2)"* ]]; then
    echo "$1: not signed by team $2" >&2
    exit 1
  fi
  spctl --assess --type install "$TMP/$1"
  echo "Installing $1 (sudo)"
  sudo installer -pkg "$TMP/$1" -target /
}

# link_cli APP NAME: ~/.local/bin/NAME to APP's Contents/MacOS/NAME
link_cli() {
  echo "Linking ~/.local/bin/$2"
  mkdir -p ~/.local/bin
  ln -sfn "$1/Contents/MacOS/$2" ~/.local/bin/"$2"
}

# the header's Usage: lines, and the apps
usage() {
  {
    sed -n '/^# Usage:/,/^[^#]/s/^# \{0,1\}//p' "$0"
    echo "Apps: $(declare -F | sed -n 's/^declare -f install_//p' | tr '\n' ' ')"
  } >&2
  exit 2
}

# }}}

HERE=$(cd "$(dirname "$0")" && pwd)
WHERE=
if [[ "${1:-}" == --user || "${1:-}" == --system ]]; then
  WHERE=$1
  shift
fi
[[ $# -ge 1 ]] || usage
for app; do
  declare -F "install_$app" >/dev/null || usage
done

TMP=$(mktemp -d)
trap 'hdiutil detach -quiet "$TMP/mnt" 2>/dev/null || true; rm -rf "$TMP"' EXIT
trap 'exit 1' INT TERM  # cleans up too
for app; do
  echo "== $app"
  "install_$app"
done
