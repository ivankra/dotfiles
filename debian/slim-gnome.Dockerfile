# Disable useless GNOME background services
FROM debian:stable

COPY <<'EOF' /pkg/DEBIAN/control
Package: slim-gnome
Section: dotfiles
Priority: optional
Maintainer: none
Architecture: all
Conflicts: divert-evolution, divert-gvfs, divert-mtp, divert-tracker, evolution-divert, gvfs-volume-monitor-divert, tracker-divert
Replaces: divert-evolution, divert-gvfs, divert-mtp, divert-tracker, evolution-divert, gvfs-volume-monitor-divert, tracker-divert
Description: Disable useless GNOME background services
EOF

COPY <<'EOF' /masked-units
evolution-addressbook-factory
evolution-alarm-notify
evolution-calendar-factory
evolution-source-registry
evolution-user-prompter
gvfs-afc-volume-monitor
gvfs-goa-volume-monitor
gvfs-gphoto2-volume-monitor
localsearch-3
localsearch-control-3
localsearch-writeback-3
tracker-extract-3
tracker-miner-fs-3
tracker-miner-fs-control-3
tracker-writeback-3
EOF

# No unit to mask, or (MTP) started by udev below
COPY <<'EOF' /blocked-dbus-names
org.gnome.Identity
org.gnome.OnlineAccounts
org.gtk.vfs.MTPVolumeMonitor
EOF

# Must sort after 69-libmtp.rules
COPY <<'EOF' /pkg/usr/lib/udev/rules.d/70-slim-gnome-mtp.rules
ACTION!="remove", SUBSYSTEM=="usb", ENV{ID_MTP_DEVICE}=="1", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="gvfs-mtp-volume-monitor.service"
EOF

RUN set -eu && \
    sed -i "1a Version: $(date +%Y%m%d)" /pkg/DEBIAN/control && \
    units=/pkg/etc/systemd/user && \
    services=/pkg/usr/local/share/dbus-1/services && \
    mkdir -p "$units" "$services" /dist && \
    while read -r unit; do \
      ln -s /dev/null "$units/$unit.service"; \
    done </masked-units && \
    while read -r name; do \
      printf '[D-BUS Service]\nName=%s\nExec=/bin/false\n' "$name" >"$services/$name.service"; \
    done </blocked-dbus-names && \
    dpkg-deb --root-owner-group --build /pkg /dist/
