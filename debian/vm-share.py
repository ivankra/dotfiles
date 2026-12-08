#!/usr/bin/python3
"""Mounts the VM host's shared directories for each user in /run/media/<user>/.

  /run/vm-share/          the shares themselves, root only:
    vz                    Apple Virtualization (UTM's VF backend, Tart): the
                          virtiofs tag "share" (UTM) or
                          "com.apple.virtio-fs.automount" (Tart), with a
                          subdirectory per shared folder
    virtiofs/<tag>        other virtiofs tags (QEMU, libvirt)
    9p/<tag>              9p tags (virt-manager's default, UTM QEMU VirtFS)
    hgfs                  VMware's vmhgfs-fuse (open-vm-tools), with a
                          subdirectory per share
  /run/media/<user>/...   the same through bindfs, for each user with a UID
                          from 1000 in group plugdev: the owner of the share
                          on the host shows as the user, and what the user
                          creates is the host owner's there. Others can read
                          what the files' modes let them. GLib (file
                          managers' sidebars) shows them to that user only
  /run/rosetta            Rosetta for Linux (VZ's tag "rosetta", "ROSETTA"
                          or "vz-rosetta"), registered with binfmt_misc to
                          run x86-64 binaries. Not in /media: not a share
  /media/rosetta       -> /run/rosetta, where Apple's instructions have it

Rerunnable: mounts what isn't mounted yet, and takes whatever is mounted
at a path as that. Unmounts the views of users no longer in plugdev.
Removes its empty, unmounted directories and links of what is gone.
Leaves alone shares that went away while mounted, and anything else.
Also clears away what older builds and virt-mount.sh left (never
/mnt/share).

Runs at boot as vm-share.service, again when a virtiofs or 9p device is
hot-added (debian/vm-share.Dockerfile); -u when the package is removed.
Ends with a table of what it did. Exits 1 after any warning. -n shows
what it would do. Does nothing on bare metal or in a container.
"""

import argparse
import collections
import os
import re
import shutil
import signal
import subprocess
import sys

TAG_RE = re.compile(r"^[A-Za-z0-9][-_.A-Za-z0-9]*$")
NAME_RE = re.compile(r"^[A-Za-z0-9_][-_.A-Za-z0-9]*$")
VZ_TAGS = ("share", "com.apple.virtio-fs.automount")
ROSETTA_TAGS = ("rosetta", "ROSETTA", "vz-rosetta")  # UTM, Apple's docs, Lima
OPTS = "nodev,nosuid,relatime"
# 512000: the most virtio's 9p takes, more only gets a warning
OPTS_9P = "trans=virtio,version=9p2000.L,msize=512000,cache=mmap," + OPTS

RAW = "/run/vm-share"
VIEWS = "/run/media"
# One mount, a subdirectory per share. Their owners are made up: VZ shows
# everything as the asking user's, bindfs (root) included
MULTI = ("vz", "hgfs")
TAG_DRIVERS = ("virtiofs", "9p")  # a mount per tag: <driver>/<tag>
DRIVERS = MULTI + TAG_DRIVERS
GROUP = "plugdev"  # Debian's "may use removable media"
UID_MIN, UID_MAX = 1000, 60000  # Debian's regular users
# The views: whatever chown and chgrp ask for is fine (VZ can't do them
# anyway, but cp -a, tar and rsync try); locks reach the share (git,
# sqlite), which needs --multithreaded
BINDFS = ["bindfs", "--multithreaded", "--enable-lock-forwarding",
          "--chown-ignore", "--chgrp-ignore"]

# Rosetta's binfmt_misc entry, from Apple's "Running Intel binaries in
# Linux VMs with Rosetta": x86-64 ELF executables; flags C (credentials
# yes) and F (fix-binary yes: opened now, so works in containers too)
BINFMT = "/proc/sys/fs/binfmt_misc"
ELF_MAGIC = r"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00"
ELF_MASK = r"\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff"
ROSETTA = "/run/rosetta"
ROSETTA_LINK = "/media/rosetta"  # where Apple's instructions have it
# Via the link: the same as Apple's instructions' entry, so that one and
# ours don't replace each other. The kernel opens it at once (flag F),
# following the link. Then without it
ROSETTA_BINS = (f"{ROSETTA_LINK}/rosetta", f"{ROSETTA}/rosetta")

# Older builds' and virt-mount.sh's, for migrate(). Delete all "OLD"
# together once no VM has them
OLD_VIEWS = "/media"  # /media/<user>/<driver>[/<tag>], and /media/<driver>
# What else they had under /media: not users' directories
OLD_NOT_USERS = ("vz", "hgfs", "virtiofs", "9p", "share", "rosetta", "psf")
OLD_ROSETTA_BINS = ("/media/virtiofs/rosetta/rosetta",)
OLD_MNT = "/mnt"  # virt-mount.sh's /mnt/<tag>

Mount = collections.namedtuple("Mount", "fstype source")
User = collections.namedtuple("User", "name uid gid")


def same_fs(a, b):
    """FUSE filesystems show as fuse.<name> or just fuse."""
    return a == b or (a.startswith("fuse") and b.startswith("fuse"))


def fs_name(fstype):
    """For the table: bindfs, not fuse.bindfs."""
    return fstype.replace("fuse.", "")


def under(path, top):
    return path.startswith(top + "/")


def view_of(path, m, top=None):
    """The user whose view path is: <top, VIEWS>/<user>/{vz,hgfs,
    virtiofs/<tag>,9p/<tag>}, by bindfs. By its path, as FUSE's source
    isn't sure to say."""
    top = top or VIEWS
    if under(path, top) and m.fstype.startswith("fuse"):
        a = path[len(top) + 1:].split("/")  # user, driver[, tag]
        if (len(a) == 2 and a[1] in MULTI
                or len(a) == 3 and a[1] in TAG_DRIVERS):
            return a[0]
    return None


class VmShare:
    def __init__(self, virt, act):
        self.virt = virt
        self.act = act  # else only shows what it would do
        self.mounts = {}  # mountpoint -> Mount, the last on top
        # -n: as if done
        self.pretend = set()  # mountpoints as if mounted
        self.unmounted = set()  # as if unmounted: empty
        self.removed = set()  # as if removed
        self.written = {}  # path -> text
        self.passwd = {}  # name -> (uid, gid)
        self.ok = True
        self.said = None  # the kind of the last line printed
        # For the table at the end
        self.rows = {}  # mountpoint -> [type, source, state]
        self.links = {}  # link -> what it points at, or why not
        self.binfmt = "-"  # what became of Rosetta's binfmt_misc entry

    def block(self, kind):
        """A blank line between blocks of lines of different kinds."""
        if self.said not in (None, kind):
            print(flush=True)
        self.said = kind

    def say(self, msg):
        self.block(msg.split(" ", 1)[0])  # found, +
        print(msg, flush=True)

    def warn(self, msg):
        self.block("warning")
        print(f"vm-share: {msg}", file=sys.stderr, flush=True)
        self.ok = False

    def run(self, cmd):
        self.say("+ " + " ".join(cmd))
        if not self.act:
            return True
        try:
            code = subprocess.run(cmd, check=False).returncode
        except OSError as e:
            self.warn(f"{cmd[0]}: {e}")
            return False
        if code != 0:
            self.warn(f"{cmd[0]} failed, exit {code}")
        return code == 0

    def write(self, path, text):
        self.say(f"+ echo '{text}' >{path}")
        if self.act:
            with open(path, "w") as f:
                f.write(text)
        else:
            self.written[path] = text

    def read_binfmt(self):
        """Rosetta's binfmt_misc entry's lines, [] if there's none."""
        entry = f"{BINFMT}/rosetta"
        if self.written.get(entry) == "-1":
            return []  # -n: unregistered
        try:
            with open(entry) as f:
                return f.read().split("\n")
        except FileNotFoundError:
            return []

    def mkdir(self, path, mode=0o755):
        """Makes path a directory, with mode."""
        if not os.path.isdir(path):
            self.say(f"+ mkdir -p -m {mode:o} {path}")
            if self.act:
                os.makedirs(path)
                os.chmod(path, mode)
            return
        if os.stat(path).st_mode & 0o7777 != mode:
            self.say(f"+ chmod {mode:o} {path}")
            if self.act:
                os.chmod(path, mode)

    def gone(self, path):
        """It's removed, or -n: would be."""
        if self.act:
            return True
        self.removed.add(path)
        return False

    def rmdir(self, path):
        """Removes path if it's an empty, unmounted directory."""
        if path in self.removed:
            return True
        if (os.path.islink(path) or not os.path.isdir(path)
                or path in self.mounts):
            return False
        if path not in self.unmounted and any(
                f"{path}/{e}" not in self.removed for e in os.listdir(path)):
            return False
        self.say(f"+ rmdir {path}")
        if self.gone(path):
            os.rmdir(path)
        return True

    def umount(self, path, why, lazy=False):
        m = self.mounts[path]
        self.rows[path] = ["bindfs" if view_of(path, m) else fs_name(m.fstype),
                           m.source, why]
        if self.run(["umount"] + (["-l"] if lazy else []) + [path]):
            del self.mounts[path]
            if not self.act:
                self.unmounted.add(path)
        else:
            self.rows[path][2] = "failed to unmount"

    def subdirs(self, path):
        return sorted(os.listdir(path)) if os.path.isdir(path) else []

    def tree(self, top):
        """top's driver directories, deepest first."""
        return ([f"{top}/{d}" for d in MULTI]
                + [f"{top}/{d}/{n}" for d in TAG_DRIVERS
                   for n in self.subdirs(f"{top}/{d}")]
                + [f"{top}/{d}" for d in TAG_DRIVERS])

    def unlink(self, path, target=None):
        """Removes path if it's a symlink (to target, if given)."""
        if path in self.removed or not os.path.islink(path):
            return
        if target is not None and os.readlink(path) != target:
            return
        self.links[path] = "removed"
        self.say(f"+ rm {path}")
        if self.gone(path):
            os.unlink(path)

    def link(self, path, target):
        """Points path at target, over a symlink or an empty, unmounted
        directory. Whether it does."""
        if os.path.islink(path) and os.readlink(path) == target:
            self.links[path] = target
            return True
        if not os.path.islink(path) and os.path.lexists(path) \
                and not self.rmdir(path):
            self.links[path] = f"in the way, wanted -> {target}"
            self.warn(f"{path}: not a symlink or an empty, unmounted "
                      f"directory, leaving it: wanted it -> {target}")
            return False
        self.links[path] = target
        self.say(f"+ ln -sfn {target} {path}")
        if self.act:
            tmp = path + ".vm-share"
            if os.path.lexists(tmp):
                os.unlink(tmp)
            os.symlink(target, tmp)
            os.rename(tmp, path)  # over the old one at once
        return True

    # --- what's there

    def read_mounts(self):
        with open("/proc/self/mountinfo") as f:
            for line in f:
                a = line.split()
                i = a.index("-")
                path = re.sub(r"\\([0-7]{3})",
                              lambda m: chr(int(m[1], 8)), a[4])
                self.mounts[path] = Mount(a[i + 1], a[i + 2])

    def read_tags(self):
        """[(fstype, tag)] of the virtio devices there are."""
        tags = []
        for fstype, d, name in (
                ("virtiofs", "/sys/fs/virtiofs", "tag"),
                ("9p", "/sys/bus/virtio/drivers/9pnet_virtio", "mount_tag")):
            for dev in self.subdirs(d):
                try:
                    with open(f"{d}/{dev}/{name}") as f:
                        tag = f.read().strip("\0\n")
                except OSError:
                    continue  # 9pnet_virtio's bind, module, ...
                if TAG_RE.match(tag):
                    self.say(f"found {fstype} tag {tag} ({dev})")
                    tags.append((fstype, tag))
                else:
                    self.warn(f"skipping {fstype} tag {tag!r}: "
                              "not a plain name")
        return tags

    def read_users(self):
        """{name: User} of the users to make views for: those with a
        regular UID in plugdev, going by /etc/passwd and /etc/group."""
        def entries(path):
            with open(path) as f:
                for line in f:
                    a = line.rstrip("\n").split(":")
                    if len(a) >= 4 and a[2].isdigit():
                        yield a

        self.passwd = {a[0]: (int(a[2]), int(a[3]))
                       for a in entries("/etc/passwd") if a[3].isdigit()}
        groups = {a[0]: (int(a[2]), {n for n in a[3].split(",") if n})
                  for a in entries("/etc/group")}  # name -> (gid, members)

        def members(group):
            gid, names = groups.get(group, (None, set()))
            return names | {n for n, (_, g) in self.passwd.items() if g == gid}

        users = {}
        for name in sorted(members(GROUP)):
            uid, gid = self.passwd.get(name, (0, 0))
            if not UID_MIN <= uid < UID_MAX:
                continue  # system users, e.g. usbmux is in plugdev
            if not NAME_RE.match(name):
                self.warn(f"skipping user {name!r}: not a name for "
                          f"{VIEWS}/{name}")
                continue
            users[name] = User(name, uid, gid)
            self.say(f"found user {name}")
        return users

    def wanted(self, tags):
        """Mountpoint -> (fstype, source, mount command but mountpoint)."""
        want = {}
        for fstype, tag in tags:
            apple = self.virt == "apple" and fstype == "virtiofs"
            if apple and tag in VZ_TAGS:
                path = f"{RAW}/vz"
            elif apple and tag in ROSETTA_TAGS:
                path = ROSETTA
            else:
                path = f"{RAW}/{fstype}/{tag}"
            if path in want:
                self.warn(f"skipping {fstype} tag {tag}: {path} taken")
                continue
            opts = OPTS_9P if fstype == "9p" else OPTS
            want[path] = (fstype, tag,
                          ["mount", "-t", fstype, "-o", opts, tag])

        if (self.virt == "vmware" and shutil.which("vmhgfs-fuse")
                and shutil.which("vmware-hgfsclient")):
            # One line per share, nothing when there are none
            r = subprocess.run(["vmware-hgfsclient"], capture_output=True,
                               text=True, check=False)
            if r.returncode == 0 and r.stdout.strip():
                self.say("found VMware shares: "
                         + ", ".join(r.stdout.splitlines()))
                # Not allow_other: root's, like the rest of RAW
                want[f"{RAW}/hgfs"] = (
                    "fuse.vmhgfs-fuse", ".host:/",
                    ["vmhgfs-fuse", ".host:/", "-o", "nodev,nosuid"])
        return want

    # --- doing it

    def mount(self, path, fstype, source, cmd):
        """Mounts cmd + [path] there, unless that's mounted already."""
        row = self.rows[path] = [fs_name(fstype), source, "failed"]
        m = self.mounts.get(path)
        if m:
            if same_fs(m.fstype, fstype):
                row[2] = "was mounted"
            else:
                row[2] = f"{m.fstype} there instead"
                self.warn(f"{path}: {m.fstype} mounted there, not {fstype}: "
                          "leaving it")
            return
        if fstype == "9p":
            # Mounts a tag once: someone else's mount, e.g. fstab's
            elsewhere = [p for p, o in self.mounts.items()
                         if o.fstype == "9p" and o.source == source]
            if elsewhere:
                row[2] = f"in use at {elsewhere[0]}"
                return
        if os.path.lexists(path) and not os.path.isdir(path):
            row[2] = "not a directory there"
            self.warn(f"{path}: not a directory, not mounting there")
            return
        self.mkdir(path)
        if self.run(cmd + [path]):
            self.mounts[path] = Mount(fstype, source)
            if not self.act:
                self.pretend.add(path)
            row[2] = "mounted" if self.act else "would mount"

    def mount_shares(self, want):
        if any(under(path, RAW) for path in want):
            self.mkdir(RAW, 0o700)  # the only way is through the views
        for path, (fstype, source, cmd) in sorted(want.items()):
            self.mount(path, fstype, source, cmd)
        for path, m in self.mounts.items():
            if path not in want and under(path, RAW):
                self.rows[path] = [fs_name(m.fstype), m.source,
                                   "mounted, share gone"]

    def view_cmd(self, raw, user):
        cmd = BINDFS + ["-o", "nodev,nosuid"]
        made_up = raw[len(RAW) + 1:] in MULTI
        if raw in self.pretend:
            uid, gid = "<host-uid>", "<host-gid>"
        else:
            st = os.stat(raw)
            uid, gid = st.st_uid, st.st_gid
        # Files of the host's owner of the share show as the user's. With
        # real owners, not root's: what the user creates would be root's
        # on the host. With made-up ones, root's is what bindfs sees, and
        # new files stay as they are
        pairs = []
        if uid != user.uid and (made_up or uid != 0):
            pairs.append(f"{uid}/{user.uid}")
        if gid != user.gid and (made_up or gid != 0):
            pairs.append(f"@{gid}/@{user.gid}")
        if pairs:
            cmd.append("--map=" + ":".join(pairs))
        if made_up:
            cmd.append("--create-as-mounter")
        return cmd + [raw]

    def views(self, users):
        """Mounts each user's views of the shares, and unmounts those of
        users no longer in plugdev."""
        shares = sorted(p for p in self.mounts if under(p, RAW))
        if shares and users and not shutil.which("bindfs"):
            self.warn(f"no bindfs, no views in {VIEWS}/<user>/")
            shares = []
        for user in users.values() if shares else []:
            home = f"{VIEWS}/{user.name}"
            try:
                self.mkdir(VIEWS)  # 0755: others read what the modes let them
                self.mkdir(home)
                for raw in shares:
                    view = home + raw[len(RAW):]
                    if os.path.dirname(view) != home:  # virtiofs/, 9p/
                        self.mkdir(os.path.dirname(view))
                    self.mount(view, "fuse.bindfs", raw,
                               self.view_cmd(raw, user))
            except OSError as e:
                self.warn(f"{home}: {e}")
        for path, m in sorted(self.mounts.items()):
            user = view_of(path, m)
            if user and user not in users:
                self.umount(path, "unmounted")

    def cleanup(self, want, users):
        """Removes the empty, unmounted directories of what's gone."""
        for path in self.tree(RAW):
            if path not in want:
                self.rmdir(path)
        if not any(under(path, RAW) for path in want):
            self.rmdir(RAW)
        for name in self.subdirs(VIEWS):
            home = f"{VIEWS}/{name}"
            if name not in self.passwd:
                continue  # only users'
            for path in self.tree(home):
                if name not in users or RAW + path[len(home):] not in want:
                    self.rmdir(path)
            self.rmdir(home)  # once there's no view left
        self.rmdir(VIEWS)
        if ROSETTA not in want:
            self.rmdir(ROSETTA)

    # --- older builds' and virt-mount.sh's: delete wholesale, with the
    # "OLD" constants and its two calls, once no VM has them

    def migrate(self, tags):
        """Clears away what older builds and virt-mount.sh left: views
        under /media/<user>/, Rosetta mounted at /media/rosetta and
        registered elsewhere, share links, /media/<driver>/, /mnt/<tag>
        (never /mnt/share)."""
        for path, m in sorted(self.mounts.items(), reverse=True):
            if view_of(path, m, OLD_VIEWS):
                self.umount(path, "older build's, unmounted")
        m = self.mounts.get(ROSETTA_LINK)
        if m and m.fstype == "virtiofs":
            # Lazily: the registration holds it open, and what runs on it.
            # Its entry stays good, through the link there next
            self.umount(ROSETTA_LINK, "older build's, unmounted", lazy=True)
        self.rmdir(ROSETTA_LINK)
        current = self.read_binfmt()
        if any(f"interpreter {b}" in current for b in OLD_ROSETTA_BINS):
            self.write(f"{BINFMT}/rosetta", "-1")  # rosetta() registers anew
        for top in (VIEWS, OLD_VIEWS):
            for name in self.subdirs(top):
                home = f"{top}/{name}"
                # Only users': /media/cdrom0 and the like aren't ours
                if name not in self.passwd or name in OLD_NOT_USERS:
                    continue
                self.unlink(f"{home}/share")
                if top == OLD_VIEWS:
                    for path in self.tree(home):
                        self.rmdir(path)
                    self.rmdir(home)
        self.unlink(f"{OLD_VIEWS}/share")
        for path in self.tree(OLD_VIEWS):
            self.rmdir(path)
        for tag in sorted({t for _, t in tags} | {"rosetta"}):
            if tag != "share":
                self.rmdir(f"{OLD_MNT}/{tag}")

    def rosetta(self, keep=True):
        """Registers Rosetta for x86-64 ELF binaries, if it's mounted, or
        else removes the registration if it's ours. The newest entry wins,
        so this one goes over qemu-user-binfmt's."""
        interp = None
        if keep and ROSETTA in self.mounts:
            linked = self.link(ROSETTA_LINK, ROSETTA)
            interp = ROSETTA_BINS[0] if linked else ROSETTA_BINS[1]
        else:
            # The entry has it open already: that's no matter to it
            self.unlink(ROSETTA_LINK, ROSETTA)
        entry = f"{BINFMT}/rosetta"
        current = self.read_binfmt()
        if not current and not interp:
            return
        if f"interpreter {interp}" in current:
            self.binfmt = "was registered"
            return
        if current and not any(f"interpreter {b}" in current
                               for b in ROSETTA_BINS):
            self.binfmt = "someone else's"
            if interp:
                self.warn(f"{entry}: someone else's, leaving it")
            return
        self.binfmt = "failed"  # till the writes are done
        if current:
            self.write(entry, "-1")  # unregisters it
            self.binfmt = "unregistered" if self.act else "would unregister"
        if interp:
            self.write(f"{BINFMT}/register",
                       f":rosetta:M::{ELF_MAGIC}:{ELF_MASK}:{interp}:CF")
            self.binfmt = "registered" if self.act else "would register"

    def steps(self, steps):
        """Runs each on its own: one going wrong doesn't stop the others."""
        for step in steps:
            try:
                step()
            except OSError as e:
                self.warn(str(e))
        self.report()
        return 0 if self.ok else 1

    def main(self):
        if self.act:
            # Binds the virtio devices, so their tags are in /sys. Each
            # one that's there: a kernel without one has no such devices
            for module in ("virtiofs", "9pnet_virtio"):
                try:
                    subprocess.run(["modprobe", "-q", module], check=False)
                except OSError as e:
                    self.warn(f"modprobe: {e}")
                    break
        self.read_mounts()
        tags = self.read_tags()
        users = self.read_users()
        want = self.wanted(tags)

        return self.steps([
            lambda: self.migrate(tags),
            lambda: self.mount_shares(want),
            lambda: self.views(users),
            lambda: self.cleanup(want, users),
            self.rosetta])

    def unmount(self):
        """Unmounts all of it and removes what it made: the views, the
        shares, Rosetta (after unregistering it, which holds it open)."""
        self.read_mounts()
        self.read_users()

        def umount_all():
            views = [p for p, m in self.mounts.items() if view_of(p, m)]
            for path in sorted(views, reverse=True):
                self.umount(path, "unmounted")
            for path in sorted((p for p in self.mounts if under(p, RAW)),
                               reverse=True):
                self.umount(path, "unmounted")
            if ROSETTA in self.mounts:
                self.umount(ROSETTA, "unmounted")

        return self.steps([
            lambda: self.migrate([]),
            lambda: self.rosetta(keep=False),
            umount_all,
            lambda: self.cleanup({}, {})])

    def report(self):
        rows = [("MOUNTPOINT", "TYPE", "SOURCE", "STATE")]
        rows += [(path, *row) for path, row in sorted(self.rows.items())]
        if len(rows) == 1:
            rows.append(("-", "-", "-", "no shares"))
        rows += [(link, "symlink", "->", target)
                 for link, target in sorted(self.links.items())]
        rows.append((f"{BINFMT}/rosetta", "binfmt", "-", self.binfmt))
        widths = [max(len(r[i]) for r in rows) for i in range(3)]
        self.block("table")
        print(f"hypervisor: {self.virt}"
              f"{'' if self.act else ' (dry run, nothing changed)'}\n")
        for r in rows:
            print("  ".join([c.ljust(w) for c, w in zip(r, widths)] + [r[3]]))


def main():
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # | head: just stop
    summary, details = (__doc__ or "").split("\n\n", 1)
    p = argparse.ArgumentParser(
        prog="vm-share", description=summary, epilog=details,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("-n", "--dry-run", action="store_true",
                   help="only show what it would do")
    p.add_argument("-u", "--unmount", action="store_true",
                   help="unmount all of it, remove its directories and "
                        "links, unregister Rosetta")
    p.add_argument("--virt", help="instead of systemd-detect-virt --vm")
    args = p.parse_args()

    def detect(what):
        return subprocess.run(["systemd-detect-virt", what],
                              capture_output=True, text=True,
                              check=False).stdout.strip()

    virt = args.virt or detect("--vm")
    if virt in ("", "none"):
        print("not in a VM")
        return 0
    # One sees the VM's devices too, but they're the VM's to mount
    container = "" if args.virt else detect("--container")
    if container not in ("", "none"):
        print(f"in a container ({container}), not mounting anything")
        return 0
    if not args.dry_run and os.geteuid() != 0:
        sys.exit("vm-share: needs root, or -n to see what it would do")
    vm_share = VmShare(virt, not args.dry_run)
    return vm_share.unmount() if args.unmount else vm_share.main()


if __name__ == "__main__":
    sys.exit(main())
