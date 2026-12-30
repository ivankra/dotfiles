# neovim-qt from github.com/ivankra/neovim-qt branch next, with Debian's packaging.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

# Packaging comes from sid (Qt6, msgpack-c 6; stable's 0.2.19 is still Qt5),
# build-deps from stable. It uses debhelper compat 14: take it from backports.
RUN printf '%s\n' \
        'Types: deb' \
        'URIs: http://deb.debian.org/debian' \
        'Suites: stable-backports' \
        'Components: main' \
        'Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' \
        '' \
        'Types: deb-src' \
        'URIs: http://deb.debian.org/debian' \
        'Suites: sid' \
        'Components: main' \
        'Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' \
        >/etc/apt/sources.list.d/extra.sources && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        devscripts \
        dpkg-dev \
        equivs \
        fakeroot \
        git && \
    apt-get install -y --no-install-recommends -t stable-backports debhelper

WORKDIR /build

ARG DEB_BUILD_OPTIONS="noddebs"
ENV DEB_BUILD_OPTIONS=${DEB_BUILD_OPTIONS}
ENV DEBFULLNAME="dotfiles" DEBEMAIL="dotfiles@localhost"

RUN apt-get source neovim-qt/sid && \
    git clone --depth=1 -b next https://github.com/ivankra/neovim-qt.git src

# Debian patches that no longer apply are already upstream (msgpack-c 7 fixes)
RUN cp -r neovim-qt-*/debian src/ && \
    cd src && \
    if [ -f debian/patches/series ]; then \
        for p in $(cat debian/patches/series); do \
            if git apply --check "debian/patches/$p"; then echo "$p"; else echo "Dropping $p" >&2; fi; \
        done > series && \
        mv series debian/patches/series; \
    fi && \
    upstream=$(dpkg-parsechangelog -SVersion | sed 's/-[^-]*$//') && \
    dch -v "$upstream+git$(git log -1 --format=%cd.%h --date=format:%Y%m%d)-1" \
        "Build from github.com/ivankra/neovim-qt branch next." && \
    dch -r "" && \
    mk-build-deps --install --remove \
        --tool "apt-get -y --no-install-recommends" debian/control && \
    dpkg-buildpackage -us -uc -b

RUN mkdir /dist && mv /build/*.deb /dist/
