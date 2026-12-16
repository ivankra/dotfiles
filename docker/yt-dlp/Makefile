BIN := $(HOME)/.local/bin/yt-dlp

build:
	podman build -t yt-dlp .
	$(MAKE) launcher

rebuild:
	podman build -t yt-dlp --no-cache .
	$(MAKE) launcher

launcher:
	printf '#!/bin/sh\nexec %s yt-dlp yt-dlp "$$@"\n' $(abspath ../dr) >$(BIN)
	chmod +x $(BIN)
