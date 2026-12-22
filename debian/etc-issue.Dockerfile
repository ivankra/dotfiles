# etc-issue: shows IPv4 addresses on the login screen, one line per interface.
#
# Watches the kernel's addresses: works with ifupdown, NetworkManager,
# systemd-networkd and Proxmox. Leaves /etc/issue itself alone.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends dpkg-dev

COPY <<'EOF' /pkg/usr/local/sbin/update-etc-issue
#!/bin/bash
# Keeps IPv4 addresses in /run/issue.d/ip.issue, shown after /etc/issue
set -u -o pipefail
issue=/run/issue.d/ip.issue

update() {
  local ips
  ips=$(
    ip -4 -br addr show | awk '
      $1 != "lo" && $2 != "DOWN" && $3 != "" {
        sub(/@.*/, "", $1)
        sub(/\/.*/, "", $3)
        print $1 ": " $3
      }'
  ) || return
  ips="${ips:-No IP address}"
  if [[ ! -e "$issue" || "$(cat "$issue")" != "$ips" ]]; then
    printf '%s\n\n' "$ips" >"$issue.tmp"
    mv -f "$issue.tmp" "$issue"
    agetty --reload
  fi
}

mkdir -p /run/issue.d
# echo: the first update, once ip monitor is running
{ echo; exec ip monitor link address; } | while read -r _; do
  sleep 1  # changes come in bursts: skip to the end
  while read -r -t 0.1 _; do :; done
  update
done
EOF

COPY <<'EOF' /pkg/usr/lib/systemd/system/etc-issue.service
[Unit]
Description=Show IP addresses on the login screen

[Service]
ExecStart=/usr/local/sbin/update-etc-issue
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
if [ "$1" = configure ] || [ "$1" = abort-upgrade ] ||
   [ "$1" = abort-deconfigure ] || [ "$1" = abort-remove ]; then
    # The ansible setup's leftovers: they overwrite /etc/issue
    rm -f "${DPKG_ROOT:-}/etc/network/if-up.d/update-issue" \
        "${DPKG_ROOT:-}/etc/network/if-down.d/update-issue"
    # Enables on first install. was-enabled is false only if the admin
    # disabled it, then just record any new symlinks for purge
    if deb-systemd-helper --quiet was-enabled etc-issue.service; then
        deb-systemd-helper enable etc-issue.service >/dev/null || true
    else
        deb-systemd-helper update-state etc-issue.service >/dev/null || true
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
        deb-systemd-invoke "$action" etc-issue.service >/dev/null || true
    fi
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/prerm
#!/bin/sh
set -e
# Only on remove: on upgrade it keeps running until postinst restarts it
if [ -z "${DPKG_ROOT:-}" ] && [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    deb-systemd-invoke stop etc-issue.service >/dev/null || true
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -d /run/systemd/system ]; then
    systemctl --system daemon-reload >/dev/null || true
fi
if [ "$1" = purge ] && [ -x /usr/bin/deb-systemd-helper ]; then
    deb-systemd-helper purge etc-issue.service >/dev/null || true
fi
EOF

RUN chmod 0755 /pkg/usr/local/sbin/update-etc-issue /pkg/DEBIAN/postinst /pkg/DEBIAN/prerm /pkg/DEBIAN/postrm && \
    bash -n /pkg/usr/local/sbin/update-etc-issue && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/prerm && sh -n /pkg/DEBIAN/postrm

# Version is the build date (YYYYMMDD).
# util-linux 2.41: agetty reads /run/issue.d even if /etc/issue exists
RUN VERSION=$(date +%Y%m%d) && \
    { \
      echo "Package: etc-issue"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: iproute2, systemd, util-linux (>= 2.41)"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Show IP addresses on the login screen"; \
      echo " Keeps the IPv4 address of each interface in /run/issue.d/ip.issue, which"; \
      echo " agetty shows after /etc/issue."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/etc-issue_${VERSION}_all.deb"
