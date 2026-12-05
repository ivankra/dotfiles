# Latest neovim release for Debian stable (stable has 0.10), built with
# upstream's bundled deps (sid's packaging needs newer tree-sitter etc.),
# packaged with dpkg-deb as a drop-in replacement for Debian's neovim.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        cmake \
        curl \
        dpkg-dev \
        gettext \
        git \
        ninja-build \
        unzip

# Latest release tag vX.Y.Z (or pin one with --build-arg NVIM_VERSION=X.Y.Z)
ARG NVIM_VERSION=
RUN VERSION="${NVIM_VERSION:-$(git ls-remote --tags --refs https://github.com/neovim/neovim.git | \
        sed -n 's|.*refs/tags/v\([0-9]\+\.[0-9]\+\.[0-9]\+\)$|\1|p' | sort -V | tail -1)}" && \
    test -n "$VERSION" && \
    echo "Building neovim $VERSION" && \
    git clone --depth=1 -b "v${VERSION}" https://github.com/neovim/neovim.git /src && \
    echo "$VERSION" >/version

WORKDIR /src

# Bundled deps (cmake.deps/deps.txt pins their hashes) are linked statically.
# LIBDIR=lib: parsers go to /usr/lib/nvim like Debian's, not the multiarch dir.
RUN make CMAKE_BUILD_TYPE=Release \
        CMAKE_EXTRA_FLAGS="-DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib" && \
    DESTDIR=/pkg cmake --install build && \
    test -d /pkg/usr/lib/nvim/parser && \
    /pkg/usr/bin/nvim --version | tee /dev/stderr | grep -qx "NVIM v$(cat /version)"

# Same alternatives and wrapper scripts as Debian's neovim package, so that
# upgrading from it leaves no dangling ex/view/vimdiff links.
RUN mkdir -p /pkg/usr/libexec/neovim /pkg/usr/share/doc/neovim && \
    printf '#!/bin/sh\nexec /usr/bin/nvim -e "$@"\n' >/pkg/usr/libexec/neovim/ex && \
    printf '#!/bin/sh\nexec /usr/bin/nvim -R "$@"\n' >/pkg/usr/libexec/neovim/view && \
    printf '#!/bin/sh\nexec /usr/bin/nvim -d "$@"\n' >/pkg/usr/libexec/neovim/vimdiff && \
    chmod 755 /pkg/usr/libexec/neovim/* && \
    gzip -9n /pkg/usr/share/man/man1/nvim.1 && \
    cp LICENSE.txt /pkg/usr/share/doc/neovim/copyright && \
    mkdir -p /pkg/DEBIAN && \
    { \
      echo '#!/bin/sh'; \
      echo 'set -e'; \
      echo 'if [ "$1" = configure ]; then'; \
      echo '  update-alternatives --install /usr/bin/editor editor /usr/bin/nvim 30 \'; \
      echo '    --slave /usr/share/man/man1/editor.1.gz editor.1.gz /usr/share/man/man1/nvim.1.gz'; \
      echo '  update-alternatives --install /usr/bin/ex ex /usr/libexec/neovim/ex 30'; \
      echo '  update-alternatives --install /usr/bin/vi vi /usr/bin/nvim 30'; \
      echo '  update-alternatives --install /usr/bin/vim vim /usr/bin/nvim 30'; \
      echo '  update-alternatives --install /usr/bin/view view /usr/libexec/neovim/view 30'; \
      echo '  update-alternatives --install /usr/bin/vimdiff vimdiff /usr/libexec/neovim/vimdiff 30'; \
      echo 'fi'; \
    } >/pkg/DEBIAN/postinst && \
    { \
      echo '#!/bin/sh'; \
      echo 'set -e'; \
      echo 'if [ "$1" = remove ] || [ "$1" = deconfigure ]; then'; \
      echo '  update-alternatives --remove editor /usr/bin/nvim'; \
      echo '  update-alternatives --remove ex /usr/libexec/neovim/ex'; \
      echo '  update-alternatives --remove vi /usr/bin/nvim'; \
      echo '  update-alternatives --remove vim /usr/bin/nvim'; \
      echo '  update-alternatives --remove view /usr/libexec/neovim/view'; \
      echo '  update-alternatives --remove vimdiff /usr/libexec/neovim/vimdiff'; \
      echo 'fi'; \
    } >/pkg/DEBIAN/prerm && \
    chmod 755 /pkg/DEBIAN/postinst /pkg/DEBIAN/prerm

# Package "neovim" replaces Debian's neovim + neovim-runtime (the runtime is
# included here). Debian's X.Y.Z-1, once it exists, sorts above our X.Y.Z.
RUN ARCH=$(dpkg --print-architecture) && \
    VERSION=$(cat /version) && \
    mkdir -p debian && touch debian/control && \
    DEPENDS=$(dpkg-shlibdeps -O /pkg/usr/bin/nvim 2>/dev/null | sed -n 's/^shlibs:Depends=//p') && \
    rm -rf debian && \
    test -n "$DEPENDS" && \
    { \
      echo "Package: neovim"; \
      echo "Version: ${VERSION}"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: ${ARCH}"; \
      echo "Depends: ${DEPENDS}"; \
      echo "Recommends: xclip | xsel | wl-clipboard, xxd"; \
      echo "Provides: editor"; \
      echo "Conflicts: neovim-runtime"; \
      echo "Replaces: neovim-runtime"; \
      echo "Installed-Size: $(du -sk /pkg/usr | cut -f1)"; \
      echo "Homepage: https://neovim.io"; \
      echo "Description: Vim-fork focused on extensibility and usability"; \
    } >/pkg/DEBIAN/control && \
    cat /pkg/DEBIAN/control && \
    mkdir /dist && \
    dpkg-deb --root-owner-group --build -Zxz /pkg "/dist/neovim_${VERSION}_${ARCH}.deb"
