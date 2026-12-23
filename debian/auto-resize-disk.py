#!/usr/bin/env python3
"""Grows ZFS, ext4 and XFS partitions into the free space after them, then
expands them (zpool online -e, resize2fs, xfs_growfs).

Without --resize, only reports what it would do. With --quiet, prints only
what it changed or failed on, so no output means nothing changed.

Only ZFS pools of a single partition, and ext4 or XFS at /. The partition
must be the disk's last primary one, on a GPT (not hybrid) or MBR table that
matches the kernel's. It grows by at least 1 GiB; its start never moves.

The new table is written under the disk's lock and read back; if wrong, the
old one (saved in /run/auto-resize-disk) is restored.

ZFS: the grown partition's last 512 KiB are zeroed first, or ZFS may read an
old pool's labels there and fault the pool
(https://github.com/openzfs/zfs/issues/16144, fixed after 2.4.5).

An ext4 or XFS partition already 1 GiB bigger than its filesystem is just
expanded; a ZFS one is left alone.

Exit status: 0 if nothing failed, 1 on errors, 2 on bad usage.
"""

import argparse
import contextlib
import dataclasses
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import zlib
from pathlib import Path

MIN_GROW = 1 << 30  # bytes
END_LABELS = 512 << 10  # ZFS labels L2 and L3, at a vdev's end
BACKUP_DIR = Path("/run/auto-resize-disk")
LOCK = "/run/lock/auto-resize-disk.lock"  # one run at a time
LOCK_WAIT = 60  # seconds
TOOLS = ["blkid", "findmnt", "lsblk", "partx", "sfdisk"]  # and RootFs.TOOLS
# Debian's tools, as checked against, not /usr/local's
os.environ["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
# sfdisk mustn't lock the disk itself: we hold its lock while it runs
ENV = dict(os.environ, LC_ALL="C", LOCK_BLOCK_DEVICE="no")


class Skip(Exception):
    """Leave it alone: not an error."""


class Fail(Exception):
    """Leave it alone: an error."""


QUIET = False  # --quiet: a target's lines are held, and shown only if it
_held = []     # changed something or failed
_changed = False


def say(msg=""):
    if QUIET:
        _held.append(msg)
    else:
        print(msg, flush=True)


def did(msg):
    """Says msg, which reports a change."""
    global _changed
    _changed = True
    say(msg)


def flush(failed):
    """Ends a target: under --quiet, prints its lines if it changed or failed."""
    global _changed
    if _changed or failed:
        for msg in _held:
            print(msg, flush=True)
    _held.clear()
    _changed = False


def gib(n):
    return f"{n / (1 << 30):.1f} GiB"


def num(x):
    """A non-negative int from JSON: an int or a decimal string."""
    if isinstance(x, int) and not isinstance(x, bool) and x >= 0:
        return x
    if isinstance(x, str) and re.fullmatch(r"0|[1-9][0-9]*", x):
        return int(x)
    raise Fail(f"unexpected number: {x!r}")


def run(*cmd, input=None, check=True, env=ENV):
    """cmd's CompletedProcess; Fail with its output if it fails and check."""
    p = subprocess.run(cmd, input=input, capture_output=True, text=True, env=env)
    if check and p.returncode:
        raise Fail(f"{' '.join(cmd)} failed ({p.returncode}): {(p.stderr or p.stdout).strip()}")
    return p


def run_json(*cmd):
    try:
        return json.loads(run(*cmd).stdout)
    except json.JSONDecodeError as e:
        raise Fail(f"{' '.join(cmd)}: bad JSON: {e}") from None


def indent(text, prefix="    | "):
    for line in text.splitlines():
        say(prefix + line)


def blkid(dev):
    """blkid -p's tags of dev: none if it finds no or several signatures."""
    out = run("blkid", "-p", "-o", "export", "--", dev, check=False).stdout
    return dict(line.split("=", 1) for line in out.splitlines() if "=" in line)


# What grows into a partition: Vdev or RootFs. grow() calls check() and
# check_label(part) before changing anything, check_size(part, new) before
# growing the partition to new sectors, and expand() after; unused(part) says
# if an already grown partition needs only expand().

@dataclasses.dataclass
class Vdev:
    """A ZFS pool's disk vdev, from zpool status -j -p."""
    single: bool  # the pool is this disk and nothing else
    pool: str | None  # all from JSON: checked by check
    pool_state: str | None
    pool_guid: str | None
    pool_busy: bool
    guid: str | None
    path: str | None
    state: str | None
    vclass: str | None
    ex_size: object  # num() in check

    def __str__(self):
        return f"pool {self.pool}, vdev {self.guid} ({self.path})"

    def check(self):
        if not self.single:
            raise Skip("not a pool of one disk")
        if self.pool_state != "ONLINE":
            raise Skip(f"pool is {self.pool_state}")
        if self.pool_busy:
            raise Skip("pool has a resilver, rebuild, device removal or raidz expansion running")
        if self.state != "ONLINE":
            raise Skip(f"vdev is {self.state}")
        if self.vclass not in ("normal", "special", "dedup"):
            raise Skip(f"vdev class is {self.vclass}")
        self.guid, self.pool_guid = str(num(self.guid)), str(num(self.pool_guid))  # as blkid has them
        self.ex_size = num(self.ex_size)

    def check_label(self, part):
        """Its ZFS label is this vdev's. libblkid: LABEL is the pool name, UUID
        the pool GUID, UUID_SUB the vdev GUID."""
        found = blkid(part.dev)
        want = {"TYPE": "zfs_member", "LABEL": self.pool, "UUID": self.pool_guid,
                "UUID_SUB": self.guid}
        got = {k: found.get(k) for k in want}
        if got != want:
            raise Skip(f"its ZFS label isn't this vdev's: {got}")

    def check_size(self, part, new):
        if os.listdir(f"/sys/class/block/{Path(part.disk).name}/holders"):
            raise Skip(f"something (dm, md) maps all of {part.disk}")

    def unused(self, part):
        return self.ex_size

    def expansion(self):
        return f"zpool online -e {self.pool} {self.guid}"

    def expand(self):
        size = lambda: num(run("zpool", "list", "-Hp", "-o", "size", "--", self.pool).stdout.strip())
        before = size()
        run("zpool", "online", "-e", "--", self.pool, self.guid)
        did(f"  expanded pool {self.pool}: {gib(before)} -> {gib(size())}")


def vdevs(status):
    """Each pool's vdev in `zpool status -j -p` output: single if the pool is
    one disk and nothing else."""
    res = []
    for p in (status.get("pools") or {}).values():
        scan, removal, expand = (p.get(k) or {} for k in
                                 ("scan_stats", "removal_stats", "raidz_expand_stats"))
        rebuilds = (scan.get("rebuild_stats") or {}).values()  # sequential resilvers
        busy = ((scan.get("function") == "RESILVER" and scan.get("state") == "SCANNING")
                or any(isinstance(r, dict) and r.get("state") == "ACTIVE" for r in rebuilds)
                or removal.get("state") == "SCANNING" or expand.get("state") == "SCANNING")
        roots = list((p.get("vdevs") or {}).values())  # the root vdev
        tops = list((roots[0].get("vdevs") or {}).values()) if len(roots) == 1 else []
        v = tops[0] if len(tops) == 1 else {}
        single = (v.get("vdev_type") == "disk" and not v.get("vdevs") and not any(
            p.get(k) for k in ("dedup", "special", "logs", "l2cache", "spares")))
        res.append(Vdev(single=single, pool=p.get("name"), pool_state=p.get("state"),
                        pool_guid=p.get("pool_guid"), pool_busy=busy, guid=v.get("guid"),
                        path=v.get("path"), state=v.get("state"), vclass=v.get("class"),
                        ex_size=v.get("ex_dev_size", "0")))
    return res


def zfs_vdevs():
    """All pools' vdevs: none without zpool or the ZFS module."""
    if not shutil.which("zpool"):
        say("no zpool: ZFS left alone")
        return []
    if not os.path.exists("/dev/zfs"):
        say("ZFS module not loaded: ZFS left alone")
        return []
    try:
        return vdevs(run_json("zpool", "status", "-j", "-p"))
    except Fail as e:
        raise Fail(f"{e} (needs OpenZFS 2.3+)") from None


def ext4_info(dev):
    """dumpe2fs -h's fields."""
    out = run("dumpe2fs", "-h", "--", dev).stdout
    return {k.strip(): v.strip() for k, _, v in
            (line.partition(":") for line in out.splitlines()) if v}


def xfs_bytes(mountpoint):
    """The size of the XFS data section mounted at mountpoint, from xfs_info."""
    out = run("xfs_info", "--", mountpoint).stdout
    m = re.search(r"^data\s*=.*\bbsize=(\d+)\s+blocks=(\d+)", out, re.M)
    if not m:
        raise Fail(f"unexpected xfs_info output: {out.strip()}")
    return int(m.group(1)) * int(m.group(2))


@dataclasses.dataclass
class RootFs:
    """The ext4 or XFS filesystem mounted at /, from findmnt. Both grow online
    only: resize2fs, xfs_growfs."""
    TOOLS = {"ext4": ["dumpe2fs", "resize2fs"], "xfs": ["xfs_growfs", "xfs_info"]}

    fstype: str
    devno: str  # MAJ:MIN
    path: str | None
    options: set  # the superblock's mount options
    sb: dict = dataclasses.field(default_factory=dict)  # ext4_info(), from check_label

    def __str__(self):
        return f"{self.fstype} {self.path or self.devno} on /"

    def check(self):
        if not self.path:
            raise Skip(f"no device for {self.devno}")
        if "rw" not in self.options:
            raise Skip("mounted read-only")
        if missing := [t for t in self.TOOLS[self.fstype] if not shutil.which(t)]:
            raise Fail(f"not found: {' '.join(missing)}")

    def check_label(self, part):
        found = blkid(part.dev).get("TYPE")
        if found != self.fstype:
            raise Skip(f"blkid -p finds {found or 'no single signature'} on it")
        if self.fstype == "ext4":
            self.sb = ext4_info(part.dev)
            state = self.sb.get("Filesystem state", "")
            if "error" in state.lower():
                raise Skip(f"its state is {state}: run e2fsck")

    def check_size(self, part, new):
        """Without the 64bit feature, ext4 has at most 2^32 blocks: resize2fs
        would refuse after the partition grew."""
        if (self.fstype == "ext4" and "64bit" not in self.sb.get("Filesystem features", "").split()
                and new * part.ss // num(self.sb.get("Block size")) >= 1 << 32):
            raise Skip("it'd have 2^32 blocks or more, without ext4's 64bit feature")

    def fs_bytes(self):
        if self.fstype == "xfs":
            return xfs_bytes("/")
        sb = ext4_info(self.path)
        return num(sb.get("Block count")) * num(sb.get("Block size"))

    def unused(self, part):
        fs = self.fs_bytes()
        if fs > part.size * part.ss:
            raise Fail(f"the filesystem ({fs} bytes) is bigger than its partition")
        return part.size * part.ss - fs

    def expansion(self):
        return f"resize2fs {self.path}" if self.fstype == "ext4" else "xfs_growfs /"

    def expand(self):
        before = self.fs_bytes()
        cmd = ["resize2fs", "--", self.path] if self.fstype == "ext4" else ["xfs_growfs", "--", "/"]
        p = run(*cmd)
        indent(p.stdout + p.stderr, f"    {cmd[0]}: ")
        did(f"  resized {self.fstype} {self.path}: {gib(before)} -> {gib(self.fs_bytes())}")


def root_fs():
    """The filesystem mounted at / if it's ext4 or XFS, found by device number
    (for /dev/root too)."""
    out = run_json("findmnt", "-J", "--mountpoint", "/", "-o", "MAJ:MIN,FSTYPE,FS-OPTIONS")
    mounts = out.get("filesystems") or []
    if not mounts:
        raise Fail("findmnt doesn't find /")
    m = mounts[-1]  # the one on top
    fstype, devno = m.get("fstype"), m.get("maj:min") or ""
    if fstype not in RootFs.TOOLS:
        if fstype != "zfs":
            say(f"/ is {fstype}: only ext4 and XFS are grown")
        return []
    if not re.fullmatch(r"\d+:\d+", devno):
        raise Fail(f"findmnt: bad MAJ:MIN {devno!r}")
    sys_dev = Path(f"/sys/dev/block/{devno}")
    dev = f"/dev/{sys_dev.resolve().name}" if sys_dev.exists() else None
    return [RootFs(fstype=fstype, devno=devno, path=dev if dev and os.path.exists(dev) else None,
                   options=set((m.get("fs-options") or "").split(",")))]


@dataclasses.dataclass
class Part:
    """A vdev's or filesystem's partition. Sizes in sectors of ss bytes."""
    dev: str
    disk: str
    partn: int
    disk_bytes: int
    ss: int
    kernel: dict  # lsblk -J of the disk
    before: dict | None = None  # sfdisk --json of the disk
    start: int = 0
    size: int = 0
    fixed: str | None = None  # why the table mustn't change: then it can only expand


def find_partition(path):
    """The partition and its disk, as the kernel sees them."""
    if not path:
        raise Skip("no device path")
    dev = os.path.realpath(path)
    if not os.path.exists(dev):
        raise Skip(f"{dev} doesn't exist")
    d = run_json("lsblk", "-J", "-b", "-d", "-o", "TYPE,PKNAME", "--", dev)["blockdevices"][0]
    pkname = d.get("pkname") or ""
    if d.get("type") != "part" or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", pkname):
        raise Skip(f"{dev} is not a partition")
    disk = f"/dev/{pkname}"
    try:  # the kernel's number: lsblk's PARTN comes from udev
        partn = num(Path(f"/sys/class/block/{Path(dev).name}/partition").read_text().strip())
    except OSError as e:
        raise Fail(f"no partition number for {dev}: {e}") from None
    kernel = run_json("lsblk", "-J", "--tree", "-b", "-o", "PATH,TYPE,START,SIZE,LOG-SEC", "--",
                      disk)
    k = kernel["blockdevices"][0]
    if k.get("type") != "disk":
        raise Skip(f"{dev} is on a {k.get('type')}, not a disk")
    part = Part(dev=dev, disk=disk, partn=partn, disk_bytes=num(k.get("size")),
                ss=num(k.get("log-sec")), kernel=kernel)
    say(f"  partition {part.partn} of {disk} ({dev})")
    return part


def read_table(disk):
    """sfdisk --json of disk, or None."""
    p = run("sfdisk", "--json", "--", disk, check=False)
    try:
        return json.loads(p.stdout) if p.returncode == 0 else None
    except json.JSONDecodeError:
        return None


def read_at(disk, offset, size):
    with open(disk, "rb", buffering=0) as f:
        f.seek(offset)
        data = f.read(size)
    if len(data) != size:
        raise Fail(f"short read of {disk} at {offset}")
    return data


def mbr_entries(disk):
    """(boot flag, type) of sector 0's used MBR entries."""
    mbr = read_at(disk, 0, 512)
    return [(e[0], e[4]) for e in (mbr[446 + 16 * i:462 + 16 * i] for i in range(4)) if e[4]]


def gpt_header(disk, ss, lba):
    """The GPT header at lba, if it has the signature and a sane size."""
    h = read_at(disk, lba * ss, ss)
    size = int.from_bytes(h[12:16], "little")
    return h if h[:8] == b"EFI PART" and 92 <= size <= ss else None


def gpt_entry_sectors(disk, ss):
    """Sectors of the primary GPT's entry array (checked by check_gpt)."""
    h = gpt_header(disk, ss, 1)
    if h is None:
        raise Fail(f"{disk}: no primary GPT header")
    return -(-int.from_bytes(h[80:84], "little") * int.from_bytes(h[84:88], "little") // ss)


def check_gpt(disk, ss, disk_bytes, at_end):
    """Why the GPT's primary and backup copies aren't both valid and matching,
    the backup where the primary says (at the disk's end if at_end, else
    anywhere up to it, as after the disk grew), or None. sfdisk writes the
    backup first: after a failed write, the copies can differ."""
    last = disk_bytes // ss - 1
    p = gpt_header(disk, ss, 1)
    if p is None:
        return "no primary GPT header"
    backup = int.from_bytes(p[32:40], "little")
    if not (backup == last if at_end else 1 < backup <= last):
        return f"backup GPT header at {backup}, disk's last sector {last}"
    hdrs, ents = [], []
    for lba, alt in ((1, backup), (backup, 1)):
        name = "primary" if lba == 1 else "backup"
        h = gpt_header(disk, ss, lba)
        if h is None:
            return f"no {name} GPT header at sector {lba}"
        size = int.from_bytes(h[12:16], "little")
        if zlib.crc32(h[:16] + bytes(4) + h[20:size]) != int.from_bytes(h[16:20], "little"):
            return f"bad {name} GPT header CRC"
        my_lba, alt_lba, ents_lba = (int.from_bytes(h[o:o + 8], "little") for o in (24, 32, 72))
        if (my_lba, alt_lba) != (lba, alt):
            return f"{name} GPT header at {my_lba} with the other at {alt_lba}"
        n, esize = int.from_bytes(h[80:84], "little"), int.from_bytes(h[84:88], "little")
        if not 0 < n * esize <= 1 << 20:
            return f"{name} GPT has {n} entries of {esize} bytes"
        e = read_at(disk, ents_lba * ss, n * esize)
        if zlib.crc32(e) != int.from_bytes(h[88:92], "little"):
            return f"bad {name} GPT entries CRC"
        if lba == 1:
            # sfdisk writes a new GPT: entries at sector 2 (over anything
            # there, like an SoC's bootloader), attribute bits 3-47 dropped
            if ents_lba != 2:
                return f"primary GPT entries at sector {ents_lba}, sfdisk would move them to 2"
            for i in range(n):
                attrs = int.from_bytes(e[i * esize + 48:i * esize + 56], "little")
                if attrs & ((1 << 48) - 8):
                    return f"GPT entry {i + 1} has attribute bits 3-47 set ({attrs:#x}), which sfdisk would drop"
        hdrs.append(h[40:72] + h[80:92])  # usable LBAs, disk GUID, entries' format and CRC
        ents.append(e)
    if hdrs[0] != hdrs[1] or ents[0] != ents[1]:
        return "primary and backup GPT differ"
    return None


def gpt_problem(part, at_end):
    """check_gpt, and sector 0 must be a plain protective MBR: sfdisk writes a
    new one, losing a hybrid MBR's entries and the protective entry's boot
    flag (parted's pmbr_boot, which some BIOSes need)."""
    entries = mbr_entries(part.disk)
    if [t for _, t in entries] != [0xEE]:
        types = " ".join(f"{t:#04x}" for _, t in entries)
        return f"hybrid or odd protective MBR: types {types}"
    if entries[0][0]:
        return "the protective MBR has the boot flag (pmbr_boot), which sfdisk would clear"
    return check_gpt(part.disk, part.ss, part.disk_bytes, at_end)


def check_table(part):
    """The table on disk: GPT or MBR primary, as the kernel sees it. Sets
    part.before, .start, .size, .fixed."""
    before = read_table(part.disk)
    if before is None:
        raise Skip(f"{part.disk} has no partition table sfdisk reads")
    pt = before["partitiontable"]
    if pt.get("label") not in ("gpt", "dos"):
        raise Skip(f"{part.disk} has a {pt.get('label')} partition table")
    if pt.get("sectorsize") != part.ss:
        raise Fail(f"sector size: sfdisk {pt.get('sectorsize')}, kernel {part.ss}")
    if pt["label"] == "gpt" and (err := gpt_problem(part, at_end=False)):
        raise Skip(f"{part.disk}: {err}")
    parts = pt["partitions"]
    mine = [p for p in parts if p["node"] == part.dev]
    if len(mine) != 1:
        raise Fail(f"{part.dev} isn't in sfdisk's table once")
    start, size = num(mine[0]["start"]), num(mine[0]["size"])
    if pt["label"] == "dos" and (part.partn > 4 or any(
            p["type"].lower() in ("5", "f", "85") for p in parts)):
        raise Skip(f"{part.disk} has extended MBR partitions")
    # Path, start and size in bytes (lsblk's START is in 512-byte sectors)
    kernel = sorted((c["path"], num(c["start"]) * 512, num(c["size"]))
                    for c in part.kernel["blockdevices"][0].get("children", [])
                    if c.get("type") == "part")
    on_disk = sorted((p["node"], num(p["start"]) * part.ss, num(p["size"]) * part.ss)
                     for p in parts)
    if kernel != on_disk:
        raise Fail(f"the kernel's partitions of {part.disk} differ from the table on disk (reboot?)")
    others = [(num(p["start"]), num(p["size"])) for p in parts if p is not mine[0]]
    if any(s < start + size and start < s + n for s, n in others):
        raise Skip(f"it overlaps another partition on {part.disk}")
    reserved = None
    if pt["label"] == "gpt":
        # sfdisk would move the last usable sector to just before the backup
        # entries, and zpool online -e a whole-disk vdev's partition 9 past
        # it: space declared reserved after it would be lost
        h = gpt_header(part.disk, part.ss, 1)  # gpt_problem checked it
        if h is None:
            raise Fail(f"{part.disk}: no primary GPT header")
        alt, last_usable = (int.from_bytes(h[o:o + 8], "little") for o in (32, 48))
        std = alt - 1 - gpt_entry_sectors(part.disk, part.ss)
        if last_usable != std:
            reserved = (f"{part.disk}: GPT's last usable sector is {last_usable}, not {std}: "
                        "the space after it is reserved")
    part.before, part.start, part.size = before, start, size
    part.fixed = (f"not the last partition on {part.disk}" if any(s > start for s, _ in others)
                  else reserved)


def free_after(part):
    """Bytes after part that it could grow into: up to the disk's end, or
    for GPT the last usable sector once the backup is there."""
    end = part.disk_bytes // part.ss
    if part.before["partitiontable"]["label"] == "gpt":
        end -= 1 + gpt_entry_sectors(part.disk, part.ss)
    else:
        end = min(end, 1 << 32)  # MBR's last sector is 2^32 - 1
    return max(0, end - part.start - part.size) * part.ss


def plan_size(part):
    """New size in sectors: up to the last usable sector, MiB-aligned, or
    None if it can't grow by MIN_GROW."""
    free = free_after(part)
    align = max(1, (1 << 20) // part.ss)
    new = (part.size + free // part.ss) // align * align
    grow = (new - part.size) * part.ss
    if grow < MIN_GROW:
        say(f"  can't grow: {gib(free)} free after it")
        return None
    say(f"  grows by {gib(grow)} to {gib(new * part.ss)}, start sector {part.start} stays")
    return new


@contextlib.contextmanager
def no_interrupts():
    """SIGTERM, SIGINT and SIGHUP wait (in sfdisk and partx too: they inherit
    the mask), so a stop or shutdown can't kill a table write halfway or skip
    a restore. SIGKILL can, after systemd's stop timeout."""
    sigs = {signal.SIGTERM, signal.SIGINT, signal.SIGHUP}
    old = signal.pthread_sigmask(signal.SIG_BLOCK, sigs)
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, old)


@contextlib.contextmanager
def disk_lock(disk):
    """The disk's exclusive BSD lock, which keeps udev and other partition
    editors that honour it off (https://systemd.io/BLOCK_DEVICE_LOCKING/)."""
    with open(disk, "rb") as f:
        deadline = time.monotonic() + LOCK_WAIT
        while True:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() > deadline:
                    raise Fail(f"{disk} stayed locked for {LOCK_WAIT}s") from None
                time.sleep(0.5)
        yield


def new_table(part, new):
    """(old, new) sfdisk --dump text: the current table, which must still be
    the one checked, and it with the new size. Call with the disk locked:
    checks made before taking the lock are repeated. $dev's line must start
    with "$dev : start= S, size= A,": only A changes. GPT: neither has
    last-lba, so sfdisk puts the backup table at the disk's end and the last
    usable sector just before it, restoring the old one too (check_table made
    sure the old last-lba was that, for the old end)."""
    dump = run("sfdisk", "--dump", "--", part.disk).stdout
    if read_table(part.disk) != part.before:
        raise Fail(f"{part.disk}'s partition table changed meanwhile")
    if part.before["partitiontable"]["label"] == "gpt" and (err := gpt_problem(part, at_end=False)):
        raise Fail(f"{part.disk} changed meanwhile: {err}")
    line_re = re.compile(rf"{re.escape(part.dev)} : start= *(\d+), size= *(\d+)(,.*)")
    old, lines, found = [], [], 0
    for line in dump.splitlines():
        if line.startswith("last-lba:"):
            continue
        old.append(line)
        if line.startswith(f"{part.dev} : "):
            m = line_re.fullmatch(line)
            if not m or int(m.group(1)) != part.start or int(m.group(2)) != part.size:
                raise Fail(f"unexpected sfdisk --dump line: {line}")
            line = f"{part.dev} : start={part.start}, size={new}{m.group(3)}"
            found += 1
        lines.append(line)
    if found != 1:
        raise Fail(f"{part.dev} isn't in sfdisk --dump once")
    return "\n".join(old) + "\n", "\n".join(lines) + "\n"


def write_sfdisk(disk, dump):
    """Writes dump to disk, not telling the kernel or wiping any signature
    (like a ZFS label or a filesystem's superblock). No --force: it'd drop
    last-lba (and --no-reread skips the disk-in-use check it overrides). Call
    with the disk locked."""
    p = run("sfdisk", "--no-reread", "--no-tell-kernel", "--wipe", "never",
            "--wipe-partitions", "never", "-q", "--", disk, input=dump, check=False)
    indent(p.stdout + p.stderr, "    sfdisk: ")
    return p.returncode


def check_written(part, new, restored=False):
    """grown, unchanged or bad: the table on disk vs part.before. A GPT's two
    copies must match too: at both ends of the disk if grown or restored
    (sfdisk moves the backup there, over any it left there before failing),
    else maybe still at the disk's old end."""
    after = read_table(part.disk)
    if after is None:
        return "bad"
    a, b = after["partitiontable"], part.before["partitiontable"]
    meta = lambda t: {k: v for k, v in t.items() if k not in ("partitions", "lastlba")}
    same = [dict(p, size=part.size) if p["node"] == part.dev else p for p in a["partitions"]]
    if meta(a) != meta(b) or same != b["partitions"]:
        return "bad"
    # Same partitions but for part's size: part is there once
    size = next(p["size"] for p in a["partitions"] if p["node"] == part.dev)
    result = {new: "grown", part.size: "unchanged"}.get(size, "bad")
    if result == "bad" or a["label"] != "gpt":
        return result
    if err := gpt_problem(part, at_end=result == "grown" or restored):
        say(f"  ERROR: {err}")
        return "bad"
    # With the backup at the disk's end (moved there by sfdisk), the last
    # usable sector is sfdisk's default, just before its entries; else the
    # old one. check_table made sure the old one was the default too.
    last = part.disk_bytes // part.ss - 1
    primary = gpt_header(part.disk, part.ss, 1)  # check_gpt found it
    if primary is None:
        return "bad"
    if int.from_bytes(primary[32:40], "little") == last:
        want = last - 1 - gpt_entry_sectors(part.disk, part.ss)
    else:
        want = b.get("lastlba")
    if a.get("lastlba") != want:
        say(f"  ERROR: GPT's last usable sector is {a.get('lastlba')}, not {want}")
        return "bad"
    return result


def write_table(part, old, new_dump, new):
    """Saves the old table, writes the new one and checks it: else restores
    the old one. Call with the disk locked."""
    backup = BACKUP_DIR / f"{Path(part.disk).name}-{time.strftime('%Y%m%d-%H%M%S')}.sfdisk"
    try:
        BACKUP_DIR.mkdir(parents=True, exist_ok=True)
        backup.write_text(old)
    except OSError as e:
        raise Fail(f"can't save the table in {backup}: {e}") from None
    say(f"  old table, saved in {backup} (restore: sfdisk --no-reread {part.disk} <{backup}):")
    indent(old)

    rc = None
    try:
        rc = write_sfdisk(part.disk, new_dump)
        result = check_written(part, new)
    except Exception as e:  # whatever happened, check and restore below
        say(f"  ERROR: {e!r}")
        result = "bad"
    if result == "grown" and rc == 0:
        return
    # Even if it reads unchanged: sfdisk writes GPT's backup first, and may
    # have left a new one at the disk's end. The kernel and the filesystems
    # still use the old table.
    say(f"  ERROR: sfdisk exit {rc}, table {result}: restoring the old one")
    try:
        restored = (write_sfdisk(part.disk, old) == 0
                    and check_written(part, new, restored=True) == "unchanged")
    except Exception:
        restored = False
    if restored:
        say("  restored the old table")
        raise Fail("the partition wasn't grown")
    raise Fail(f"RESTORING FAILED: before rebooting, run: sfdisk --no-reread {part.disk} <{backup}")


def zero_end(part, new):
    """Zeroes part's new last END_LABELS bytes, still free space (OpenZFS
    #16144). Call with the disk locked and the table checked."""
    old_end, end = (part.start + part.size) * part.ss, (part.start + new) * part.ss
    off = end - END_LABELS
    if part.fixed or off < old_end or end > old_end + free_after(part):
        raise Fail(f"won't zero {part.disk} at {off}: outside the space it grows into")
    if part.before["partitiontable"]["label"] == "gpt":  # the backup, maybe at the disk's old end
        h = gpt_header(part.disk, part.ss, 1)
        alt = int.from_bytes(h[32:40], "little") if h else 0
        b = gpt_header(part.disk, part.ss, alt) if alt else None
        if b is None:
            raise Fail(f"{part.disk}: no GPT headers")
        ents = int.from_bytes(b[72:80], "little")
        lo = min(alt, ents) * part.ss
        hi = max(alt + 1, ents + gpt_entry_sectors(part.disk, part.ss)) * part.ss
        if off < hi and lo < end:
            raise Fail(f"won't zero {part.disk} at {off}: the backup GPT is there")
    with open(part.disk, "r+b") as f:
        f.seek(off)
        f.write(bytes(END_LABELS))
        f.flush()
        os.fsync(f.fileno())
    did(f"  zeroed bytes {off}-{end - 1} of {part.disk}, its new last 512 KiB")


def tell_kernel(part, new):
    """Gives the kernel the new size, for ZFS, resize2fs or xfs_growfs."""
    if run("partx", "--update", "--nr", str(part.partn), "--", part.disk, check=False).returncode:
        raise Fail("partx failed: the new table is on disk, reboot to expand (ZFS: by hand)")
    d = run_json("lsblk", "-J", "-b", "-d", "-o", "START,SIZE", "--", part.dev)["blockdevices"][0]
    if (num(d.get("start")) * 512, num(d.get("size"))) != (part.start * part.ss, new * part.ss):
        raise Fail("the kernel doesn't see the new size: reboot to expand (ZFS: by hand)")
    did("  grew the partition")


def grow(t, resize):
    """Grows t's partition, then t: a Vdev or RootFs."""
    t.check()
    part = find_partition(t.path)
    t.check_label(part)
    check_table(part)
    new = None if part.fixed else plan_size(part)
    if new is None:
        # Already grown, e.g. when expanding failed before: no table change,
        # so part.fixed doesn't matter
        unused = t.unused(part)
        if unused < MIN_GROW:
            if part.fixed:
                raise Skip(part.fixed)
            return
        say(f"  {part.fixed + ', ' if part.fixed else ''}but {gib(unused)} of it is unused")
        if isinstance(t, Vdev):  # whole-disk, or grown elsewhere: old labels may be at its end
            raise Skip("bigger than the pool, but not grown here: expand it by hand")
        if not resize:
            say(f"  dry run: would {t.expansion()}")
            return
        with disk_lock(part.disk):
            t.expand()
        return
    # One lock from the last check of the table to the kernel getting it
    with disk_lock(part.disk):
        t.check_size(part, new)
        old, new_dump = new_table(part, new)
        if not resize:
            say(f"  dry run: would grow it, then {t.expansion()}")
            return
        with no_interrupts():
            if isinstance(t, Vdev):
                zero_end(part, new)
            write_table(part, old, new_dump, new)
            tell_kernel(part, new)
        t.expand()


def main():
    ap = argparse.ArgumentParser(prog="auto-resize-disk", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--resize", action="store_true",
                    help="grow partitions, pools and filesystems")
    ap.add_argument("-q", "--quiet", action="store_true",
                    help="print only what it changed or failed on")
    args = ap.parse_args()
    global QUIET
    QUIET = args.quiet

    if os.geteuid() != 0:
        sys.exit("auto-resize-disk: needs root")
    missing = [t for t in TOOLS if not shutil.which(t)]
    if missing:
        sys.exit(f"auto-resize-disk: not found: {' '.join(missing)}")
    lock = open(LOCK, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("auto-resize-disk: already running")

    failed = False
    targets = []
    for kind, find in (("ZFS", zfs_vdevs), ("/", root_fs)):
        ok = False
        try:
            targets += find()
            ok = True
        except Fail as e:
            say(f"ERROR: {kind}: {e}")
        except Exception as e:  # unexpected output
            say(f"ERROR: {kind}: {e!r}")
        failed |= not ok
        flush(not ok)
    if not targets:
        say("no ZFS vdevs, and / isn't ext4 or XFS")
        flush(False)
    for t in targets:
        say(f"{t}:")
        ok = False
        try:
            grow(t, args.resize)
            ok = True
        except Skip as e:
            say(f"  left alone: {e}")
            ok = True
        except Fail as e:
            say(f"  ERROR: {e}")
        except Exception as e:  # unexpected output: write_table handles its own
            say(f"  ERROR: {e!r}")
        failed |= not ok
        flush(not ok)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
