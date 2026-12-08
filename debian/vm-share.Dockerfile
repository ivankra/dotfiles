# vm-share: mounts the VM host's shared directories (virtiofs, 9p, VMware
# hgfs) for each user under /run/media/<user>/ through bindfs, and registers
# Rosetta for Linux. Script: vm-share.py (--help).
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        dpkg-dev \
        python3

COPY vm-share.py /pkg/usr/local/libexec/vm-share

# After systemd-binfmt, so that Rosetta's entry goes over qemu's
COPY <<'EOF' /pkg/usr/lib/systemd/system/vm-share.service
[Unit]
Description=Mount the VM host's shared directories for each user
Documentation=file:/usr/local/libexec/vm-share
ConditionVirtualization=vm
# A container on a VM sees the VM's devices, they're the VM's to mount
ConditionVirtualization=!container
After=local-fs.target systemd-modules-load.service systemd-binfmt.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/libexec/vm-share
# Keeps bindfs and vmhgfs-fuse running across restarts
KillMode=process
TimeoutStartSec=60

[Install]
WantedBy=multi-user.target
EOF

# Picks up hot-added shares; try-restart: does nothing at boot, before the
# service has started
COPY <<'EOF' /pkg/usr/lib/udev/rules.d/90-vm-share.rules
ACTION=="bind", SUBSYSTEM=="virtio", DRIVER=="virtiofs|9pnet_virtio", RUN+="/usr/bin/systemctl --no-block try-restart vm-share.service"
EOF

COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
if [ "$1" = configure ] || [ "$1" = abort-upgrade ] ||
   [ "$1" = abort-deconfigure ] || [ "$1" = abort-remove ]; then
    # Replaces the virt-mount.sh that ansible used to install, enabled by
    # that symlink. daemon-reload below forgets the unit
    rm -f "${DPKG_ROOT:-}/etc/systemd/system/multi-user.target.wants/virt-mount.service" \
          "${DPKG_ROOT:-}/etc/systemd/system/virt-mount.service" \
          "${DPKG_ROOT:-}/usr/local/bin/virt-mount.sh"
    # And a hand-made fstab entry for the same, which this replaces too:
    # mounted till reboot, then no more
    fstab="${DPKG_ROOT:-}/etc/fstab"
    old='^[^#[:space:]]+[[:space:]]+/mnt/share/?[[:space:]]+(virtiofs|9p)[[:space:]]'
    if [ -f "$fstab" ] && grep -Eq "$old" "$fstab"; then
        sed -i -E "s@($old.*)@# vm-share replaces this: \\1@" "$fstab"
    fi

    # Enables on first install. was-enabled is false only if the admin
    # disabled it, then just record any new symlinks for purge
    if deb-systemd-helper --quiet was-enabled vm-share.service; then
        deb-systemd-helper enable vm-share.service >/dev/null || true
    else
        deb-systemd-helper update-state vm-share.service >/dev/null || true
    fi
    if [ -d /run/systemd/system ]; then
        systemctl --system daemon-reload >/dev/null || true
        # A rerun: mounts what isn't yet. deb-systemd-invoke leaves a
        # disabled unit alone
        deb-systemd-invoke restart vm-share.service >/dev/null || true
    fi
fi
EOF

# On remove only: an upgrade's postinst reruns it, mounts and all stay
COPY <<'EOF' /pkg/DEBIAN/prerm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -z "${DPKG_ROOT:-}" ]; then
    if [ -d /run/systemd/system ]; then
        deb-systemd-invoke stop vm-share.service >/dev/null || true
    fi
    # Whatever it can't unmount (in use) stays till reboot
    /usr/local/libexec/vm-share --unmount || true
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    systemctl --system daemon-reload >/dev/null || true
fi
if [ "$1" = purge ] && [ -x /usr/bin/deb-systemd-helper ]; then
    deb-systemd-helper purge vm-share.service >/dev/null || true
fi
EOF

RUN chmod 0755 /pkg/usr/local/libexec/vm-share /pkg/DEBIAN/postinst /pkg/DEBIAN/prerm /pkg/DEBIAN/postrm && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/prerm && sh -n /pkg/DEBIAN/postrm && \
    python3 -m py_compile /pkg/usr/local/libexec/vm-share && \
    rm -rf /pkg/usr/local/libexec/__pycache__ && \
    /pkg/usr/local/libexec/vm-share --help >/dev/null && \
    /pkg/usr/local/libexec/vm-share --virt none

# Version is the build date (YYYYMMDD)
RUN VERSION=$(date +%Y%m%d) && \
    { \
      echo "Package: vm-share"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: bindfs, kmod, mount, python3, systemd, udev"; \
      echo "Suggests: open-vm-tools"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Mount the VM host's shared directories for each user"; \
      echo " At boot, and when one is hot-added, mounts the shares the VM host"; \
      echo " passes in (virtiofs and 9p tags of QEMU, libvirt, UTM; Apple"; \
      echo " Virtualization's folders; VMware's) under /run/vm-share/, root only,"; \
      echo " and through bindfs under /run/media/<user>/ for members of plugdev,"; \
      echo " with the host's owner shown as the user; others can read what the"; \
      echo " files' modes let them."; \
      echo " Registers Rosetta for Linux for x86-64 binaries, when the host"; \
      echo " passes it in."; \
      echo " Rerunnable: /usr/local/libexec/vm-share -n shows what it would do."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/vm-share_${VERSION}_all.deb"
