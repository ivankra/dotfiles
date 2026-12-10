#!/usr/bin/env python3
"""Dumps and loads macOS preferences in JSON format.

Usage:
  dump-defaults.py >FILE.json  dump this Mac's preferences
  dump-defaults.py <FILE.json  load them: writes only the keys given
  dump-defaults.py -d PATH     dump to FILE.json, a DIR or - (stdout)
  dump-defaults.py -l PATH     load from FILE.json, a DIR or - (stdin)
  dump-defaults.py -c FROM TO  convert between them

Formats, by path:
  DIR         DIR/<domain>.plist (XML), DIR/ByHost/<domain>.plist
  FILE.json   {"[ByHost/]domain/key/sub[0]/...": leaf}, one leaf per line,
              as plist2json -1 writes it (it and json2plist do all JSON here).
              Loading it merges dicts key by key, at every depth; arrays are
              replaced whole. Loading a DIR replaces each key whole.
  Hierarchical, to read:  json2plist -1 -b <FILE.json | plist2json

To find a setting's key: dump, change it, dump again, diff:
  dump-defaults.py -d before/; (change it); dump-defaults.py -d after/
  git diff --no-index before/ after/

How macOS stores preferences:
  Per domain: an app's bundle id, or NSGlobalDomain for all apps.
    ~/Library/Preferences/<domain>.plist
    ~/Library/Containers/<app>/Data/Library/Preferences/   sandboxed apps
    ~/Library/Preferences/ByHost/<domain>.<UUID>.plist     per machine
  cfprefsd caches them, writes files lazily: use `defaults`, not the files.
    defaults domains
    defaults read com.apple.dock [tilesize]
    defaults write com.apple.dock tilesize -int 48
      (or -bool -float -string -data -date -array -dict, or an XML fragment)
    defaults export com.apple.dock -        the whole domain as a plist
    defaults -currentHost ...               per-machine (ByHost) ones
  Quit an app before writing its keys, else it may write its own back.
  Some need a restart to see them, e.g. `killall Dock`."""

import argparse
import os
import plistlib
import stat
import subprocess
import sys

HOST = "ByHost/"  # prefix of per-machine (-currentHost) domains

# Prefs: {"[ByHost/]domain": {key: value}}


def domains():
    names = []
    for prefix, flag in (("", []), (HOST, ["-currentHost"])):
        out = subprocess.run(["defaults", *flag, "domains"], capture_output=True, text=True, check=True).stdout
        names += [prefix + d for d in ["NSGlobalDomain", *out.strip().split(", ")] if d]
    return sorted(names)


def defaults(verb, domain, **kw):
    """Runs `defaults [-currentHost] VERB DOMAIN -` for "[ByHost/]domain"."""
    flag = ["-currentHost"] if domain.startswith(HOST) else []
    return subprocess.run(["defaults", *flag, verb, domain.removeprefix(HOST), "-"],
                          capture_output=True, check=True, **kw).stdout


def read_mac():
    prefs = {}
    for d in domains():
        try:
            prefs[d] = plistlib.loads(defaults("export", d))
        except Exception as e:
            print(f"{d}: skipped ({e})", file=sys.stderr)
    return prefs


def write_mac(prefs, deep=False):
    """Sets the keys given, with deep their dicts' keys at every depth:
    each domain exported, updated, imported back."""
    known = set(domains())
    for domain, p in sorted(prefs.items()):
        old = plistlib.loads(defaults("export", domain)) if domain in known else {}
        new = merge(old, p) if deep else old | p
        defaults("import", domain, input=plistlib.dumps(new, fmt=plistlib.FMT_BINARY))


def merge(old, new):
    r = dict(old)
    for k, v in new.items():
        r[k] = merge(r[k], v) if isinstance(v, dict) and isinstance(r.get(k), dict) else v
    return r


def read_dir(path):
    prefs = {}
    for prefix in ("", HOST):
        sub = os.path.join(path, prefix)
        for f in sorted(os.listdir(sub)) if os.path.isdir(sub) else []:
            if f.endswith(".plist"):
                with open(os.path.join(sub, f), "rb") as fp:
                    prefs[prefix + f.removesuffix(".plist")] = plistlib.load(fp)
    return prefs


def write_dir(prefs, path):
    for domain, p in sorted(prefs.items()):
        try:
            data = plistlib.dumps(p, sort_keys=True)
        except (TypeError, ValueError) as e:  # a UID or control characters: XML can't hold them
            print(f"{domain}: skipped ({e})", file=sys.stderr)
            continue
        f = os.path.join(path, domain + ".plist")
        os.makedirs(os.path.dirname(f), exist_ok=True)
        with open(f, "wb") as fp:
            fp.write(data)


def tool(name, args, data):
    """Runs plist2json or json2plist: from this repo's bin/, else PATH."""
    exe = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "bin", name)
    try:
        r = subprocess.run([exe if os.access(exe, os.X_OK) else name, *args], input=data, stdout=subprocess.PIPE)
    except FileNotFoundError:
        sys.exit(f"dump-defaults.py: {name} not found: it's in ~/.dotfiles/bin")
    if r.returncode:
        sys.exit(r.returncode)  # it said why
    return r.stdout


def read_json(data):
    tree = plistlib.loads(tool("json2plist", ["-1", "-b"], data))
    if not isinstance(tree, dict):
        sys.exit("dump-defaults.py: the JSON's top level is not an object")
    prefs = {}
    for name, p in tree.items():
        byhost = name == "ByHost" and isinstance(p, dict)
        for domain, keys in [(HOST + d, x) for d, x in p.items()] if byhost else [(name, p)]:
            if not isinstance(keys, dict):
                sys.exit(f"dump-defaults.py: {domain}: not a domain's {{key: value}}")
            prefs[domain] = keys
    return prefs


def write_json(prefs):
    tree = {}
    for domain, p in prefs.items():
        if domain.startswith(HOST):
            tree.setdefault("ByHost", {})[domain.removeprefix(HOST)] = p
        else:
            tree[domain] = p
    return tool("plist2json", ["-1"], plistlib.dumps(tree, fmt=plistlib.FMT_BINARY))


def read(path):
    """From a DIR, FILE.json or - (stdin)."""
    if os.path.isdir(path):
        return read_dir(path)
    if path == "-":
        return read_json(sys.stdin.buffer.read())
    with open(path, "rb") as fp:
        return read_json(fp.read())


def write(prefs, path):
    """To FILE.json, - (stdout) or else a DIR."""
    if path == "-":
        sys.stdout.buffer.write(write_json(prefs))
    elif path.endswith(".json"):
        data = write_json(prefs)
        with open(path, "wb") as fp:
            fp.write(data)
    else:
        write_dir(prefs, path)


def redirected(f):
    """A pipe or a file, not a terminal or /dev/null."""
    mode = os.fstat(f.fileno()).st_mode
    return stat.S_ISFIFO(mode) or stat.S_ISREG(mode)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    op = ap.add_mutually_exclusive_group()
    op.add_argument("-d", "--dump", metavar="PATH", help="dump this Mac's prefs to PATH")
    op.add_argument("-l", "--load", metavar="PATH", help="write PATH's keys to this Mac's prefs")
    op.add_argument("-c", "--convert", nargs=2, metavar=("FROM", "TO"), help="convert between DIR and FILE.json")
    args = ap.parse_args()

    if args.dump:
        write(read_mac(), args.dump)
    elif args.load:
        write_mac(read(args.load), deep=not os.path.isdir(args.load))
    elif args.convert:
        write(read(args.convert[0]), args.convert[1])
    elif redirected(sys.stdin):
        write_mac(read("-"), deep=True)
    elif redirected(sys.stdout):
        write(read_mac(), "-")
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
