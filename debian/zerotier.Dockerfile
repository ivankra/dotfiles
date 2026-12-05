# https://github.com/zerotier/ZeroTierOne, packaged with upstream's debian/ dir.
FROM debian:stable

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        debhelper \
        devscripts \
        git \
        libssl-dev \
        pkg-config

# rustybits/Cargo.lock pins crates needing a newer rustc than Debian stable ships.
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs | \
        sh -s -- -y --profile minimal --default-toolchain stable
ENV PATH=/root/.cargo/bin:$PATH

# Latest release tag (plain X.Y.Z, skipping betas and other tags).
RUN REPO=https://github.com/zerotier/ZeroTierOne.git && \
    VERSION="$(git ls-remote --tags --refs --sort=-v:refname "$REPO" | \
        sed -n 's|.*refs/tags/\([0-9]*\.[0-9]*\.[0-9]*\)$|\1|p' | head -1)" && \
    test -n "$VERSION" && echo "Building ZeroTier $VERSION" && \
    git clone --depth=1 -b "$VERSION" "$REPO" /src
WORKDIR /src

# Parallel build with the same flags as debian/rules, so debuild -nc only packages.
RUN make -j"$(nproc)" ZT_OFFICIAL=1 ZT_NONFREE=1 all && \
    make debian && \
    mkdir -p /dist && mv /zerotier-one_*.deb /dist/
