# spice-vdagent from Debian sid's source, built on stable, with patches:
# - spice-vdagent-dotclock.patch: vd_agent MR 66
# - spice-vdagent-muffin.patch: Cinnamon Wayland: also try Muffin's DisplayConfig
# Epoch 1: keeps it ahead of Debian's own versions.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        devscripts \
        equivs

WORKDIR /build

COPY spice-vdagent-dotclock.patch /build/
COPY spice-vdagent-muffin.patch /build/

ARG DEB_BUILD_OPTIONS="noddebs"
ENV DEB_BUILD_OPTIONS=${DEB_BUILD_OPTIONS}
ENV DEBFULLNAME="dotfiles" DEBEMAIL="dotfiles@localhost"

# Pinned source package; the .dsc hash covers the tarballs
ARG DSC=https://snapshot.debian.org/archive/debian/20261201T000000Z/pool/main/s/spice-vdagent/spice-vdagent_0.23.0-4.dsc
ARG DSC_SHA256=6dc08d4ce5261d5bff4d2ff9dc44b7169961a37cd3e974ee5b3933c28af858dd

RUN dget -u -d "$DSC" && \
    echo "$DSC_SHA256  ${DSC##*/}" | sha256sum -c && \
    dpkg-source -x "${DSC##*/}" src && \
    cd src && \
    for p in /build/spice-vdagent-*.patch; do patch -p1 --no-backup-if-mismatch <"$p" || exit 1; done && \
    dch -v "1:$(dpkg-parsechangelog -SVersion)+patched" "Apply dotfiles patches." && \
    dch -r "" && \
    mk-build-deps --install --remove \
        --tool "apt-get -y --no-install-recommends" debian/control && \
    dpkg-buildpackage -us -uc -b

RUN mkdir /dist && mv /build/*.deb /dist/
