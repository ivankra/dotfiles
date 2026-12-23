#!/usr/bin/env python3
"""Replaces the disk of a live remote VM with a new raw image.

Usage: kexec-reflash.py <host, ssh://host:port or any ssh args> <raw image>

Runs via NixOS kexec installer:
  - Stage 1: runs itself on the host (needs python3 there) to check it and
    kexec into a NixOS installer in RAM. The disk isn't overwritten yet.
  - Stage 2: reconnects to NixOS installer over ssh, writes the image, verifies,
    reboots. If interrupted while writing, run again: it continues from stage 2.

Assumptions:
  - Reachable at its plain DHCP address over ssh: VPNs etc won't survive kexec
  - Root ssh with a key from /root/.ssh/authorized_keys
  - amd64/arm64 linux VM, one disk, 2 GB of RAM and free space in /root
  - Image can boot on this VM (arch, BIOS/UEFI, drivers)
  - python3, tar, gzip, cpio, access to github.com
"""

from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
import zlib
from dataclasses import asdict, dataclass
from pathlib import Path

INSTALLER_URL = (
    "https://github.com/nix-community/nixos-images/releases/download/"
    "nixos-26.11/nixos-kexec-installer-noninteractive-{arch}-linux.tar.gz"
)
# Files get replaced under the same tag: on mismatch, update from the release page
INSTALLER_SHA256 = {
    "x86_64": "837cf924d63c55e9bebd7c2a238713c3fef189806b71b2d20c7f3bd8195088b2",
    "aarch64": "294f23e8dc2e6aad0932257b7eeb0d3a8d3f96270fe06ed6f8d3e41a8b6b653c",
}
MIN_MB = 2048  # RAM, and free space in /root
BOOT_TIMEOUT = 600
SSH = [
    "ssh",
    "-lroot",
    "-oBatchMode=yes",
    "-oConnectTimeout=10",
    "-oServerAliveInterval=15",
    "-oControlMaster=no",
    "-oControlPath=none",
]
NOT_RAW = {
    b"QFI\xfb": "qcow2",
    b"KDMV": "vmdk",
    b"vhdxfile": "vhdx",
    b"conectix": "vhd",
    b"<<< ": "vdi",
}


class Error(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Error(message)


def show(command):
    print(f"+ {command}", flush=True)


def run(ssh, argv, check=True, **kwargs):
    """Returns stdout. ssh: command to reach the host, None to run locally."""
    command = [*ssh, shlex.join(argv)] if ssh else argv
    kwargs = {"stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE, **kwargs}
    result = subprocess.run(command, check=False, text=True, **kwargs)
    ssh_failed = ssh and result.returncode == 255
    require(not ssh_failed and (result.returncode == 0 or not check), f"failed: {shlex.join(argv)}")
    return (result.stdout or "").strip()


# Both stages {{{


@dataclass
class Host:
    name: str
    arch: str
    virt: str
    firmware: str
    macs: list[str]
    disk: str
    disk_size: int
    disk_users: list[str]  # mountpoints, LVM, RAID etc


def flatten(device):
    yield device
    for child in device.get("children", []):
        yield from flatten(child)


def inspect_host(ssh, image_size):
    virt = run(ssh, ["systemd-detect-virt", "--vm"], check=False)
    container = run(ssh, ["systemd-detect-virt", "--container"], check=False)
    require(virt not in ("", "none"), "not a VM")
    require(container == "none", f"is a container: {container}")

    columns = "NAME,TYPE,SIZE,RO,LOG-SEC,MOUNTPOINT"
    lsblk = json.loads(run(ssh, ["lsblk", "--json", "--bytes", "--output", columns]))
    disks = [
        d for d in lsblk["blockdevices"]
        if d["type"] == "disk" and int(d["size"]) > 0 and not re.match(r"loop|ram|zram|zd|fd", d["name"])
    ]
    require(len(disks) == 1, f"must have exactly one disk, found: {[d['name'] for d in disks]}")
    disk = disks[0]
    require(re.fullmatch(r"[a-z0-9]+", disk["name"]), f"unexpected disk name: {disk['name']}")
    path, size = f"/dev/{disk['name']}", int(disk["size"])
    require(disk["ro"] in (False, "0"), f"{path} is read-only")
    require(int(disk["log-sec"]) == 512, f"{path} has {disk['log-sec']}-byte sectors, expected 512")
    require(image_size <= size, f"image ({image_size} bytes) doesn't fit on {path} ({size} bytes)")

    list_macs = 'for i in /sys/class/net/*; do [ ! -e "$i/device" ] || cat "$i/address"; done'
    macs = sorted(run(ssh, ["sh", "-c", list_macs]).split())
    require(macs, "no network interfaces found")

    tree = list(flatten(disk))
    return Host(
        name=run(ssh, ["uname", "-n"]),
        arch=run(ssh, ["uname", "-m"]),
        virt=virt,
        firmware=run(ssh, ["sh", "-c", "[ -d /sys/firmware/efi ] && echo UEFI || echo BIOS"]),
        macs=macs,
        disk=path,
        disk_size=size,
        disk_users=[d["mountpoint"] for d in tree if d["mountpoint"]]
        + [d["type"] for d in tree if d["type"] not in ("disk", "part")],
    )


# }}}
# Stage 1, on the host {{{


def check_kexec():
    require(os.geteuid() == 0, "not root")
    require(platform.machine() in INSTALLER_SHA256, f"unsupported arch: {platform.machine()}")

    mem_mb = os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") >> 20
    free_mb = shutil.disk_usage("/root").free >> 20
    require(mem_mb >= MIN_MB, f"has {mem_mb} MB of RAM, needs {MIN_MB}")
    require(free_mb >= MIN_MB, f"has {free_mb} MB free in /root, needs {MIN_MB}")

    keys = Path("/root/.ssh/authorized_keys")
    has_keys = keys.exists() and re.search(r"^\s*[^#\s]", keys.read_text(), re.MULTILINE)
    require(has_keys, f"no keys in {keys}, would be locked out after kexec")

    disabled = Path("/proc/sys/kernel/kexec_load_disabled").read_text().strip()
    require(disabled == "0", "kexec is disabled")
    lockdown = Path("/sys/kernel/security/lockdown")
    require(not lockdown.exists() or "[none]" in lockdown.read_text(), "kernel lockdown is on")


def start_installer():
    directory = tempfile.mkdtemp(prefix="kexec.", dir="/root")
    try:
        url = INSTALLER_URL.format(arch=platform.machine())
        digest = hashlib.sha256()
        unpack = ["tar", "-xzf", "-", "-C", directory]
        show(f"{shlex.join(unpack)}  # from {url}")
        with urllib.request.urlopen(url, timeout=60) as response, subprocess.Popen(
            unpack, stdin=subprocess.PIPE
        ) as tar:
            while chunk := response.read(1 << 20):
                digest.update(chunk)
                tar.stdin.write(chunk)
        require(tar.returncode == 0, "can't unpack the installer")
        expected, actual = INSTALLER_SHA256[platform.machine()], digest.hexdigest()
        require(actual == expected, f"installer's sha256 is {actual}, expected {expected}")
        show(f"{directory}/kexec/run")
        run(None, [f"{directory}/kexec/run"], stdout=None)
    except BaseException:
        shutil.rmtree(directory, ignore_errors=True)
        raise


def on_host(action, image_size):
    host = inspect_host(None, int(image_size))
    check_kexec()
    if action == "kexec":
        start_installer()
    else:
        print(json.dumps(asdict(host)))


# }}}
# Local {{{


def check_image(path):
    require(path.is_file(), f"not a file: {path}")
    size = path.stat().st_size
    with path.open("rb") as image:
        header = image.read(520)
    for magic, kind in NOT_RAW.items():
        require(not header.startswith(magic), f"{path} is {kind}, need a raw disk image")
    is_disk = size % 512 == 0 and header[510:512] == b"\x55\xaa"
    require(is_disk, f"not a raw disk image, no MBR/GPT or odd size: {path}")
    return size, header[512:520] == b"EFI PART"


def confirm(host, target, image, image_size):
    print(f"Host:  {host.name} ({host.arch}, {host.virt}, {host.firmware})")
    print(f"Disk:  {host.disk}, {host.disk_size / 2**30:.1f} GiB")
    used = run(None, ["du", "-hL", str(image)]).split()[0]
    print(f"Image: {image}, {image_size / 2**30:.1f} GiB (du: {used})")
    print(f"\nALL DATA on {host.disk} of {target} WILL BE LOST.")
    require(sys.stdin.isatty(), "need a terminal to confirm")
    answer = input(f"Type the host's name ({host.name}) to continue: ")
    require(host.name and answer == host.name, "not confirmed, nothing changed")


def run_self(ssh, action, image_size, **kwargs):
    with open(__file__) as script:
        return run(ssh, ["python3", "-", "--on-host", action, str(image_size)], stdin=script, **kwargs)


def in_installer(ssh, **kwargs):
    os_release = run(ssh, ["cat", "/etc/os-release"], **kwargs).splitlines()
    return "ID=nixos" in os_release and run(ssh, ["stat", "-f", "-c", "%T", "/"], **kwargs) == "tmpfs"


def wait_for_installer(ssh):
    deadline = time.monotonic() + BOOT_TIMEOUT
    while time.monotonic() < deadline:
        time.sleep(5)
        try:
            if in_installer(ssh, stderr=subprocess.DEVNULL, timeout=60):
                return
        except (Error, subprocess.TimeoutExpired):
            pass
    raise Error("host didn't come back. Its disk was not overwritten: a hard reset boots the old OS")


def bash(script):
    show(script)
    return ["bash", "-c", f"set -eo pipefail; {script}"]


def run_script(ssh, script):
    return run(ssh, bash(script))


def discard(ssh, disk, image_size):
    """Returns whether the part of the disk to be written is all zeros now."""
    try:
        run_script(ssh, f"blkdiscard -f {disk}; blockdev --flushbufs {disk}")
        run(ssh, bash(f"cmp -n {image_size} {disk} /dev/zero"), stdout=None)
        return True
    except Error:
        return False  # discard isn't supported or doesn't zero


def write_image(ssh, image, image_size, disk, skip_zeros):
    """Returns whether the disk's checksum matches afterwards."""
    conv = "fsync,sparse" if skip_zeros else "fsync"
    script = f"gzip -dc | dd of={disk} bs=1M iflag=fullblock conv={conv} status=none"
    digest = hashlib.sha256()
    gzip = zlib.compressobj(level=1, wbits=31)
    sent = 0
    writer = subprocess.Popen([*ssh, shlex.join(bash(script))], stdin=subprocess.PIPE)
    try:
        with image.open("rb") as file, writer.stdin:
            while chunk := file.read(4 << 20):
                digest.update(chunk)
                writer.stdin.write(gzip.compress(chunk))
                sent += len(chunk)
                print(f"\r{sent * 100 // image_size}%", end="", flush=True)
            writer.stdin.write(gzip.flush())
    except BrokenPipeError:
        pass  # ssh exited early, with an error
    except BaseException:
        writer.kill()
        raise
    finally:
        writer.wait()
        print()
    require(writer.returncode == 0, "writing failed")
    require(sent == image_size, "the image changed while being written")

    print("Verifying...")
    actual = run_script(ssh, f"blockdev --flushbufs {disk}; head -c {image_size} {disk} | sha256sum")
    return actual.split()[0] == digest.hexdigest()


def stage1(ssh, target, image, image_size):
    old = Host(**json.loads(run_self(ssh, "check", image_size)))
    confirm(old, target, image, image_size)
    print("Downloading the installer on the host and starting it...")
    run_self(ssh, "kexec", image_size, stdout=None)
    print("Waiting for the host to come back...")
    wait_for_installer(ssh)
    new = inspect_host(ssh, image_size)
    same = (new.disk_size, new.macs) == (old.disk_size, old.macs)
    require(same, "host now has a different disk or network, not writing")
    return new


def stage2(ssh, disk, image, image_size, is_gpt):
    print(f"Running on the host, via {shlex.join(ssh)}:")
    try:
        skip_zeros = discard(ssh, disk, image_size)
        print(f"Writing to {disk}{', skipping zeros' if skip_zeros else ''}...")
        ok = write_image(ssh, image, image_size, disk, skip_zeros)
        if not ok and skip_zeros:
            print("Checksum mismatch, writing again with zeros...")
            ok = write_image(ssh, image, image_size, disk, skip_zeros=False)
        require(ok, "checksum mismatch")
    except BaseException:
        print("FAILED: the disk is incomplete. DO NOT REBOOT the host, run this again.", file=sys.stderr)
        raise

    try:
        if is_gpt:
            run_script(ssh, f"sfdisk --relocate gpt-bak-std {disk}")
    except Error as e:
        print(f"Warning: couldn't move the backup GPT to the end of the disk: {e}", file=sys.stderr)
    # The connection may drop before ssh returns
    reboot = "sync; systemctl reboot"
    show(reboot)
    subprocess.run([*ssh, reboot], check=False, stdin=subprocess.DEVNULL)
    print("Done, rebooting into the new image. The ssh host key has probably changed.")


def main(args):
    if args[:1] == ["--on-host"]:
        on_host(*args[1:])
        return
    require(len(args) >= 2, __doc__.split("\n\n")[1])
    *ssh_args, image = args
    target = " ".join(ssh_args)
    if len(ssh_args) == 1 and "@" in target:
        require(re.match(r"(ssh://)?root@", target), f"must be root: {target}")
    image = Path(image)
    image_size, is_gpt = check_image(image)

    ssh = [*SSH, *ssh_args]
    if in_installer(ssh):
        host = inspect_host(ssh, image_size)
        confirm(host, target, image, image_size)
    else:
        host = stage1(ssh, target, image, image_size)
    require(not host.disk_users, f"{host.disk} is in use: {', '.join(host.disk_users)}")
    stage2(ssh, host.disk, image, image_size, is_gpt)


# }}}

if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (Error, OSError, subprocess.SubprocessError) as e:
        sys.exit(f"Error: {e}")
    except KeyboardInterrupt:
        sys.exit("Interrupted")
