# etc-issue: shows IP addresses on the login screen, one line per interface.
#
# No daemon: agetty watches the addresses itself (netlink) when the issue file
# has \4{iface} \6{iface} escapes, so this only lists the interfaces, at boot and
# from udev as they come and go. Works with any networking stack.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends dpkg-dev

COPY <<'EOF' /pkg/usr/local/sbin/update-etc-issue
#!/bin/bash
# Lists the network interfaces in /run/issue.d/ip.issue as
# "name: \4{name} \6{name}". agetty fills in the best IPv4 and IPv6 address
# (global before link-local) and redraws the login screen when one
# changes, so this only runs when interfaces come and go: at boot, once the
# network is up, and from udev
set -eu
issue=${ISSUE:-/run/issue.d/ip.issue}
mkdir -p "${issue%/*}"
# udev runs it once per interface, in parallel at boot
exec 9>"${issue%/*}/.ip.lock"
flock 9

lines=
for dev in /sys/class/net/*; do
  name=${dev##*/}
  [[ -d $dev ]] || continue                      # bonding_masters
  if [[ ${ACTION:-} == remove && $name == "${INTERFACE:-}" ]]; then
    continue                                     # sysfs may still show it
  fi
  [[ $(<"$dev/type") != 772 ]] || continue       # loopback
  [[ ! -e $dev/master ]] || continue             # bridge or bond port
  # Container and VM NICs, Proxmox firewall bridges: by name too, as udev
  # runs this before they join a bridge
  case $name in
    veth* | tap* | vnet* | fwbr* | fwpr* | fwln*) continue ;;
  esac
  lines+="$name: \\4{$name} \\6{$name}"$'\n'
done

if [[ -z $lines ]]; then
  [[ -e $issue ]] || exit 0
  rm -f "$issue"
elif [[ ! -e $issue || "$(<"$issue")" != "${lines%$'\n'}" ]]; then
  printf '%s\n' "$lines" >"$issue.tmp"
  mv -f "$issue.tmp" "$issue"
else
  exit 0
fi
agetty --reload || true
EOF

# At boot after the network is up: bridge and bond ports join after udev
# has seen them, and that sends no uevent
COPY <<'EOF' /pkg/usr/lib/systemd/system/update-etc-issue.service
[Unit]
Description=Show IP addresses on the login screen
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/update-etc-issue

[Install]
WantedBy=multi-user.target
EOF

# udev passes ACTION and INTERFACE, which the script reads on remove
COPY <<'EOF' /pkg/usr/lib/udev/rules.d/90-update-etc-issue.rules
SUBSYSTEM=="net", ACTION=="add|move|remove", RUN+="/usr/local/sbin/update-etc-issue"
EOF

COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
if [ "$1" = configure ] || [ "$1" = abort-upgrade ] ||
   [ "$1" = abort-deconfigure ] || [ "$1" = abort-remove ]; then
    # The ansible setup's leftovers: they overwrite /etc/issue
    rm -f "${DPKG_ROOT:-}/etc/network/if-up.d/update-issue" \
        "${DPKG_ROOT:-}/etc/network/if-down.d/update-issue"
    # Older versions ran a daemon as etc-issue.service
    if [ -z "${DPKG_ROOT:-}" ] && [ -d /run/systemd/system ]; then
        systemctl stop etc-issue.service >/dev/null 2>&1 || true
    fi
    if [ -x /usr/bin/deb-systemd-helper ]; then
        deb-systemd-helper purge etc-issue.service >/dev/null || true
    fi
    # Enables on first install. was-enabled is false only if the admin
    # disabled it, then just record any new symlinks for purge
    if deb-systemd-helper --quiet was-enabled update-etc-issue.service; then
        deb-systemd-helper enable update-etc-issue.service >/dev/null || true
    else
        deb-systemd-helper update-state update-etc-issue.service >/dev/null || true
    fi
    if [ -d /run/systemd/system ]; then
        systemctl --system daemon-reload >/dev/null || true
    fi
    # The script, not the unit: starting that would wait for
    # network-online.target
    if [ -z "${DPKG_ROOT:-}" ]; then
        /usr/local/sbin/update-etc-issue || true
    fi
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
if [ "$1" = remove ] && [ -z "${DPKG_ROOT:-}" ]; then
    if [ -d /run/systemd/system ]; then
        systemctl --system daemon-reload >/dev/null || true
    fi
    if [ -e /run/issue.d/ip.issue ]; then
        rm -f /run/issue.d/ip.issue /run/issue.d/.ip.lock
        agetty --reload || true
    fi
fi
if [ "$1" = purge ] && [ -x /usr/bin/deb-systemd-helper ]; then
    deb-systemd-helper purge update-etc-issue.service >/dev/null || true
fi
EOF

RUN chmod 0755 /pkg/usr/local/sbin/update-etc-issue /pkg/DEBIAN/postinst /pkg/DEBIAN/postrm && \
    bash -n /pkg/usr/local/sbin/update-etc-issue && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/postrm && \
    ISSUE=/tmp/test/ip.issue /pkg/usr/local/sbin/update-etc-issue && \
    ls /sys/class/net && cat /tmp/test/ip.issue && rm -rf /tmp/test

# Version is the build date (YYYYMMDD).
# util-linux 2.41: agetty reads /run/issue.d even if /etc/issue exists.
# \4{iface}, \6{iface} and their netlink redraw go back to 2.28
RUN VERSION=$(date +%Y%m%d) && \
    { \
      echo "Package: etc-issue"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: systemd, udev, util-linux (>= 2.41)"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Show IP addresses on the login screen"; \
      echo " Lists the network interfaces in /run/issue.d/ip.issue, which agetty"; \
      echo " shows after /etc/issue, filling in and updating their IPv4 and IPv6 addresses."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/etc-issue_${VERSION}_all.deb"
