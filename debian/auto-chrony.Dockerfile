# auto-chrony: picks chronyd's best clock source at every chrony start: in a
# VM the host's clock (PTP or RTC) with NTP as the fallback, else Debian's
# config. Design: auto-chrony.md at the repo's root. Script: auto-chrony.py
# (--help).
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

# chrony: to check the configs the script writes parse
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        chrony \
        dpkg-dev \
        python3

COPY auto-chrony.py /pkg/usr/local/libexec/auto-chrony

# +: as root, outside the unit's sandbox (User=_chrony, ProtectKernelModules=).
# -: chronyd starts even if the script can't run at all (python3 mid-upgrade).
# ExecStart= stays Debian's: Type=forking on trixie, notify on forky
COPY <<'EOF' /pkg/usr/lib/systemd/system/chrony.service.d/auto-chrony.conf
[Service]
ExecStartPre=-+/usr/local/libexec/auto-chrony
ExecStopPost=-+/usr/local/libexec/auto-chrony --stopped
# After Debian's /etc/default/chrony: its DAEMON_OPTS plus -f our config
EnvironmentFile=-/run/auto-chrony/chrony.env
Restart=on-failure
RestartSec=5
EOF

# Lets chronyd read /run/auto-chrony/ under AppArmor, in the profile's local
# include (chrony's postinst creates it, and removes it on purge)
COPY <<'EOF' /pkg/usr/share/auto-chrony/apparmor
# auto-chrony begin
@{run}/auto-chrony/{,*} r,
# auto-chrony end
EOF

COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
aa=/etc/apparmor.d/usr.sbin.chronyd
aa_local="${DPKG_ROOT:-}/etc/apparmor.d/local/usr.sbin.chronyd"
if [ "$1" = configure ] || [ "$1" = abort-upgrade ] ||
   [ "$1" = abort-deconfigure ] || [ "$1" = abort-remove ]; then
    mkdir -p "${aa_local%/*}"
    touch "$aa_local"
    sed -i '/^# auto-chrony begin$/,/^# auto-chrony end$/d' "$aa_local"
    cat "${DPKG_ROOT:-}/usr/share/auto-chrony/apparmor" >>"$aa_local"
    if [ -z "${DPKG_ROOT:-}" ]; then
        if [ -f "$aa" ] && aa-enabled -q 2>/dev/null; then
            apparmor_parser -r -T -W "$aa" || true
        fi
        # The ansible setup's leftovers, keeping a source configured
        /usr/local/libexec/auto-chrony --migrate ||
            echo "auto-chrony: migration failed, see above" >&2
        if [ -d /run/systemd/system ]; then
            systemctl --system daemon-reload >/dev/null || true
            # Leaves a chronyd the admin stopped alone
            deb-systemd-invoke try-restart chrony.service >/dev/null || true
        fi
    fi
fi
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
aa=/etc/apparmor.d/usr.sbin.chronyd
aa_local="${DPKG_ROOT:-}/etc/apparmor.d/local/usr.sbin.chronyd"
if [ "$1" = remove ] || [ "$1" = purge ]; then
    if [ -f "$aa_local" ]; then
        sed -i '/^# auto-chrony begin$/,/^# auto-chrony end$/d' "$aa_local"
    fi
    if [ -z "${DPKG_ROOT:-}" ]; then
        rm -rf /run/auto-chrony
        if [ -f "$aa" ] && aa-enabled -q 2>/dev/null; then
            apparmor_parser -r -T -W "$aa" || true
        fi
        # Back on Debian's config
        if [ -d /run/systemd/system ]; then
            systemctl --system daemon-reload >/dev/null || true
            deb-systemd-invoke try-restart chrony.service >/dev/null || true
        fi
    fi
fi
EOF

# The configs it writes must parse: chronyd -p. Under "apple", the build
# has no /dev/rtc0, so that's the NTP fallback. In /etc/chrony/: the build
# host's AppArmor profile for chronyd may apply, and lets it read only there
RUN chmod 0755 /pkg/usr/local/libexec/auto-chrony /pkg/DEBIAN/postinst /pkg/DEBIAN/postrm && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/postrm && \
    python3 -m py_compile /pkg/usr/local/libexec/auto-chrony && \
    rm -rf /pkg/usr/local/libexec/__pycache__ && \
    /pkg/usr/local/libexec/auto-chrony --help >/dev/null && \
    /pkg/usr/local/libexec/auto-chrony -n --virt none && \
    for virt in apple kvm qemu; do \
        /pkg/usr/local/libexec/auto-chrony -n --virt "$virt" | \
            sed -n '/^# \/run\/auto-chrony\/chrony.conf$/,$p' >/etc/chrony/test.conf && \
        grep -q '^makestep 1 -1$' /etc/chrony/test.conf && \
        chronyd -p -f /etc/chrony/test.conf >/dev/null || exit 1; \
    done && \
    rm /etc/chrony/test.conf

# Version is the build date (YYYYMMDD)
RUN VERSION=$(date +%Y%m%d) && \
    { \
      echo "Package: auto-chrony"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Depends: chrony (>= 4.6), kmod, python3, systemd, ucf"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Description: Pick chronyd's best clock source at every chrony start"; \
      echo " In a VM, follows the host's clock: KVM's, Hyper-V's or VMware's PTP"; \
      echo " clock, or the RTC (chrony 4.7+; automatic under Apple Virtualization,"; \
      echo " opt-in elsewhere), stepping the clock after host sleeps, with NTP as"; \
      echo " the fallback. Elsewhere, chronyd runs on Debian's config."; \
      echo " Settings: /etc/default/auto-chrony (AUTO_CHRONY, AUTO_CHRONY_RTC)."; \
      echo " /usr/local/libexec/auto-chrony -n shows what it would write."; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg "/dist/auto-chrony_${VERSION}_all.deb"
