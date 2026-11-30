# ghostty from github.com/ivankra/ghostty branch dev, built with the Zig version
# it pins in build.zig.zon, packaged with dpkg-deb.
# testing: git checkouts need blueprint-compiler 0.20+ (stable has 0.16).
FROM debian:testing

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        blueprint-compiler \
        build-essential \
        ca-certificates \
        curl \
        dpkg-dev \
        fakeroot \
        gettext \
        git \
        libadwaita-1-dev \
        libgtk-4-dev \
        libgtk4-layer-shell-dev \
        libxml2-utils \
        pandoc \
        pkg-config \
        xz-utils

RUN git clone --depth=1 -b dev https://github.com/ivankra/ghostty.git /src

WORKDIR /src

RUN ZIG_VERSION=$(sed -n 's/.*\.minimum_zig_version = "\(.*\)".*/\1/p' build.zig.zon) && \
    test -n "$ZIG_VERSION" && \
    mkdir /zig && \
    curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/zig-$(uname -m)-linux-${ZIG_VERSION}.tar.xz" | \
        tar -xJ -C /zig --strip-components=1 && \
    ln -s /zig/zig /usr/local/bin/zig && \
    zig version

RUN DESTDIR=/pkg zig build \
        --prefix /usr \
        -Doptimize=ReleaseFast \
        -Dcpu=baseline \
        -Dpie=true

# ncurses-term already ships /usr/share/terminfo/g/ghostty; keep only
# x/xterm-ghostty (ghostty's default TERM) to avoid a file conflict.
RUN rm -f /pkg/usr/share/terminfo/g/ghostty && \
    rmdir --ignore-fail-on-non-empty /pkg/usr/share/terminfo/g

# Version e.g. 1.4.1~dev+git20261130.dee302ab5: "~" sorts before the 1.4.1 release
RUN ARCH=$(dpkg --print-architecture) && \
    UPSTREAM=$(sed -n 's/^ *\.version = "\(.*\)".*/\1/p' build.zig.zon) && \
    VERSION="$(echo "$UPSTREAM" | sed 's/-/~/')+git$(git log -1 --format=%cd.%h --date=format:%Y%m%d)" && \
    mkdir -p debian && touch debian/control && \
    DEPENDS=$(dpkg-shlibdeps -O /pkg/usr/bin/ghostty 2>/dev/null | sed -n 's/^shlibs:Depends=//p') && \
    test -n "$UPSTREAM" && test -n "$DEPENDS" && \
    mkdir -p /pkg/DEBIAN && \
    { \
      echo "Package: ghostty"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: ${ARCH}"; \
      echo "Depends: ${DEPENDS}"; \
      echo "Recommends: ncurses-term"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Homepage: https://ghostty.org"; \
      echo "Description: Fast, feature-rich, cross-platform terminal emulator"; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    fakeroot dpkg-deb --build -Zxz /pkg "/dist/ghostty_${VERSION}_${ARCH}.deb"
