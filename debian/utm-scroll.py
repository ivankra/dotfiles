#!/usr/bin/python3
"""Same mouse wheel speed and direction under UTM's QEMU and Apple backends.

UTM passes the Mac's wheel on differently per backend. One click, with
LinearMouse "by lines, 10" (VF drops single clicks at fewer lines):

  QEMU: 1200 (10 notches of 120), via "spice vdagent tablet"
  VF:   100, via "Apple Inc. Virtual USB Digitizer"

Measured per click with `sudo libinput debug-events` (libinput-tools):
sum of the v120 values ("vert 15.00/120.0*" -> 120). Factor = PER_CLICK/sum.

libinput has no wheel speed setting, so this grabs those devices and re-emits
their events via uinput with the wheel scaled per backend, to PER_CLICK per
click. Signs found by testing, with natural scrolling off in the guest:
negate a factor if that backend scrolls backwards. No-op on bare metal.

Runs as utm-scroll.service (debian/utm-scroll.Dockerfile), needs root.
--list shows what it would grab, --verbose logs wheel values.

TODO: port to a libinput Lua plugin once Debian stable has libinput >= 1.30
and xf86-input-libinput > 1.5.0 (first to load plugins).
"""

import argparse
import logging
import os
import selectors
import signal
import subprocess
import sys

try:
    import evdev
    from evdev import ecodes as e
except ImportError:
    sys.exit("utm-scroll: needs python3-evdev")

__version__ = "20261206"

NOTCH = 120  # REL_*WHEEL_HI_RES units per wheel notch
SUFFIX = " (utm-scroll)"  # appended to the names of our uinput devices
RESCAN = 2.0  # seconds between looks for new devices

PER_CLICK = 2 * NOTCH  # how far one wheel click scrolls

# systemd-detect-virt --vm -> (factor, names of devices to scale).
BACKENDS = {
    "qemu": (PER_CLICK / 1200, ["spice vdagent tablet",
                                "QEMU QEMU USB Tablet",
                                "QEMU QEMU USB Mouse"]),
    "apple": (-PER_CLICK / 100, ["Apple Inc. Virtual USB Digitizer"]),
}

HIRES = {e.REL_WHEEL: e.REL_WHEEL_HI_RES, e.REL_HWHEEL: e.REL_HWHEEL_HI_RES}
LEGACY = {hires: legacy for legacy, hires in HIRES.items()}

log = logging.getLogger("utm-scroll")


class Axis:
    """Scales one wheel axis, carrying fractions over to the next event."""

    def __init__(self, factor):
        self.factor = factor
        self.frac = 0.0  # scaled units not passed on yet
        self.partial = 0  # units passed on that don't make a whole notch yet

    def scale(self, value):
        """Takes hi-res units, returns (hi-res units, notches) to pass on."""
        x = value * self.factor + self.frac
        hires = int(x)  # towards zero
        self.frac = x - hires
        if hires == 0:
            return 0, 0
        if self.partial and (hires > 0) != (self.partial > 0):
            self.partial = 0  # changed direction: drop it, as the kernel does
        self.partial += hires
        notches = abs(self.partial) // NOTCH * (1 if self.partial > 0 else -1)
        self.partial -= notches * NOTCH
        return hires, notches


class Scaler:
    """Grabs a device and passes its events on through a uinput copy."""

    def __init__(self, dev, factor, verbose=False):
        self.dev = dev
        self.verbose = verbose
        caps = dev.capabilities(absinfo=True)
        caps.pop(e.EV_SYN, None)
        caps.pop(e.EV_FF, None)
        rel = set(caps.get(e.EV_REL, []))
        self.axes = {}  # hi-res code -> Axis
        self.native = set()  # hi-res codes the device sends itself
        for legacy, hires in HIRES.items():
            if legacy in rel or hires in rel:
                self.axes[hires] = Axis(factor)
                if hires in rel:
                    self.native.add(hires)
                rel |= {legacy, hires}
        if not self.axes:
            raise ValueError("no wheel")
        caps[e.EV_REL] = sorted(rel)

        dev.grab()
        try:
            info = dev.info
            self.ui = evdev.UInput(
                caps, name=dev.name + SUFFIX, vendor=info.vendor,
                product=info.product, version=info.version,
                bustype=info.bustype, input_props=dev.input_props())
        except BaseException:
            dev.ungrab()
            raise

    def handle(self, ev):
        if ev.type == e.EV_SYN:
            if ev.code == e.SYN_REPORT:
                self.ui.syn()
            return  # SYN_DROPPED: nothing to pass on
        if ev.type == e.EV_REL:
            if ev.code in HIRES:
                hires = HIRES[ev.code]
                # The device's own hi-res events are finer, use those instead
                if hires not in self.native:
                    self.wheel(hires, ev.value * NOTCH)
                return
            if ev.code in self.axes:
                self.wheel(ev.code, ev.value)
                return
        self.ui.write(ev.type, ev.code, ev.value)

    def wheel(self, code, value):
        hires, notches = self.axes[code].scale(value)
        if self.verbose:
            log.info("%s: %s %+d -> %+d (%+d notches)", self.dev.path,
                     e.REL[code], value, hires, notches)
        if hires:
            self.ui.write(e.EV_REL, code, hires)
        if notches:
            self.ui.write(e.EV_REL, LEGACY[code], notches)

    def close(self):
        for close in (self.dev.ungrab, self.ui.close, self.dev.close):
            try:
                close()
            except OSError:
                pass  # device already gone


def detect_virt():
    try:
        out = subprocess.run(["systemd-detect-virt", "--vm"], check=False,
                             capture_output=True, text=True).stdout.strip()
    except OSError:
        out = ""
    return out or "none"


def has_wheel(dev):
    rel = dev.capabilities().get(e.EV_REL, [])
    return any(code in rel for pair in HIRES.items() for code in pair)


def list_devices(virt, factor, names):
    print(f"VM: {virt}, factor: {factor}")
    found = False
    for path in sorted(evdev.list_devices(), key=lambda p: (len(p), p)):
        try:
            dev = evdev.InputDevice(path)
        except OSError:
            continue
        try:
            if has_wheel(dev):
                found = True
                mark = "scale" if dev.name in names else "     "
                print(f"  {mark}  {path}  {dev.name}")
        finally:
            dev.close()
    if not found:
        print("  no wheel devices" +
              (" (run as root to see them)" if os.geteuid() else ""))


def run(factor, names, verbose):
    sel = selectors.DefaultSelector()
    scalers = {}  # path -> Scaler
    seen = {}  # path -> inode, of every device looked at

    def drop(path):
        scaler = scalers.pop(path, None)
        if scaler:
            sel.unregister(scaler.dev)
            scaler.close()
            log.info("Released %s", path)
        seen.pop(path, None)

    def rescan():
        paths = evdev.list_devices()
        for path in paths:
            try:
                ino = os.stat(path).st_ino
            except OSError:
                continue
            if seen.get(path) == ino:
                continue
            drop(path)  # same path, new device
            seen[path] = ino
            try:
                dev = evdev.InputDevice(path)
            except OSError:
                continue
            if dev.name not in names:
                dev.close()
                continue
            try:
                scaler = Scaler(dev, factor, verbose)
            except (OSError, ValueError) as err:
                log.warning("Skipping %s (%s): %s", path, dev.name, err)
                dev.close()
                continue
            scalers[path] = scaler
            sel.register(dev, selectors.EVENT_READ, path)
            log.info("Scaling %s (%s) by %g", path, dev.name, factor)
        for path in set(seen) - set(paths):
            drop(path)

    try:
        while True:
            rescan()
            for key, _ in sel.select(timeout=RESCAN):
                path = key.data
                try:
                    for ev in scalers[path].dev.read():
                        scalers[path].handle(ev)
                except OSError:  # ENODEV: unplugged
                    drop(path)
    finally:
        for path in list(scalers):
            drop(path)


def main():
    parser = argparse.ArgumentParser(
        description="Make mouse wheel scrolling the same under UTM's QEMU "
                    "and Apple Virtualization backends.",
        epilog="Defaults: " + "; ".join(
            f"{virt}: {factor:g} for {', '.join(names)}"
            for virt, (factor, names) in BACKENDS.items()))
    parser.add_argument("--list", action="store_true",
                        help="list wheel devices and which would be scaled")
    parser.add_argument("--virt", help="VM type to assume, instead of "
                        "systemd-detect-virt --vm")
    parser.add_argument("--factor", type=float,
                        help="scale factor, negative to reverse")
    parser.add_argument("--device", action="append", metavar="NAME",
                        help="name of a device to scale, can be repeated")
    parser.add_argument("-v", "--verbose", action="store_true",
                        help="log every wheel event")
    parser.add_argument("--version", action="version", version=__version__)
    args = parser.parse_args()

    logging.basicConfig(format="%(message)s", level=logging.INFO)
    virt = args.virt or detect_virt()
    factor, names = BACKENDS.get(virt, (None, []))
    if args.factor is not None:
        factor = args.factor
    if args.device:
        names = args.device

    if args.list:
        list_devices(virt, factor, names)
        return 0
    if factor is None or not names:
        log.info("Nothing to do for VM type %s", virt)
        return 0
    if factor == 0:
        parser.error("--factor must not be 0")

    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        run(factor, names, args.verbose)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
