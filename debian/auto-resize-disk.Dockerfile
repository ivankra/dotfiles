# auto-resize-disk: at boot, grows ZFS, ext4 and XFS partitions into the free space
# after them, then expands them.
#
# Note: runs on bare metal too.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        dpkg-dev \
        python3

COPY auto-resize-disk.py /pkg/usr/local/libexec/auto-resize-disk

# After pools and filesystems are up
COPY <<'EOF' /pkg/usr/lib/systemd/system/auto-resize-disk.service
[Unit]
Description=Grow ZFS, ext4 and XFS partitions into free space after them
Documentation=file:/usr/local/libexec/auto-resize-disk
ConditionVirtualization=!container
After=zfs-import.target local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/local/libexec/auto-resize-disk --resize

[Install]
WantedBy=multi-user.target
EOF

# Enabled on first install, runs at the next boot, not now
COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
if [ "$1" = configure ] || [ "$1" = abort-upgrade ] ||
   [ "$1" = abort-deconfigure ] || [ "$1" = abort-remove ]; then
    # was-enabled is false only if the admin disabled it
    if deb-systemd-helper --quiet was-enabled auto-resize-disk.service; then
        deb-systemd-helper enable auto-resize-disk.service >/dev/null || true
    else
        deb-systemd-helper update-state auto-resize-disk.service >/dev/null || true
    fi
    if [ -d /run/systemd/system ]; then
        systemctl --system daemon-reload >/dev/null || true
    fi
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    systemctl --system daemon-reload >/dev/null || true
fi
if [ "$1" = purge ] && [ -x /usr/bin/deb-systemd-helper ]; then
    deb-systemd-helper purge auto-resize-disk.service >/dev/null || true
fi
EOF

RUN chmod 0755 /pkg/usr/local/libexec/auto-resize-disk /pkg/DEBIAN/postinst /pkg/DEBIAN/postrm && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/postrm && \
    python3 -m py_compile /pkg/usr/local/libexec/auto-resize-disk && \
    rm -rf /pkg/usr/local/libexec/__pycache__ && \
    /pkg/usr/local/libexec/auto-resize-disk --help >/dev/null

# Version is the build date (YYYYMMDD)
RUN VERSION=$(date +%Y%m%d) && \
    { \
      echo "Package: auto-resize-disk"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: fdisk, python3, util-linux"; \
      echo "Recommends: e2fsprogs"; \
      echo "Suggests: xfsprogs, zfsutils-linux (>= 2.3)"; \
      echo "Breaks: zfsutils-linux (<< 2.3)"; \
      echo "Conflicts: vm-resize"; \
      echo "Replaces: vm-resize"; \
      echo "Provides: vm-resize"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Grow ZFS, ext4 and XFS partitions at boot"; \
      echo " Grows ZFS, ext4 and XFS partitions into the free space after them, then"; \
      echo " expands them. Without --resize, /usr/local/libexec/auto-resize-disk"; \
      echo " only reports. ZFS needs OpenZFS 2.3 or later."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/auto-resize-disk_${VERSION}_all.deb"
