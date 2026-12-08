# vm-scroll: makes mouse wheel scrolling feel the same under UTM's QEMU and
# Apple Virtualization backends, as a systemd service. Script: vm-scroll.py
# (--help). Replaces the old utm-scroll package.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

# python3-evdev to check that the script runs against stable's version
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        dpkg-dev \
        python3 \
        python3-evdev

COPY vm-scroll.py /pkg/usr/local/libexec/vm-scroll

COPY <<'EOF' /pkg/usr/lib/systemd/system/vm-scroll.service
[Unit]
Description=Same mouse wheel scrolling under UTM's QEMU and Apple backends
Documentation=file:/usr/local/libexec/vm-scroll
# Does nothing on bare metal, so don't even start there
ConditionVirtualization=vm

[Service]
EnvironmentFile=-/etc/default/vm-scroll
ExecStart=/usr/local/libexec/vm-scroll $VM_SCROLL_OPTS
Restart=on-failure
RestartSec=5
# Needs only /dev/input and /dev/uinput, which these leave writable
NoNewPrivileges=yes
PrivateNetwork=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict

[Install]
WantedBy=multi-user.target
EOF

COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
if [ "$1" = configure ] || [ "$1" = abort-upgrade ] ||
   [ "$1" = abort-deconfigure ] || [ "$1" = abort-remove ]; then
    # Enables on first install. was-enabled is false only if the admin
    # disabled it, then just record any new symlinks for purge
    if deb-systemd-helper --quiet was-enabled vm-scroll.service; then
        deb-systemd-helper enable vm-scroll.service >/dev/null || true
    else
        deb-systemd-helper update-state vm-scroll.service >/dev/null || true
    fi
    if [ -d /run/systemd/system ]; then
        systemctl --system daemon-reload >/dev/null || true
        # $2: the version upgraded from, if any. deb-systemd-invoke leaves a
        # disabled unit alone
        if [ -n "$2" ]; then
            action=restart
        else
            action=start
        fi
        deb-systemd-invoke "$action" vm-scroll.service >/dev/null || true
    fi
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/prerm
#!/bin/sh
set -e
# Only on remove: on upgrade it keeps running until postinst restarts it
if [ -z "${DPKG_ROOT:-}" ] && [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    deb-systemd-invoke stop vm-scroll.service >/dev/null || true
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    systemctl --system daemon-reload >/dev/null || true
fi
if [ "$1" = purge ] && [ -x /usr/bin/deb-systemd-helper ]; then
    deb-systemd-helper purge vm-scroll.service >/dev/null || true
fi
EOF

RUN chmod 0755 /pkg/usr/local/libexec/vm-scroll /pkg/DEBIAN/postinst /pkg/DEBIAN/prerm /pkg/DEBIAN/postrm && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/prerm && sh -n /pkg/DEBIAN/postrm && \
    python3 -m py_compile /pkg/usr/local/libexec/vm-scroll && \
    rm -rf /pkg/usr/local/libexec/__pycache__ && \
    /pkg/usr/local/libexec/vm-scroll --help >/dev/null && \
    /pkg/usr/local/libexec/vm-scroll --virt none && \
    /pkg/usr/local/libexec/vm-scroll --virt qemu --list

RUN VERSION=$(sed -n 's/^__version__ = "\(.*\)"$/\1/p' /pkg/usr/local/libexec/vm-scroll) && \
    test -n "$VERSION" && \
    { \
      echo "Package: vm-scroll"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: python3, python3-evdev, systemd"; \
      echo "Conflicts: utm-scroll"; \
      echo "Replaces: utm-scroll"; \
      echo "Provides: utm-scroll"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Same mouse wheel scrolling under UTM's QEMU and Apple backends"; \
      echo " Scales the mouse wheel per UTM VM backend (QEMU or Apple Virtualization),"; \
      echo " so that a wheel click scrolls the same amount in the same direction under"; \
      echo " both. Does nothing on bare metal."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/vm-scroll_${VERSION}_all.deb"
