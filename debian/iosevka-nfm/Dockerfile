FROM debian:stable

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        equivs \
        git \
        nodejs \
        npm \
        ttfautohint \
        python3 \
        python3-fontforge \
        fontforge

WORKDIR /src/iosevka

# Release tags are passed in by the Makefile, so a new release busts the cache
# from here on (a `curl releases/latest` inside RUN would stay cached forever).
ARG IOSEVKA_TAG
RUN test -n "$IOSEVKA_TAG" && \
    git clone --branch="$IOSEVKA_TAG" --depth=1 https://github.com/be5invis/Iosevka.git .

RUN npm ci

COPY iosevka.toml ./private-build-plans.toml
RUN npm run build -- ttf::Iosevka
RUN mkdir -p /dist/iosevka && cp -R ./dist/Iosevka/TTF/Iosevka*.ttf /dist/iosevka/

# Iosevka NFM variant for nvim
RUN sed -i 's/\.Iosevka/.IosevkaNerdFontMono/' ./private-build-plans.toml && \
    sed -i 's/family = .*/family = "Iosevka NFM"/' ./private-build-plans.toml && \
    sed -i 's/spacing = .*/spacing = "fixed"/' ./private-build-plans.toml && \
    rm -rf ./dist && \
    npm run build -- ttf::IosevkaNerdFontMono

# Patch using nerd fonts font-patcher.
ARG NF_TAG
RUN test -n "$NF_TAG" && \
    git clone --filter=blob:none --sparse --branch="$NF_TAG" --depth=1 https://github.com/ryanoasis/nerd-fonts.git /src/nf && \
    cd /src/nf && \
    git sparse-checkout init --no-cone && \
    git sparse-checkout set --skip-checks '/*' '!/patched-fonts' '!/src/unpatched-fonts'

RUN export PYTHONIOENCODING=utf-8; \
    for font in /src/iosevka/dist/IosevkaNerdFontMono/TTF/*.ttf; do \
      rm -rf /tmp/nf && \
      mkdir -p /tmp/nf && \
      fontforge -script /src/nf/font-patcher \
        --complete \
        --careful \
        --outputdir /tmp/nf \
        --makegroups 0 \
        "$font" && \
      mv /tmp/nf/*.ttf /dist/iosevka/ || exit 1; \
    done

# Build debian package at /dist/fonts-iosevka-nfm_*.deb.
# Replaces/conflicts with stock fonts-iosevka so debian updates don't stomp over it.
# Version carries both tags plus a build timestamp, so any rebuild (including
# iosevka.toml changes) is an upgrade for apt.
RUN { \
      echo "Package: fonts-iosevka-nfm"; \
      echo "Provides: fonts-iosevka"; \
      echo "Conflicts: fonts-iosevka"; \
      echo "Replaces: fonts-iosevka"; \
      echo "Version: ${IOSEVKA_TAG#v}+nf${NF_TAG#v}+$(date -u +%Y%m%d%H%M)"; \
      echo "Section: dotfiles"; \
      echo "Priority: optional"; \
      echo "Maintainer: none"; \
      echo "Architecture: all"; \
      echo "Description: Iosevka - Slender typeface for code, from code"; \
      echo "Copyright: LICENSE.md"; \
      echo "Readme: README.md"; \
      echo; \
      echo -n "Files:"; \
      for f in /dist/iosevka/*.ttf; do \
        echo " $f /usr/share/fonts/truetype/iosevka"; \
      done; \
    } >control && \
    equivs-build control && \
    mv *.deb /dist
