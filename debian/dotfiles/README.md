# dotfiles package

Builds and installs a Debian package that automatically
manages `~/.dotfiles` updates for all users on the system.

Run `make` or `./build.sh` to build .deb from live `~/.dotfiles`
on the current system. Submodules must be initialized locally
before build, else it aborts. Only committed changes are packaged: the build refuses
to run with uncommitted changes to tracked files.

## Overview

```
~/.dotfiles                 # source directory on dev machine
  ├── modules/<name>/       # git submodules (neovim plugins etc)
  └── third_party/<name> -> ../modules/<name>   # symlinks for neovim etc

    ↓ build.sh

/usr/local/share/dotfiles/
  ├── dotfiles.git          # bare repo, shallow, "dotfiles" tag at the packaged commit
  └── modules.tar.gz        # submodules' shallow .git at pinned commits

    ↓ dotfiles-update.sh (postinst, systemd service at boot, adduser.local, useradd hook)

/var/lib/dotfiles/modules/<name>/   # checked out modules.tar.gz, shared by all users

~/.dotfiles (per user)      # mutable checkout, self-contained clone
  ├── .git/
  │   └── dotfiles-setup-ok # commit setup.sh last succeeded for
  ├── third_party/<name> -> /var/lib/dotfiles/modules/<name>
  └── MANAGED               # permits automated updates, delete to opt out

```

## build.sh

Creates `dotfiles_<version>_all.deb` from live `~/.dotfiles` and its
submodules on the development machine.

  1. Clones `~/.dotfiles` as a shallow bare repo to `dotfiles.git`
  2. Tags HEAD as `dotfiles` to pin exact git commit to check out
  3. Packs each submodule's committed commit as a shallow `<name>/.git`
     into `modules.tar.gz`
    - All submodules must be at `modules/<name>` in the repo
    - One tarball, not ~8000 files: dpkg syncs every file it installs, which
      took a minute on SD cards
  4. Includes Firefox policies.json for system-wide install as well
  5. Creates DEBIAN control files and maintainer scripts (preinst, postinst,
     prerm, postrm), systemd service, `/usr/local/sbin/adduser.local`,
     `/etc/shadow-maint/useradd-post.d/dotfiles`.
  6. Makes `/usr/local/share/dotfiles/` read-only. dpkg keeps existing
     directories' modes on upgrade, so postinst redoes it.
  7. Package version: `YYYYMMDD.HHMM.<commit-hash-8>`

## dotfiles-update.sh

Installed as `/usr/local/libexec/dotfiles-update.sh`.

Started as root (postinst, systemd service, adduser.local, useradd hook), in two phases:
`root_main` picks the users, then reruns the script as each of them
(`sudo -u <user> dotfiles-update.sh --as-user`) for `user_main`, which
does everything in that user's home. Root never touches files in user homes.

Runs under a lock, so postinst, the boot service and adduser.local never
overlap. Each user's part has a 5 minute limit: it runs the user's own
setup.sh under that lock, and a hang would block apt and adduser.
At boot it runs before logins open (`systemd-user-sessions.service`), so a
first GUI login finds everything set up. Logins wait for it, 1 minute at most.

`dotfiles-update.sh --force` unpacks and reclones everything; `--user <name>`
only sets up that user.

  1. **Modules**: unpack `modules.tar.gz` to `/var/lib/dotfiles/modules/`
     and check out each repo (read-only) when the package revision changes,
     swapped in whole.
     postrm deletes `/var/lib/dotfiles/` on removal.

  2. **Per-user setup**
    - For each user:
      - UID >= 1000 or root
      - shell is bash, zsh or sh (empty counts as /bin/sh)
      - Home directory exists
      - Not opted out with `~/.dotfiles-update-optout`, by pre-existing `~/.dotfiles/` without `~/.dotfiles/MANAGED`, or by `~/.dotfiles` being a symlink.
        Exception: a `--shared` clone by an old version with no working tree
        (a failed checkout) is recloned.
    - Clone `dotfiles.git` into `~/.dotfiles.new`, then swap it in for `~/.dotfiles`
      - No `--shared`: alternates into `dotfiles.git` would break the clone
        once an upgrade or removal of the package deletes its objects
        (the repo is shallow and under 1 MB, so it costs little)
    - Repoint `third_party/*` symlinks from `../modules/<name>` (or older
      versions' locations) to `/var/lib/dotfiles/modules/<name>`, on every run
    - Run user's `setup.sh`, again on later runs until it succeeds
    - A failure skips that user only; logged, retried on next run

  3. **New users**: `/usr/local/sbin/adduser.local` runs `dotfiles-update.sh --user <name>`
     right after adduser(8) creates an account, and
     `/etc/shadow-maint/useradd-post.d/dotfiles` does after `useradd -m`
     (e.g. Ansible's `user` module). Other accounts (LDAP, `useradd` without
     a home) are set up on the next run, e.g. at boot.
     System accounts (UID < 1000) are skipped before taking the lock.
     The package refuses to install over an adduser.local it doesn't own.
     /etc/skel/ is not used: older versions regenerated it, deleting Debian's
     defaults; postinst empties it once. Restore defaults with
     `apt-get install --reinstall -o Dpkg::Options::=--force-confmiss bash`.

## Misc notes

Older versions kept modules in `/usr/local/share/dotfiles/modules/`, some
checked out at runtime; preinst deletes those (not owned by dpkg), dpkg the rest.

`file://` prefix for clones: `git clone --depth=1` ignores depth
for local paths; `file://` forces protocol that respects it.

`dotfiles` tag: reliable reference for shallow clones. Branch names
can be ambiguous, tag is explicit.

Why `third_party/*/` symlinks? Git doesn't like replacing submodules
with symlinks in `modules/`, hence an extra indirection with symlinks in
`third_party/` is required.

`~/.dotfiles/setup.sh --git` turns a managed repo into a standalone clone
of GitHub's, full history; submodules get cloned from
`/var/lib/dotfiles/modules/` when at the same commit, else fetched.

Users who opted out (deleted `MANAGED`) keep their repo as is. If it was
cloned by an old version with `--shared`, it borrows objects from the
package's `dotfiles.git`, and breaks (`bad object HEAD`) once an upgrade
replaces them. Fix as that user: `git -C ~/.dotfiles repack -a -d` before
upgrading, then delete `~/.dotfiles/.git/objects/info/alternates`.

After the package is removed, users' `third_party/` links point nowhere.
