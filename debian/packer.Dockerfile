# Packer (https://github.com/hashicorp/packer) built from source as a .deb

ARG GO_VERSION=1.26
FROM docker.io/library/golang:${GO_VERSION}

# Git revision to build: tag, branch or commit. Empty = latest vX.Y.Z tag.
ARG REV=

ENV GOTOOLCHAIN=auto CGO_ENABLED=0

RUN REPO=https://github.com/hashicorp/packer.git && \
    if [ -z "${REV}" ]; then \
        REV="$(git ls-remote --tags --refs "$REPO" 'v*' | \
               sed -n 's|.*refs/tags/\(v[0-9]*\.[0-9]*\.[0-9]*\)$|\1|p' | \
               sort -V | tail -1)"; \
    fi && \
    git init -q /src && \
    git -C /src fetch -q --depth 1 "$REPO" "$REV" && \
    git -C /src -c advice.detachedHead=false checkout -q FETCH_HEAD
WORKDIR /src

# Same flags as upstream release builds (.github/workflows/build.yml).
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    go build -trimpath -buildvcs=false -o /pkg/usr/bin/packer \
        -ldflags "-s -w -X github.com/hashicorp/packer/version.GitCommit=$(git rev-parse --short=8 HEAD)" \
        . && \
    /pkg/usr/bin/packer version

RUN VER="$(cat version/VERSION)" && \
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
        "Homepage: https://www.packer.io/" \
        "Description: tool for building machine images from a single config" \
        > /pkg/DEBIAN/control && \
    dpkg-deb --root-owner-group -Zxz --build /pkg \
        "/dist/packer_${VER}_${ARCH}.deb"
