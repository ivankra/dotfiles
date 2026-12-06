# cinnamon-user-hostname: the panel label of cinnamon's user applet becomes
# user@hostname instead of the user's real name.
#
# Diverts /usr/share/cinnamon/applets/user@cinnamon.org/applet.js and
# generates a patched copy from the original; a file trigger regenerates it
# whenever cinnamon updates the applet. A running cinnamon picks it up after
# a restart, or:
#   dbus-send --session --dest=org.Cinnamon --type=method_call /org/Cinnamon \
#     org.Cinnamon.ReloadXlet string:user@cinnamon.org string:APPLET
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

COPY <<'EOF' /pkg/DEBIAN/control
Package: cinnamon-user-hostname
Section: dotfiles
Priority: optional
Maintainer: none
Architecture: all
Enhances: cinnamon
Description: Show user@hostname in cinnamon's user applet
 Diverts /usr/share/cinnamon/applets/user@cinnamon.org/applet.js and
 generates a patched copy whose panel label is user@hostname instead of the
 real name. A file trigger regenerates it whenever cinnamon updates the
 applet.
EOF

COPY <<'EOF' /pkg/DEBIAN/triggers
interest-noawait /usr/share/cinnamon/applets/user@cinnamon.org
EOF

COPY <<'EOF' /pkg/DEBIAN/postinst
#!/bin/sh
set -e
case "$1" in
  configure|triggered) ;;
  *) exit 0 ;;
esac

file=/usr/share/cinnamon/applets/user@cinnamon.org/applet.js
root="${DPKG_ROOT:-}"

dpkg-divert --package cinnamon-user-hostname --rename \
  --divert "$file.distrib" --add "$file" >/dev/null

# cinnamon isn't installed, or was just removed
if [ ! -f "$root$file.distrib" ]; then
  rm -f "$root$file"
  rmdir "$root${file%/*}" 2>/dev/null || true
  exit 0
fi

# Shown when the applet's "Display user name on panel" is on
sed 's/this\.set_applet_label(this\._user\.get_real_name());/this.set_applet_label(GLib.get_user_name() + "@" + GLib.get_host_name().split(".")[0]);/' \
  "$root$file.distrib" >"$root$file.tmp"
# Never fail a cinnamon upgrade over this
if cmp -s "$root$file.distrib" "$root$file.tmp"; then
  echo "cinnamon-user-hostname: label code not found in $file.distrib, installing it unpatched" >&2
fi
chmod 0644 "$root$file.tmp"
mv -f "$root$file.tmp" "$root$file"
EOF

COPY <<'EOF' /pkg/DEBIAN/postrm
#!/bin/sh
set -e
case "$1" in
  remove|abort-install|disappear) ;;
  *) exit 0 ;;
esac

file=/usr/share/cinnamon/applets/user@cinnamon.org/applet.js
root="${DPKG_ROOT:-}"

rm -f "$root$file" "$root$file.tmp"
dpkg-divert --package cinnamon-user-hostname --rename \
  --divert "$file.distrib" --remove "$file" >/dev/null
EOF

# Version is the build date (YYYYMMDD)
RUN sed -i "1a Version: $(date +%Y%m%d)" /pkg/DEBIAN/control && \
    chmod 0755 /pkg/DEBIAN/postinst /pkg/DEBIAN/postrm && \
    sh -n /pkg/DEBIAN/postinst && sh -n /pkg/DEBIAN/postrm && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build /pkg /dist/

# Checks against stable's real applet: a fake cinnamon-common shipping it gets
# patched on install, re-patched by the trigger on upgrade, and restored on
# removal.
RUN set -eu && \
    apt-get update && \
    cd "$(mktemp -d)" && \
    apt-get download cinnamon-common && \
    dir=usr/share/cinnamon/applets/user@cinnamon.org && \
    dpkg-deb --fsys-tarfile cinnamon-common_*.deb | tar -x "./$dir" && \
    cp "$dir/applet.js" orig.js && \
    for v in 1 2; do \
      mkdir -p "fake$v/DEBIAN" && cp -R usr "fake$v/" && \
      echo "// fake $v" >>"fake$v/$dir/applet.js" && \
      printf 'Package: cinnamon-common\nVersion: %s\nArchitecture: all\nMaintainer: none\nDescription: fake\n' "$v" \
        >"fake$v/DEBIAN/control" && \
      dpkg-deb --root-owner-group --build "fake$v" "fake$v.deb" >/dev/null; \
    done && \
    patched() { grep -q 'set_applet_label(GLib.get_user_name() + "@"' "/$dir/applet.js" && grep -q "// fake $1" "/$dir/applet.js"; } && \
    dpkg -i fake1.deb && \
    dpkg -i /dist/cinnamon-user-hostname_*.deb && patched 1 && \
    dpkg -i fake2.deb && patched 2 && \
    dpkg -r cinnamon-user-hostname && \
    test -z "$(dpkg-divert --list cinnamon-user-hostname)" && \
    diff "/$dir/applet.js" "fake2/$dir/applet.js" && \
    echo "cinnamon-user-hostname: OK against $(ls cinnamon-common_*.deb)"
