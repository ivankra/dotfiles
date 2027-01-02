# Usage:
# $ make <package>         build for the host architecture
# $ make <package>-<arch>  build for <arch> (Docker packages except
#                          ARCH_INDEP_PACKAGES; foreign arches run under
#                          qemu-user-static emulation)
#
# Debugging docker builds: make <package>[-<arch>]-sh to build and jump to
# shell at the end of build script, before copying files out from it.

MAKEFLAGS += --no-builtin-rules

DOCKER = podman
PLATFORM ?= linux/$(shell dpkg --print-architecture)

EQUIVS_PACKAGES = $(patsubst %.control,%,$(wildcard *.control))
DOCKER_PACKAGES = $(patsubst %.Dockerfile,%,$(wildcard *.Dockerfile))
SHELL_PACKAGES = $(patsubst %.sh,%,$(wildcard *.sh))

# Docker packages that build Architecture: all debs, so have no per-arch
# targets. Every other Docker package is buildable for each of ARCHES.
ARCH_INDEP_PACKAGES = auto-chrony auto-resize-disk cinnamon-user-hostname \
	etc-issue slim-gnome vm-scroll vm-share
ARCH_DEP_PACKAGES = $(filter-out $(ARCH_INDEP_PACKAGES),$(DOCKER_PACKAGES))
ARCHES = amd64 arm64

.PHONY: all clean
all: $(EQUIVS_PACKAGES) $(DOCKER_PACKAGES) $(SHELL_PACKAGES)

# Recipe-less explicit targets so shell completion lists them
$(DOCKER_PACKAGES) $(addsuffix -sh,$(DOCKER_PACKAGES)) $(SHELL_PACKAGES):

clean:
	rm -f *.deb

# $(call docker_build,<platform>[,sh]) builds $< for <platform> as image
# builder-$@ and copies out its /dist/, where the Dockerfile must place the
# final product. With "sh", opens a shell in the image first and keeps it.
define docker_build
	$(DOCKER) build --platform=$(1) -f $< -t builder-$@ .
	$(if $(2),$(DOCKER) run --rm -it --platform=$(1) builder-$@ /bin/bash)
	cid=$$($(DOCKER) create --platform=$(1) builder-$@) && \
	  { $(DOCKER) cp "$$cid:/dist/." ./; rc=$$?; $(DOCKER) rm "$$cid" >/dev/null; exit $$rc; }
	$(if $(2),,$(DOCKER) image rm builder-$@)
endef

%: %.Dockerfile
	$(call docker_build,$(PLATFORM))

%-sh: %.Dockerfile
	$(call docker_build,$(PLATFORM),sh)

define arch_tmpl
$(addsuffix -$(1),$(ARCH_DEP_PACKAGES)): %-$(1): %.Dockerfile
	$$(call docker_build,linux/$(1))

$(addsuffix -$(1)-sh,$(ARCH_DEP_PACKAGES)): %-$(1)-sh: %.Dockerfile
	$$(call docker_build,linux/$(1),sh)
endef

$(foreach arch,$(ARCHES),$(eval $(call arch_tmpl,$(arch))))

%: %.sh
	./$<

# Build a package out of each *.control file with equivs-build
get_version = $(shell sed -n 's/^Version: *//p' $(1).control)

define equivs_tmpl
$(1): $(1)_$(call get_version,$(1))_all.deb
	@echo "Built $$<"

$(1)_$(call get_version,$(1))_all.deb: $(1).control
	equivs-build $$<
endef

$(foreach pkg,$(EQUIVS_PACKAGES),$(eval $(call equivs_tmpl,$(pkg))))
