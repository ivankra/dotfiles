#!/usr/bin/python3
"""Picks chronyd's clock source at every chrony start.

In a VM: the host's clock (PTP; or the RTC with chrony 4.7+, automatic under
Apple Virtualization, else AUTO_CHRONY_RTC=yes), with NTP as the fallback
and makestep 1 -1, in /run/auto-chrony/chrony.conf. Elsewhere, or if
Debian's config has its own source policy (prefer, require or trust on a
source, in any file it reads): Debian's config.
AUTO_CHRONY=no in /etc/default/auto-chrony turns it off.

--stopped after chronyd stops: what it failed with is skipped till reboot
or --reset. Never fails chronyd's start. Design: auto-chrony.md.
"""

import argparse
import fcntl
import glob
import os
import shlex
import struct
import subprocess
import sys
import tempfile

RUN = "/run/auto-chrony"
CONF = f"{RUN}/chrony.conf"
ENV = f"{RUN}/chrony.env"
SOURCE = f"{RUN}/source"  # the host source in use: what --stopped blames
FAILED = f"{RUN}/failed"  # what chronyd failed with, one a line: host sources, or
OURS = "config"           # our config itself, when it failed with no host source

DEBIAN_CONF = "/etc/chrony/chrony.conf"
DEBIAN_DEFAULTS = "/etc/default/chrony"
DEFAULTS = "/etc/default/auto-chrony"
POOL = "pool 2.debian.pool.ntp.org iburst"
MAXPOLL = 6  # 2^6 = 64 s

# When Debian's chrony.conf can't be read
BASE = """\
keyfile /etc/chrony/chrony.keys
driftfile /var/lib/chrony/chrony.drift
ntsdumpdir /var/lib/chrony
logdir /var/log/chrony
maxupdateskew 100.0
leapseclist /usr/share/zoneinfo/leap-seconds.list
"""

SOURCES = {"pool", "server", "peer", "refclock"}
# Left out of Debian's config in VMs: sources, what the RTC driver can't
# work with, makestep (ours), and whatever could bring those back
DROP = SOURCES | {"sourcedir", "rtcsync", "rtcfile", "rtcdevice", "rtconutc",
                  "rtcautotrim", "makestep", "confdir", "include"}
POLL_OPTS = {"minpoll", "maxpoll"}  # take a value
# NTP options that would override the host's clock: the admin's own policy,
# so we keep out. noselect only restricts, and is kept
POLICY_OPTS = {"prefer", "require", "trust"}

PHC_NAMES = {"KVM virtual PTP", "hyperv", "ptp_vmw"}  # /sys/class/ptp/*/clock_name
RTC = "/dev/rtc0"
RTC_AUTO = {"apple"}  # systemd-detect-virt: RTC known to follow the host

# _IOW('=', 5, struct ptp_sys_offset): n_samples, rsv[3], ts[2 * 25 + 1]
PTP_SYS_OFFSET = 0x40000000 | (832 << 16) | (ord("=") << 8) | 5
# _IOR('p', 0x09, struct rtc_time): 9 ints
RTC_RD_TIME = 0x80000000 | (36 << 16) | (ord("p") << 8) | 0x09

# The ansible setup this replaces (roles/debian/tasks/time.yml): its
# chrony.conf, replaced only if unchanged
LEGACY_CONF = """\
confdir /etc/chrony/conf.d
sourcedir /run/chrony-dhcp
sourcedir /etc/chrony/sources.d
keyfile /etc/chrony/chrony.keys
driftfile /var/lib/chrony/chrony.drift
ntsdumpdir /var/lib/chrony
logdir /var/log/chrony
maxupdateskew 100.0
leapsectz right/UTC
# Step the clock on >1s delta, unlimited (-1) number of times.
# Useful in VMs as each suspend/resume will cause the clock to drift.
makestep 1 -1
cmdport 0
noclientlog
"""
LEGACY_SOURCE = "/etc/chrony/conf.d/source.conf"
LEGACY_FILES = [
    "/etc/chrony/chrony-conf.sh",
    "/etc/systemd/system/multi-user.target.wants/chrony-conf.service",
    "/etc/systemd/system/chrony-conf.service",
    "/lib/systemd/system/chrony.service.d/restart.conf",
]
VENDOR_CONF = "/usr/share/chrony/chrony.conf"
MODULES = "/etc/modules"


def say(msg):
    print(f"auto-chrony: {msg}", file=sys.stderr, flush=True)


def read(path):
    """path's text, or None if it can't be read."""
    try:
        with open(path) as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def run(*cmd, env=None):
    """cmd's stdout stripped, or None if it can't run or fails."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    return p.stdout.strip() if p.returncode == 0 else None


def defaults(path, *names):
    """names' values from a defaults file, read as systemd's EnvironmentFile=
    does (assignments, never run), or None if it can't be read."""
    if not os.path.exists(path):
        return dict.fromkeys(names, "")
    text = read(path)
    if text is None:
        return None
    values = dict.fromkeys(names, "")
    for line in text.splitlines():
        line = line.strip()
        if not line or line[0] in "#;" or "=" not in line:
            continue
        key, value = (x.strip() for x in line.split("=", 1))
        if key in values:
            values[key] = env_value(value)
            if values[key] is None:
                return None
    return values


def env_value(v):
    """An EnvironmentFile= value as systemd reads it (systemd.exec(5)): quotes
    inside are kept, for $VAR's splitting on the command line. None for what
    this doesn't handle: an unclosed quote, a continued line."""
    if (len(v) - len(v.rstrip("\\"))) % 2:  # continued on the next line
        return None
    if v[:1] == "'":
        end = v.find("'", 1)
        return None if end < 0 or v[end + 1:].strip() else v[1:end]
    quoted = v[:1] == '"'
    out, i = [], int(quoted)
    while i < len(v):
        c = v[i]
        if c == "\\" and i + 1 < len(v):
            nxt = v[i + 1]
            # Unquoted, or before one of "\`$: just the next character
            out.append(nxt if not quoted or nxt in '"\\`$' else c + nxt)
            i += 2
            continue
        if quoted and c == '"':
            return None if v[i + 1:].strip() else "".join(out)
        out.append(c)
        i += 1
    return None if quoted else "".join(out)


def switch(name, value):
    """yes, no, or "" (unset: decide) for a setting's value."""
    v = value.strip().lower()
    for word, spellings in (("yes", ("yes", "true", "on", "1")),
                            ("no", ("no", "false", "off", "0"))):
        if v in spellings:
            return word
    if v:
        say(f"{name}={value}: not yes or no, ignored")
    return ""


def directives(text):
    """(directive, line) for text's non-comment lines."""
    for line in (text or "").splitlines():
        words = line.split()
        if words and words[0][0] not in "#%;!":
            yield words[0].lower(), line.strip()


def config_files(path, ignore=(), seen=None, sourcedirs=False):
    """path and what it pulls in (confdir, include, nested; with sourcedirs,
    sourcedir's .sources too), as [(path, text)]."""
    seen = set() if seen is None else seen
    text = read(path)
    if path in seen or path in ignore or text is None:
        return []
    seen.add(path)
    files = [(path, text)]
    for d, line in directives(text):
        args = line.split()[1:]
        found = []
        if d == "confdir":
            for dir_ in args:
                found += sorted(glob.glob(os.path.join(dir_, "*.conf")))
        elif d == "include" and args:
            found += sorted(glob.glob(args[0]))
        elif d == "sourcedir" and sourcedirs:
            for dir_ in args:
                found += sorted(glob.glob(os.path.join(dir_, "*.sources")))
        for f in found:
            files += config_files(f, ignore, seen, sourcedirs)
    return files


def has_source(ignore=()):
    """Whether Debian's config names a source that can set the clock: not
    noselect. sourcedir doesn't count: what's there may come and go (DHCP),
    and chronyd starts with no sources."""
    return any(d in SOURCES and "noselect" not in line.lower().split()
               for _, text in config_files(DEBIAN_CONF, ignore)
               for d, line in directives(text))


def ntp_line(line, notes):
    """A pool or server line, its poll options replaced by maxpoll 6."""
    words = line.split()
    out, i = words[:2], 2
    while i < len(words):
        if words[i].lower() in POLL_OPTS:
            notes.append(f"dropped {' '.join(words[i:i + 2])} from: {line}")
            i += 2
        else:
            out.append(words[i])
            i += 1
    return " ".join(out + [f"maxpoll {MAXPOLL}"])


def policy():
    """Where Debian's config, or anything it reads sources from, has a source
    with a POLICY_OPTS option, or None."""
    for path, text in config_files(DEBIAN_CONF, sourcedirs=True):
        for d, line in directives(text):
            if d in SOURCES and POLICY_OPTS & {w.lower() for w in line.split()[2:]}:
                return f"{path}: {line}"
    return None


def virt():
    """systemd-detect-virt --vm's answer, or None if not known to be a VM."""
    v = run("systemd-detect-virt", "--vm")
    return v if v and v != "none" else None


def chrony_47():
    """Whether chrony is 4.7 or later: the first with the RTC driver."""
    v = run("dpkg-query", "-W", "-f", "${Version}", "chrony")
    return bool(v) and run("dpkg", "--compare-versions", v, "ge", "4.7~") is not None


def answers(dev, request, buf):
    """None if dev opens read-only and answers ioctl request, as chronyd
    will use it; else why not."""
    try:
        fd = os.open(dev, os.O_RDONLY | os.O_CLOEXEC)
    except OSError as e:
        return f"can't open: {e.strerror}"
    try:
        fcntl.ioctl(fd, request, buf)
    except OSError as e:
        return f"doesn't answer: {e.strerror}"
    finally:
        os.close(fd)
    return None


def phcs():
    """[(source, device, refclock line)] for the host's PHCs, by sysfs name."""
    found = []
    for d in sorted(glob.glob("/sys/class/ptp/ptp*")):
        name = (read(f"{d}/clock_name") or "").strip()
        if name in PHC_NAMES:
            dev = f"/dev/{os.path.basename(d)}"
            found.append((f"phc {dev} ({name})", dev,
                          f"refclock PHC {dev} poll 2 prefer trust"))
    return found


def rtc_ok(vm, opt, notes):
    """Whether the RTC may be a source here, else why not in notes."""
    if opt == "no":
        notes.append("RTC: off (AUTO_CHRONY_RTC=no)")
        return False
    if opt != "yes" and vm not in RTC_AUTO:
        notes.append(f"RTC: not known to follow the host under {vm}: "
                     "AUTO_CHRONY_RTC=yes to use it")
        return False
    adjtime = (read("/etc/adjtime") or "").splitlines()
    if len(adjtime) >= 3 and adjtime[2].strip() == "LOCAL":
        notes.append("RTC: /etc/adjtime says it's in local time")
        return False
    if not chrony_47():
        notes.append("RTC: needs chrony 4.7 or later")
        return False
    return True


def host_source(vm, opt, failed, notes):
    """(source, line) for the best host source that answers, or None."""
    candidates = [(s, dev, line, PTP_SYS_OFFSET, struct.pack("I", 1) + bytes(828))
                  for s, dev, line in phcs()]
    if os.path.exists(RTC) and rtc_ok(vm, opt, notes):
        candidates.append((f"rtc {RTC}", RTC, f"refclock RTC {RTC}:utc poll -2 prefer trust",
                           RTC_RD_TIME, bytes(36)))
    for s, dev, line, request, buf in candidates:
        if s in failed:
            notes.append(f"{s}: chronyd failed with it, skipped till reboot or --reset")
            continue
        why = answers(dev, request, bytearray(buf))
        if why:
            notes.append(f"{s}: {why}")
            continue
        return s, line
    return None


def vm_config(vm, opt, failed, notes, text):
    """(config text, host source or None) for a VM, from Debian's text."""
    kept, ntp = [], []
    for d, line in directives(text):
        if d in ("pool", "server"):
            ntp.append(ntp_line(line, notes))
        elif d not in DROP:
            kept.append(line)
    if not ntp:
        ntp = [ntp_line(POOL, notes)]
    source = host_source(vm, opt, failed, notes)
    lines = [f"# Written by auto-chrony at every chrony start: under {vm}",
             f"# Debian's {DEBIAN_CONF}, without its sources and RTC settings"]
    lines += kept
    lines += ["", "# Step on any offset over 1 s, any number of times: each host sleep is one",
              "makestep 1 -1", ""]
    if source:
        lines += ["# The host's clock", source[1], "# NTP: only when the host's doesn't answer"]
    else:
        lines += ["# No host clock: NTP"]
    lines += ntp
    return "\n".join(lines) + "\n", source and source[0]


def write(path, text):
    """Writes path atomically."""
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp.")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def clear():
    """Back to Debian's config: removes what start wrote, keeps FAILED."""
    for path in (ENV, CONF, SOURCE):
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass


def env_line(daemon_opts):
    """chrony.env: Debian's DAEMON_OPTS as systemd had it, plus -f."""
    opts = f"{daemon_opts} -f {CONF}".strip()
    for c in '\\"`$':  # double-quoted: escaped, read back the same
        opts = opts.replace(c, "\\" + c)
    return f'DAEMON_OPTS="{opts}"\n'


def decide(vm, dry_run, notes):
    """(our config or None for Debian's, the host source or None, why)."""
    opts = defaults(DEFAULTS, "AUTO_CHRONY", "AUTO_CHRONY_RTC")
    if opts is None:
        notes.append(f"can't read {DEFAULTS}: ignored")
        opts = {}
    opts = {k: switch(k, opts.get(k, "")) for k in ("AUTO_CHRONY", "AUTO_CHRONY_RTC")}
    failed = set((read(FAILED) or "").splitlines())
    if opts["AUTO_CHRONY"] == "no":
        return None, None, "off (AUTO_CHRONY=no): Debian's config"
    if OURS in failed:
        return None, None, "chronyd failed with our config: Debian's, till reboot or --reset"
    if not vm:
        return None, None, "not a VM: Debian's config"
    own = policy()
    if own:
        return None, None, f"its own source policy, Debian's config: {own}"
    text = read(DEBIAN_CONF)
    if text is None:
        notes.append(f"can't read {DEBIAN_CONF}: built-in base")
    if not dry_run:
        run("modprobe", "-q", "ptp_kvm")
    conf, source = vm_config(vm, opts["AUTO_CHRONY_RTC"], failed, notes,
                             BASE if text is None else text)
    return conf, source, f"{vm}: {source or 'no host clock, NTP'}"


def start(dry_run, vm):
    """chronyd is about to start: writes its config, or clears it."""
    notes = []
    conf, source, why = decide(vm, dry_run, notes)
    env = None
    if conf:
        daemon = defaults(DEBIAN_DEFAULTS, "DAEMON_OPTS")
        if daemon is None:  # we'd lose its options, like -F 1
            raise RuntimeError(f"can't read DAEMON_OPTS from {DEBIAN_DEFAULTS}")
        env = env_line(daemon["DAEMON_OPTS"])

    for n in notes:
        say(n)
    say(why)
    if dry_run:
        if conf:
            print(f"# {ENV}\n{env}\n# {CONF}\n{conf}", end="")
        return
    if not conf:
        clear()
        return
    os.makedirs(RUN, mode=0o755, exist_ok=True)
    os.chmod(RUN, 0o755)
    write(CONF, conf)
    write(SOURCE, (source or "") + "\n")
    write(ENV, env)  # last: chronyd uses the config only once this is there


def stopped():
    """chronyd stopped: if it failed on our config, blames the host source
    it had, else the config itself."""
    result = os.environ.get("SERVICE_RESULT", "success")
    if result == "success" or not os.path.exists(ENV):
        return  # fine, or on Debian's config: not ours to fix
    blame = (read(SOURCE) or "").strip() or OURS
    failed = (read(FAILED) or "").splitlines()
    if blame not in failed:
        write(FAILED, "".join(f"{s}\n" for s in failed + [blame]))
    say(f"chronyd {result} with {blame}: skipped from now on, till reboot or --reset")


def reset():
    try:
        os.unlink(FAILED)
    except FileNotFoundError:
        pass


def migrate(dry_run):
    """Removes the ansible setup's leftovers, keeping a source configured."""
    def act(msg, f):
        say(f"would {msg}" if dry_run else msg)
        if not dry_run:
            f()

    text = read(DEBIAN_CONF)
    if text is not None and text.strip() == LEGACY_CONF.strip() and os.path.exists(VENDOR_CONF):
        # ucf skips a forced update if its recorded checksum matches
        env = dict(os.environ, UCF_FORCE_CONFFNEW="1", DEBIAN_FRONTEND="noninteractive")

        def restore():
            for cmd in (["ucf", "--purge", DEBIAN_CONF],
                        ["ucf", VENDOR_CONF, DEBIAN_CONF],
                        ["ucfr", "chrony", DEBIAN_CONF]):
                if run(*cmd, env=env) is None:
                    say(f"failed: {shlex.join(cmd)}")
                    return
        act(f"put Debian's {DEBIAN_CONF} back over ansible's", restore)
    for path in LEGACY_FILES:
        if os.path.lexists(path):
            act(f"remove {path}", lambda p=path: os.unlink(p))
    if os.path.exists(LEGACY_SOURCE):
        # After a dry run's restore, has_source still sees ansible's config
        if has_source(ignore=(LEGACY_SOURCE,)):
            act(f"remove {LEGACY_SOURCE}", lambda: os.unlink(LEGACY_SOURCE))
        else:
            say(f"kept {LEGACY_SOURCE}: {DEBIAN_CONF} has no other source")
    modules = (read(MODULES) or "").splitlines()
    if "ptp_kvm" in modules:
        new = "".join(l + "\n" for l in modules if l != "ptp_kvm")
        act(f"remove ptp_kvm from {MODULES}", lambda: write(MODULES, new))


def main():
    ap = argparse.ArgumentParser(prog="auto-chrony", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-n", "--dry-run", action="store_true",
                    help="show what it would write or do, change nothing "
                         "(doesn't load ptp_kvm)")
    ap.add_argument("--virt", metavar="NAME",
                    help="act as if systemd-detect-virt --vm said NAME (none: not a VM)")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--stopped", action="store_true",
                      help="chronyd stopped (ExecStopPost=): note a failed host source")
    mode.add_argument("--reset", action="store_true",
                      help="forget failed host sources")
    mode.add_argument("--migrate", action="store_true",
                      help="remove the ansible setup's leftovers")
    args = ap.parse_args()

    if not args.dry_run and os.geteuid() != 0:
        sys.exit("auto-chrony: needs root")
    if args.migrate:
        migrate(args.dry_run)
        return
    if args.dry_run and (args.stopped or args.reset):
        ap.error("-n only goes with starting or --migrate")
    try:
        if args.stopped:
            stopped()
        elif args.reset:
            reset()
        else:
            vm = virt() if args.virt is None else (None if args.virt == "none" else args.virt)
            start(args.dry_run, vm)
    except Exception as e:  # never fail chronyd's start or stop
        say(f"ERROR: {e!r}: chronyd gets Debian's config")
        if not args.dry_run:
            try:
                clear()
            except OSError:
                pass


if __name__ == "__main__":
    main()
