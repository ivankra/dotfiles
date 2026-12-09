#!/usr/bin/env bash
# Usage: ptyxis.sh <palette-id> [<palette-file>]
# Sets the default profile's palette (id = file name without .palette, e.g.
# 'dracula'), installing <palette-file> as it if given, and forces dark style.
# Creates the profile if Ptyxis hasn't been launched yet.
set -e -u -o pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: ${0##*/} <palette-id> [<palette-file>]" >&2
  exit 1
fi
palette=$1

if ! hash ptyxis dconf >/dev/null 2>&1; then
  exit 0
fi

if [[ $# -eq 2 ]]; then
  palettes_dir="${XDG_DATA_HOME:-$HOME/.local/share}/org.gnome.Ptyxis/palettes"
  mkdir -p "$palettes_dir"
  cp -f "$2" "$palettes_dir/$palette.palette"
fi

ptyxis=/org/gnome/Ptyxis
uuids=$(dconf read "$ptyxis/profile-uuids" | grep -o "'[^']*'" | tr -d "'" || true)
uuid=$(dconf read "$ptyxis/default-profile-uuid" | tr -d "'")

# As Ptyxis does: default profile, else first listed, else new (32 hex digits)
if [[ -z "$uuid" ]] || ! grep -qxF "$uuid" <<<"$uuids"; then
  uuid=$(head -n 1 <<<"$uuids")
fi
if [[ -z "$uuid" ]]; then
  uuid=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  dconf write "$ptyxis/profile-uuids" "['$uuid']"
  echo "Created Ptyxis profile $uuid"
fi
dconf write "$ptyxis/default-profile-uuid" "'$uuid'"
dconf write "$ptyxis/Profiles/$uuid/palette" "'$palette'"
# Else it follows the desktop's color-scheme and uses palettes' [Light] variant
dconf write "$ptyxis/interface-style" "'dark'"
