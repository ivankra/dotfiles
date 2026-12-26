#!/bin/bash
# Manages users' ~/.dotfiles from the dotfiles package, see README.md.
# root_main (as root) picks the users, user_main (as each user) does the rest.
#
# Usage: dotfiles-update.sh [-f|--force] [--user <name>]
# Internal: --under-flock (root_main), --as-user <name> [--force] (user_main)

set -e -u -o pipefail
SELF="$(readlink -f "$0")"  # before cd: $0 may be relative
cd /        # adduser.local: the admin's cwd may be unreadable for users
umask 022   # adduser.local: same results as from the boot service

PKG_DIR=/usr/local/share/dotfiles
PKG_REPO=$PKG_DIR/dotfiles.git
MODULES_TAR=$PKG_DIR/modules.tar.gz
MODULES_DIR=/var/lib/dotfiles/modules
MANAGED_MSG="This repository is managed by /usr/local/libexec/dotfiles-update.sh script. Local changes will be lost. Delete this file to prevent automatic updates."

# git refuses repos owned by others (root's, for users) unless safe.directory
pkg_git() {
  git -c safe.directory="$PKG_REPO" "$@"
}

pkg_rev() {
  pkg_git -C "$PKG_REPO" rev-parse --verify -q 'refs/tags/dotfiles^{commit}'
}

# rm -rf that refuses / and mount points, and doesn't cross into other mounts
rm_rf() {
  rm -rf --preserve-root=all --one-file-system -- "$@"
}

# swap_in <new> <dst>: replace <dst> with <new>, atomically where supported
swap_in() {
  # -T: never move into the target directory
  if ! mv --exchange -T "$1" "$2" 2>/dev/null; then
    rm_rf "$2"
    mv -T "$1" "$2"
  fi
  rm_rf "$1" || true  # old <dst> after a swap; next run retries
}

# Root phase {{{

# eligible <user> <uid> <home> <shell>
eligible() {
  [[
    "$2" =~ ^[0-9]+$ &&                   # sane passwd entry
    ( "$1" == root || "$2" -ge 1000 ) &&  # root or regular users
    -d "$3" &&                            # not /nonexistent etc.
    "${4:-/bin/sh}" =~ /(bash|zsh|sh)$    # has a standard login shell
  ]]
}

# unpack_modules <force>: unpack the modules tarball, once per package
# revision. Shipped as files, dpkg would take a minute to install them.
unpack_modules() {
  local new="$MODULES_DIR.new" stamp="$MODULES_DIR/.dotfiles-rev"
  if [[ "$(cat "$stamp" 2>/dev/null)" == "$PKG_REV" ]] && ! (($1)); then
    return
  fi
  echo "Unpacking $MODULES_TAR to $MODULES_DIR"
  rm_rf "$new"
  mkdir -p "$new"
  tar -x -z -f "$MODULES_TAR" -C "$new" --no-same-owner
  local d
  for d in "$new"/*/.git; do  # shallow repos, just .git: check out
    [[ -d "$d" ]] || continue
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "${d%/.git}" reset -q --hard
  done
  echo "$PKG_REV" >"$new/.dotfiles-rev"
  chmod -R a-w "$new"  # static copies, read-only even for root
  swap_in "$new" "$MODULES_DIR"
}

root_main() {
  local force=0 only_user="" user uid home shell user_args=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -f|--force) force=1;;
      --user)
        if [[ $# -lt 2 || -z "$2" ]]; then
          echo "Error: --user requires a user name"; exit 1
        fi
        only_user="$2"; shift;;
      *) echo "Unknown parameter: $1"; exit 1;;
    esac
    shift
  done

  if [[ -n "$only_user" ]] && ! getent passwd "$only_user" >/dev/null; then
    echo "Error: no such user: $only_user"
    exit 1
  fi

  if ! PKG_REV="$(pkg_rev)"; then
    echo "Error: $PKG_REPO missing or has no dotfiles tag"
    exit 1
  fi
  unpack_modules "$force"

  if ((force)); then
    user_args+=(--force)
  fi

  while IFS=: read -r user _ uid _ _ home shell; do
    if eligible "$user" "$uid" "$home" "$shell"; then
      # Time limit: the user's setup.sh runs under our lock, a hang would
      # block apt (postinst) and adduser (adduser.local) forever
      if ! timeout -k 30 300 sudo -u "$user" -H -- \
           /bin/bash "$SELF" --as-user "$user" "${user_args[@]}" </dev/null; then
        echo "Warning: failed to update $home/.dotfiles, will retry on next run"
      fi
    fi
  done < <(getent passwd ${only_user:+"$only_user"})
}

# }}}

# User phase (--as-user) {{{
# Runs as the user, on their own home only. Failures exit non-zero (set -e),
# root_main reports them.

# repo_action <force>: print what to do with ~/.dotfiles:
#   current, create, update:<old HEAD>, recover, skip:<reason>
repo_action() {
  local force="$1" repo="$HOME/.dotfiles" rev
  if [[ -L "$repo" ]]; then
    echo "skip:symlink"
  elif [[ -e "$repo" && ! -d "$repo" ]]; then
    echo "skip:not a directory"
  elif ! [[ -d "$repo" ]]; then
    echo "create"
  elif [[ -f "$repo/MANAGED" ]]; then
    rev=$(git -C "$repo" rev-parse HEAD || echo "<err>")
    if [[ "$rev" == "$PKG_REV" ]] && ! ((force)); then
      echo "current"
    else
      echo "update:$rev"
    fi
  # Failed checkout by an older version: its --shared clone (alternates file),
  # origin our repo, no working tree. Anything else without MANAGED: opted out.
  elif [[ -f "$repo/.git/objects/info/alternates" && ! -e "$repo/setup.sh" ]] &&
       [[ "$(git config -f "$repo/.git/config" remote.origin.url 2>/dev/null)" == "$PKG_REPO" ]]; then
    echo "recover"
  else
    echo "skip:no MANAGED file"
  fi
}

# repoint_links <repo>: point third_party/<name> links (../modules/<name> in
# git, or an older shared location) to the shared copies in $MODULES_DIR
repoint_links() {
  local link target sm_dir
  for link in "$1"/third_party/*; do
    target="$(readlink "$link")" || continue  # not a link
    [[ "$target" =~ (^|/)modules/([^/]+)/?$ ]] || continue
    sm_dir="$MODULES_DIR/${BASH_REMATCH[2]}"
    if [[ "$target" != "$sm_dir" && -d "$sm_dir" ]]; then
      ln -sfn "$sm_dir" "$link"
    fi
  done
}

# Build ~/.dotfiles.new (user_main cleared it), then swap it in for
# ~/.dotfiles, so an interrupted run never leaves a half-made repo
clone_repo() (
  local repo="$HOME/.dotfiles" new="$HOME/.dotfiles.new"
  set -x
  # -u: upload-pack runs without our -c (git unsets GIT_CONFIG_PARAMETERS for
  # local transport), and older git (2.47) checks ownership there
  pkg_git clone -q -c advice.detachedHead=false \
    -u "git -c safe.directory=$PKG_REPO upload-pack" \
    -b dotfiles "$PKG_REPO" "$new"
  echo "$MANAGED_MSG" >"$new/MANAGED"  # untracked on purpose: shows in git status
  swap_in "$new" "$repo"
)

run_setup() (
  set -x
  /bin/bash "$HOME/.dotfiles/setup.sh" --no-modules
  echo "$PKG_REV" >"$SETUP_MARKER"
)

# Symlinks left into /xfs, that setup.sh would move to /scratch
xfs_links() {
  [[ -d "/scratch/$1" && -w "/scratch/$1" ]] &&
    [[ -n "$(find ~/.local/share/{containers,flatpak,nix,uv} ~/.cache ~/.go \
               -maxdepth 0 -lname '/xfs/*' 2>/dev/null)" ]]
}

# user_main <name> [--force]
user_main() {
  local name="${1:-}" force=0 action repo pw
  shift || true
  case "$*" in
    "") ;;
    --force) force=1;;
    *) echo "Unknown parameters: $*"; exit 1;;
  esac

  # By name, not uid: accounts can share a uid (e.g. root and toor).
  # HOME from passwd, not the environment: setup.sh must see the right home.
  pw="$(getent passwd "$name")" || { echo "Error: no such user: $name"; exit 1; }
  if [[ "$(cut -d: -f3 <<<"$pw")" != "$(id -u)" ]]; then
    echo "Error: --as-user $name run as uid $(id -u)"
    exit 1
  fi
  HOME="$(cut -d: -f6 <<<"$pw")"
  export HOME
  repo="$HOME/.dotfiles"
  SETUP_MARKER="$repo/.git/dotfiles-setup-ok"  # revision setup.sh last succeeded for

  if [[ -f "$HOME/.dotfiles-update-optout" ]]; then
    return
  fi
  rm_rf "$HOME/.dotfiles.new"  # left by an interrupted run
  PKG_REV="$(pkg_rev)"
  action="$(repo_action "$force")"

  case "$action" in
    skip:*)
      echo "Skipping $repo: ${action#skip:}"
      return
      ;;
    current)  ;;
    create)   echo "Creating $repo"; clone_repo;;
    update:*) echo "Updating $repo (previous HEAD: ${action#update:})"; clone_repo;;
    recover)  echo "Recovering $repo: failed checkout from an earlier run"; clone_repo;;
  esac

  repoint_links "$repo"  # also after a clone, and for links from older versions
  if [[ "$(cat "$SETUP_MARKER" 2>/dev/null)" != "$PKG_REV" ]] || xfs_links "$name"; then
    run_setup
  fi
}

# }}}

case "${1:-}" in
  --as-user)      # from root_main, via sudo as the user
    shift; user_main "$@";;
  --under-flock)  # from below, as root holding the lock
    shift; root_main "$@";;
  *)              # entry: one run at a time (postinst, boot service, adduser.local)
    if [[ $UID != 0 ]]; then
      echo "Must be run under root"
      exit 1
    fi
    umask 077  # lock file 0600: users could hold a readable one forever
    exec flock -o /run/dotfiles-update.lock /bin/bash "$SELF" --under-flock "$@";;
esac
