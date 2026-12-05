DOCKER := $(or $(shell command -v podman docker container 2>/dev/null | head -1),docker)

# Release tags to build; looked up from GitHub when empty.
# Override to pin, e.g. `make IOSEVKA_TAG=v34.9.2 NF_TAG=v3.5.1`.
IOSEVKA_TAG ?=
NF_TAG ?=

# Prints the latest release tag of a GitHub repo (no API, no rate limit).
latest_tag = curl -fsSLo /dev/null -w '%{url_effective}' 'https://github.com/$(1)/releases/latest' | sed -n 's,.*/releases/tag/,,p'

.PHONY: iosevka sh clean

# Always rebuilds (cheap when cached); a new release tag busts the cache.
# Output replaces the previous one; it's chowned to the owner of the mounted
# dir so rootful docker doesn't leave root-owned files (rootless podman maps
# container root to you already).
iosevka:
	iosevka_tag=$(or $(IOSEVKA_TAG),$$($(call latest_tag,be5invis/Iosevka))) && \
	nf_tag=$(or $(NF_TAG),$$($(call latest_tag,ryanoasis/nerd-fonts))) && \
	test -n "$$iosevka_tag" && test -n "$$nf_tag" && \
	echo "Building Iosevka $$iosevka_tag with Nerd Fonts $$nf_tag" && \
	$(DOCKER) build --pull -f Dockerfile -t iosevka-builder \
	  --build-arg IOSEVKA_TAG="$$iosevka_tag" \
	  --build-arg NF_TAG="$$nf_tag" .
	$(DOCKER) run --rm -v "$$PWD:/host" iosevka-builder bash -c \
	  'rm -rf /host/iosevka /host/fonts-iosevka*.deb && \
	   cp -R /dist/. /host && \
	   chown -R --reference=/host /host/iosevka /host/fonts-iosevka*.deb' \
	  || (rm -rf iosevka fonts-iosevka*.deb iosevka.cid && \
	      $(DOCKER) run --cidfile iosevka.cid iosevka-builder && \
	      $(DOCKER) cp "`cat iosevka.cid`:/dist/." . && \
	      $(DOCKER) rm "`cat iosevka.cid`" && \
	      rm -f iosevka.cid)

sh:
	$(DOCKER) run --rm -it iosevka-builder /bin/bash

clean:
	$(DOCKER) image rm -f iosevka-builder
	rm -rf iosevka iosevka.cid
	rm -f fonts-iosevka*.deb
