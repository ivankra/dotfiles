# Packer (https://github.com/hashicorp/packer) built from source as a .deb,
# bundled with the official qemu and ansible plugins.
#
# Packer only loads plugins from a single directory, so /usr/bin/packer is a
# wrapper defaulting PACKER_PLUGIN_PATH to /usr/lib/packer/plugins (read-only,
# managed by this package). Set PACKER_PLUGIN_PATH yourself to use another dir.

ARG GO_VERSION=1.26
FROM docker.io/library/golang:${GO_VERSION}

# Git revisions to build: tag, branch or commit. Empty = latest vX.Y.Z tag.
ARG REV=
ARG QEMU_REV=
ARG ANSIBLE_REV=

ENV GOTOOLCHAIN=auto CGO_ENABLED=0 CHECKPOINT_DISABLE=1

RUN fetch() { \
        repo="$1"; rev="$2"; dir="$3"; \
        if [ -z "$rev" ]; then \
            rev="$(git ls-remote --tags --refs "$repo" 'v*' | \
                   sed -n 's|.*refs/tags/\(v[0-9]*\.[0-9]*\.[0-9]*\)$|\1|p' | \
                   sort -V | tail -1)"; \
        fi && \
        git init -q "$dir" && \
        git -C "$dir" fetch -q --depth 1 "$repo" "$rev" && \
        git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD; \
    } && \
    fetch https://github.com/hashicorp/packer.git "${REV}" /src && \
    fetch https://github.com/hashicorp/packer-plugin-qemu.git "${QEMU_REV}" /plugins/qemu && \
    fetch https://github.com/hashicorp/packer-plugin-ansible.git "${ANSIBLE_REV}" /plugins/ansible
WORKDIR /src

# Same flags as upstream release builds (.github/workflows/build.yml).
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    go build -trimpath -buildvcs=false -o /pkg/usr/lib/packer/packer \
        -ldflags "-s -w -X github.com/hashicorp/packer/version.GitCommit=$(git rev-parse --short=8 HEAD)" \
        . && \
    /pkg/usr/lib/packer/packer version

# Build plugins and let packer lay them out (naming, SHA256SUM files) itself.
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    export PACKER_PLUGIN_PATH=/pkg/usr/lib/packer/plugins && \
    for p in qemu ansible; do \
        (cd "/plugins/$p" && \
         go build -trimpath -buildvcs=false -ldflags "-s -w" \
            -o "/plugins/bin/packer-plugin-$p" .) && \
        /pkg/usr/lib/packer/packer plugins install \
            --path "/plugins/bin/packer-plugin-$p" "github.com/hashicorp/$p" || exit 1; \
    done && \
    /pkg/usr/lib/packer/packer plugins installed

RUN mkdir -p /pkg/usr/bin && \
    printf '%s\n' \
        '#!/bin/sh' \
        ': "${PACKER_PLUGIN_PATH:=/usr/lib/packer/plugins}"' \
        'export PACKER_PLUGIN_PATH' \
        'exec /usr/lib/packer/packer "$@"' \
        > /pkg/usr/bin/packer && \
    chmod 755 /pkg/usr/bin/packer

RUN VER="$(cat version/VERSION)" && \
    pver() { ls "/pkg/usr/lib/packer/plugins/github.com/hashicorp/$1" | \
             sed -n "s/^packer-plugin-$1_v\([^_]*\)_x[0-9.]*_[a-z0-9]*_[a-z0-9]*\$/\1/p"; } && \
    QEMU_VER="$(pver qemu)" && \
    ANSIBLE_VER="$(pver ansible)" && \
    ARCH="$(dpkg --print-architecture)" && \
    mkdir -p /pkg/DEBIAN /dist && \
    printf '%s\n' \
        "Package: packer" \
        "Version: ${VER}" \
        "Architecture: ${ARCH}" \
        "Section: dotfiles" \
        "Priority: optional" \
        "Maintainer: none" \
        "Installed-Size: $(du -sk /pkg/usr | cut -f1)" \
        "Suggests: qemu-system, qemu-utils, ansible" \
        "Homepage: https://www.packer.io/" \
        "Description: tool for building machine images from a single config" \
        " Bundled plugins: qemu ${QEMU_VER}, ansible ${ANSIBLE_VER}." \
        > /pkg/DEBIAN/control && \
    dpkg-deb --root-owner-group -Zxz --build /pkg \
        "/dist/packer_${VER}_${ARCH}.deb"
