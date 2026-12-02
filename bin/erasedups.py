#!/bin/sh
''''exec "$(command -v python3 || echo python)" "$0" "$@" #'''

# Maintains deduped shared shell history for bash/zsh in ~/.history/:
# - ~/.history/{bash,zsh}.YYYYMM are the source of truth, shells append there,
#   we only erase adjacent duplicates there.
# - Keeps merged files in .erasedups.YYYYMM.{bash,zsh} in bash/zsh format for
#   the shell to load: sorted by time, merged across bash/zsh, fully deduped.
# - Current month's history is kept in a runtime dir instead of ~/.history
# - Prints the files for the shell to load (bash's, or with --zsh, zsh's).
# - Splits an old single ~/.history/zsh into monthly files, once.

import contextlib
import datetime
import errno
import fcntl
import os
import re
import stat
import sys
import time

HISTDIR = os.path.expanduser("~/.history")
MONTHS = 12
FORMATS = ("bash", "zsh")

TIMESTAMP_RE = re.compile(b"^#([0-9]+)$")             # bash: #<timestamp>
BASH_TS_LINE_RE = re.compile(b"^#[0-9]", re.M)        # what bash reads as one
ZSH_ENTRY_RE = re.compile(b"^: *([0-9]+):([0-9]+);")  # zsh: : <timestamp>:<elapsed>;
ZSH_META = 0x83
ZSH_IMETA_RE = re.compile(br"[\x00\x83-\xa2]")        # zsh's imeta(): NUL, Meta, tokens
# load_file()'s merged files, also while written (replace_file()'s .tmp)
MERGED_RE = re.compile(r"^\.erasedups\.[0-9]{6}\.(bash|zsh)(\.tmp)?\Z")


def zsh_unmetafy(s):
    if b"\x83" not in s:  # ZSH_META
        return s
    out, it = bytearray(), iter(bytearray(s))
    for c in it:
        if c == ZSH_META:
            c = next(it, 0x20) ^ 0x20
        out.append(c)
    return bytes(out)


def zsh_metafy(s):
    if not ZSH_IMETA_RE.search(s):
        return s
    out = bytearray()
    for c in bytearray(s):
        if c == 0 or ZSH_META <= c <= 0xa2:
            out.append(ZSH_META)
            c ^= 0x20
        out.append(c)
    return bytes(out)


def split_lines(data):
    """Lines with their \\n. Only at \\n: a \\r is part of a command."""
    lines = [line + b"\n" for line in data.split(b"\n")]
    lines[-1] = lines[-1][:-1]
    if not lines[-1]:
        lines.pop()
    return lines


def month_file(fmt, Y, m):
    return os.path.join(HISTDIR, "%s.%04d%02d" % (fmt, Y, m))


def parse(data, fmt):
    """History file contents, bash's or zsh's, as entries (timestamp,
    command, raw): timestamp None if there's none, command as plain bytes
    with lines joined by \\n, raw the entry's bytes in the file. The raws
    joined give data back."""
    lines = split_lines(data)
    entries = []

    if fmt == "zsh":
        # ": <timestamp>:<elapsed>;command", or without EXTENDED_HISTORY just
        # the command; metafied; a line ending in \ continues on the next one
        # (embedded newline)
        ts, raw, cmd = None, [], []
        for line in lines:
            if not raw:
                m = ZSH_ENTRY_RE.match(line)
                ts = int(m.group(1)) if m else None
                text = line[m.end():] if m else line
                if not m and text.startswith(b"\\:"):
                    text = text[1:]  # zsh's escape without EXTENDED_HISTORY
            else:
                text = line
            raw.append(line)
            text = text.rstrip(b"\n")
            if text.endswith(b"\\") and line.endswith(b"\n"):
                cmd.append(text[:-1])
                continue
            if text.endswith(b"\\ "):  # zsh's space after a final backslash
                text = text[:-1]
            cmd.append(text)
            entries.append((ts, zsh_unmetafy(b"\n".join(cmd)), b"".join(raw)))
            raw, cmd = [], []
        if raw:  # ends in a continuation line: cut short
            entries.append((ts, zsh_unmetafy(b"\n".join(cmd)), b"".join(raw)))
        return entries

    # bash: #<timestamp> line, then the command's line(s); without
    # timestamps, a line per entry
    ts, raw = None, []
    for line in lines + [None]:
        m = line is not None and TIMESTAMP_RE.match(line.rstrip(b"\n"))
        if line is not None and not m and ts is not None:
            raw.append(line)
            continue
        if raw:
            body = b"".join(raw[1:] if ts is not None else raw)
            if body.endswith(b"\n"):
                body = body[:-1]
            entries.append((ts, body, b"".join(raw)))
        if line is None:
            break
        ts = int(m.group(1)) if m else None
        raw = [line]
    return entries


def fill_timestamps(fmt, entries, default):
    """Gives entries without a timestamp the previous entry's (the first
    timestamp, at the start; default if none), also in raw."""
    known = [ts for ts, cmd, raw in entries if ts is not None]
    prev = known[0] if known else int(default)
    out = []
    for ts, cmd, raw in entries:
        if ts is None:
            ts = prev
            if fmt == "zsh":
                if raw.startswith(b"\\:"):
                    raw = raw[1:]  # zsh's escape, not needed with a timestamp
                raw = b": " + str(ts).encode() + b":0;" + raw
            else:
                raw = b"#" + str(ts).encode() + b"\n" + raw
        prev = ts
        out.append((ts, cmd, raw))
    return out


def latest(entries):
    """Index of each command's latest entry: last of the newest timestamp.
    For merged files."""
    best = {}
    for i, (ts, cmd, _) in enumerate(entries):
        j = best.get(cmd)
        if j is None or ts >= entries[j][0]:
            best[cmd] = i
    return best


def lock():
    """One run at a time: shells started together would write the same files.
    Released on close."""
    f = open(os.path.join(HISTDIR, ".erasedups.lock"), "a")
    fcntl.flock(f, fcntl.LOCK_EX)
    return f


@contextlib.contextmanager
def zsh_lock(path, fmt):
    """zsh's lock on its history file, taken as zsh takes it to write:
    path.LOCK made atomically, stale after 10s. None on bash's files: bash
    has none. Waits up to 2s, then goes on without it. Yields whether held
    (or none needed)."""
    lockfile, zsh, held = path + ".LOCK", fmt == "zsh", False
    deadline = time.time() + 2
    while zsh and time.time() < deadline:
        try:
            os.close(os.open(lockfile, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
            held = True
            break
        except OSError as e:
            if e.errno != errno.EEXIST:  # e.g. read-only dir: can't ever
                break
        try:
            if time.time() - os.lstat(lockfile).st_mtime > 10:
                os.remove(lockfile)  # stale
                continue
        except OSError:
            pass
        time.sleep(0.05)
    try:
        yield held or not zsh
    finally:
        if held:
            try:
                os.remove(lockfile)
            except OSError:
                pass


def replace_file(path, chunks, mode):
    """Writes path anew via path.tmp, moved over it: readers see the old or
    the new one. Call under lock()."""
    tmp = path + ".tmp"
    try:
        os.remove(tmp)  # left by an interrupted run, maybe read-only
    except OSError:
        pass
    with open(tmp, "wb") as out:
        out.writelines(chunks)
    os.chmod(tmp, mode)
    os.rename(tmp, path)


def drop_adjacent(entries):
    """entries' raws without adjacent duplicates, keeping the first, but the
    last one as is: it may still be being written. None if there are none."""
    history = entries[:-1]
    kept = [raw for i, (ts, cmd, raw) in enumerate(history)
            if i == 0 or cmd != history[i - 1][1]]
    if len(kept) == len(history):
        return None
    return kept + [entries[-1][2]]


def process_file(filename, fmt):
    """Erases adjacent duplicates in filename, a regular file. False if not
    done (zsh's lock busy)."""
    with open(filename, "rb") as f:  # common case: none, no locks needed
        if drop_adjacent(parse(f.read(), fmt)) is None:
            return True
    with lock(), zsh_lock(filename, fmt) as locked:
        if not locked:
            return False  # next run
        # Kept open past the rename: bash appends without a lock, and late
        # appends to the old file are copied over.
        with open(filename, "rb") as f:
            entries = parse(f.read(), fmt)
            if any(ts is None for ts, cmd, raw in entries):
                raise Exception("Need history file with timestamps")
            kept = drop_adjacent(entries)
            if kept is None:
                return True
            kept.append(f.read())  # appended since our read
            replace_file(filename, kept, os.fstat(f.fileno()).st_mode & 0o777)
            rest = f.read()  # appended to the old file during the rename
            if rest:
                with open(filename, "ab") as out:
                    out.write(rest)
        return True


def migrate(fmt):
    """Splits a single history file, ~/.history/zsh (or bash), into monthly
    files by timestamp, then renames it to .migrated. Only if there are no
    monthly files yet: never merged into existing ones."""
    legacy = os.path.join(HISTDIR, fmt)
    monthly = re.compile(r"%s\.[0-9]{6}\Z" % fmt)

    def todo():
        return (os.path.isfile(legacy) and not os.path.islink(legacy) and
                not any(monthly.match(n) for n in os.listdir(HISTDIR)))

    if not todo():
        return
    with lock(), zsh_lock(legacy, fmt) as locked:
        if not locked or not todo():  # zsh writing it, or done meanwhile
            return
        with open(legacy, "rb") as f:
            data = f.read()
            mtime = os.fstat(f.fileno()).st_mtime
        months = {}
        for ts, _, raw in fill_timestamps(fmt, parse(data, fmt), mtime):
            if not raw.endswith(b"\n"):
                raw += b"\n"
            if fmt == "zsh" and raw.endswith(b"\\\n"):
                raw = raw[:-2] + b"\n"  # cut short: would continue on the next
            try:
                d = datetime.date.fromtimestamp(ts)
            except (ValueError, OverflowError, OSError):
                d = datetime.date.today()
            months.setdefault(month_file(fmt, d.year, d.month), []).append(raw)
        written = []
        try:
            for path, raws in sorted(months.items()):
                replace_file(path, raws, 0o600)
                written.append(path)
        except BaseException:  # Ctrl-C at shell startup too
            for path in written:  # all or nothing: else never done
                os.remove(path)
            raise
        os.rename(legacy, legacy + ".migrated")


def last_months(n):
    """The last n months as (year, month), oldest first, this one last"""
    today = datetime.date.today()
    return [(Y, m + 1) for Y, m in (
        divmod(today.year * 12 + today.month - 1 - i, 12)
        for i in reversed(range(n)))]


def process_shell(fmt):
    """Splits fmt's old single file (migrate()), erases adjacent duplicates
    in its files of the last MONTHS months"""
    try:
        migrate(fmt)
    except Exception:
        pass

    # Still writeable ones, then marked read-only: done. But this month's and
    # last month's not yet: shells may still append to them (shells started
    # last month too, till their next prompt). Links (e.g. to /dev/null) are
    # left as they are.
    paths = [month_file(fmt, Y, m) for Y, m in last_months(MONTHS)]
    for path in paths:
        try:
            st = os.lstat(path)
            if st.st_mode & 0o222 and stat.S_ISREG(st.st_mode):
                if process_file(path, fmt):  # else: next run
                    os.chmod(path, 0o600 if path in paths[-2:] else 0o400)
        except Exception:
            pass


def runtime_dir():
    """Our private dir for files not worth keeping: in XDG_RUNTIME_DIR (tmpfs),
    else TMPDIR (macOS: per user), else /tmp. None if unusable."""
    base = (os.environ.get("XDG_RUNTIME_DIR") or os.environ.get("TMPDIR") or
            "/tmp")
    path = os.path.join(base, "erasedups-%d" % os.getuid())
    try:
        os.mkdir(path, 0o700)
    except OSError:
        pass
    try:
        st = os.lstat(path)
    except OSError:
        return None
    if (not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or
            st.st_mode & 0o077):
        return None  # someone else's, in a shared /tmp
    return path


def load_file(Y, m, fmt, outdir):
    """What fmt's shell loads for month Y-m, and its sources: if any (and an
    outdir), outdir/.erasedups.YYYYMM.<fmt>, else its own file"""
    srcs = [(month_file(f, Y, m), f) for f in FORMATS
            if os.path.isfile(month_file(f, Y, m))]
    if outdir is None or not srcs:
        return month_file(fmt, Y, m), []
    return os.path.join(outdir, ".erasedups.%04d%02d.%s" % (Y, m, fmt)), srcs


def update(out, srcs, fmt):
    """Writes out from srcs, interleaved by time, without duplicates (keeping
    the latest), unless up to date: out's mtime is that of the newest of
    them when written."""
    stamp = max(os.stat(path).st_mtime for path, _ in srcs)
    try:
        if abs(os.stat(out).st_mtime - stamp) < 1:
            return  # common case
    except OSError:
        pass
    entries = []
    for path, f in srcs:
        with open(path, "rb") as fh:
            entries.extend(fill_timestamps(f, parse(fh.read(), f), 0))
    entries.sort(key=lambda e: e[0])  # stable: same second keeps file order
    last = latest(entries)
    replace_file(out, (format_entry(fmt, ts, cmd, raw)
                       for i, (ts, cmd, raw) in enumerate(entries)
                       if last[cmd] == i and cmd.strip()), 0o600)
    if time.time() - stamp < 2:
        stamp = 1  # may change again within mtime's resolution: redo next run
    os.utime(out, (stamp, stamp))  # if not: redone next run


def format_entry(fmt, ts, cmd, raw):
    ts = str(ts).encode()
    if fmt == "zsh":
        cmd = zsh_metafy(cmd).replace(b"\n", b"\\\n")
        if cmd.endswith(b"\\"):
            cmd += b" "  # as zsh: else it continues on the next one
        m = ZSH_ENTRY_RE.match(raw)  # from zsh: keep its duration
        elapsed = m.group(2) if m else b"0"
        return b": " + ts + b":" + elapsed + b";" + cmd + b"\n"
    if BASH_TS_LINE_RE.search(cmd) or b"\0" in cmd:  # bash would split, cut it
        return b""
    return b"#" + ts + b"\n" + cmd + b"\n"


def main():
    if not (os.path.isdir(HISTDIR) and os.access(HISTDIR, os.W_OK)):
        return  # history off, as the shells see it
    try:
        os.chmod(HISTDIR, 0o700)  # as the shells create it; old setups may not
    except OSError:
        pass
    for fmt in FORMATS:
        process_shell(fmt)

    fmt = "zsh" if sys.argv[1:] == ["--zsh"] else "bash"
    months = last_months(MONTHS)
    rundir = runtime_dir()  # this month's merged ones: change all the time
    files = [month_file(fmt, Y, m) for Y, m in months]  # ours if no merged
    try:
        with lock():
            keep = set()
            for i, (Y, m) in enumerate(months):
                outdir = rundir if i == len(months) - 1 else HISTDIR
                for f in FORMATS:
                    out, srcs = load_file(Y, m, f, outdir)
                    keep.add(out)
                    if f == fmt and srcs:
                        try:
                            update(out, srcs, fmt)
                            files[i] = out
                        except Exception:
                            pass  # e.g. disk full: ours alone
            # Not needed by either shell: older months', outdated ones,
            # leftover temporary ones
            for d in filter(None, (HISTDIR, rundir)):
                for name in os.listdir(d):
                    path = os.path.join(d, name)
                    if MERGED_RE.match(name) and path not in keep:
                        try:
                            os.remove(path)
                        except OSError:
                            pass
    except Exception:
        pass  # e.g. disk full: ours alone

    for path in files:
        if os.path.isfile(path):
            print(path)


if __name__ == "__main__":
    main()
