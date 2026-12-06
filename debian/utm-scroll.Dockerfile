# utm-scroll: installs utm-scroll.py as a systemd service to make mouse
# wheel scrolling feel the same under UTM's QEMU and Apple Virtualization
# backends.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

# python3-evdev to check that the script runs against stable's version
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        dpkg-dev \
        python3 \
        python3-evdev

COPY utm-scroll.py /pkg/usr/lib/utm-scroll/utm-scroll.py

COPY <<'EOF' /pkg/usr/lib/systemd/system/utm-scroll.service
[Unit]
Description=Same mouse wheel scrolling under UTM's QEMU and Apple backends
Documentation=file:/usr/lib/utm-scroll/utm-scroll.py
# Does nothing on bare metal, so don't even start there
ConditionVirtualization=vm

[Service]
EnvironmentFile=-/etc/default/utm-scroll
ExecStart=/usr/lib/utm-scroll/utm-scroll.py $UTM_SCROLL_OPTS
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
    # Leaves anything already there alone, e.g. a local copy
    link="${DPKG_ROOT:-}/usr/local/bin/utm-scroll.py"
    if ! [ -e "$link" ] && ! [ -L "$link" ]; then
        mkdir -p "${link%/*}"
        ln -s /usr/lib/utm-scroll/utm-scroll.py "$link"
    fi
    # Link from builds that installed it without .py
    old="${DPKG_ROOT:-}/usr/local/bin/utm-scroll"
    if [ "$(readlink "$old" || true)" = /usr/lib/utm-scroll/utm-scroll ]; then
        rm -f "$old"
    fi

    # Enables on first install. was-enabled is false only if the admin
    # disabled it, then just record any new symlinks for purge
    if deb-systemd-helper --quiet was-enabled utm-scroll.service; then
        deb-systemd-helper enable utm-scroll.service >/dev/null || true
    else
        deb-systemd-helper update-state utm-scroll.service >/dev/null || true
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
        deb-systemd-invoke "$action" utm-scroll.service >/dev/null || true
    fi
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/prerm
#!/bin/sh
set -e
# Only on remove: on upgrade it keeps running until postinst restarts it
if [ -z "${DPKG_ROOT:-}" ] && [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    deb-systemd-invoke stop utm-scroll.service >/dev/null || true
fi
# postinst's symlink, if it's still ours
link="${DPKG_ROOT:-}/usr/local/bin/utm-scroll.py"
if [ "$1" = remove ] &&
   [ "$(readlink "$link" || true)" = /usr/lib/utm-scroll/utm-scroll.py ]; then
    rm -f "$link"
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    systemctl --system daemon-reload >/dev/null || true
fi
if [ "$1" = purge ] && [ -x /usr/bin/deb-systemd-helper ]; then
    deb-systemd-helper purge utm-scroll.service >/dev/null || true
fi
EOF

RUN chmod 0755 /pkg/usr/lib/utm-scroll/utm-scroll.py /pkg/DEBIAN/postinst /pkg/DEBIAN/prerm /pkg/DEBIAN/postrm && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/prerm && sh -n /pkg/DEBIAN/postrm && \
    /pkg/usr/lib/utm-scroll/utm-scroll.py --help >/dev/null && \
    /pkg/usr/lib/utm-scroll/utm-scroll.py --virt none && \
    /pkg/usr/lib/utm-scroll/utm-scroll.py --virt qemu --list

RUN VERSION=$(sed -n 's/^__version__ = "\(.*\)"$/\1/p' /pkg/usr/lib/utm-scroll/utm-scroll.py) && \
    test -n "$VERSION" && \
    { \
      echo "Package: utm-scroll"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: python3, python3-evdev, systemd"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Same mouse wheel scrolling under UTM's QEMU and Apple backends"; \
      echo " Scales the mouse wheel per UTM VM backend (QEMU or Apple Virtualization),"; \
      echo " so that a wheel click scrolls the same amount in the same direction under"; \
      echo " both. Does nothing on bare metal."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/utm-scroll_${VERSION}_all.deb"
