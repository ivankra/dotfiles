# Builds a Debian package with the latest wasmtime-enabled neovim.
#
# Compiles all nvim-treesitter's parsers to wasm, ships them in the same
# package, enabling treesitter highlighting for all of them out of the box.
#
# To build ./neovim_*.deb:
#   podman build -t neovim - <neovim.Dockerfile
#   podman run --rm -v "$PWD:/out" neovim sh -c 'cp /dist/*.deb /out/'

FROM debian:stable AS nvim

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
        rustup \
        unzip && \
    rustup toolchain install stable --profile minimal && rustup default stable

# Clone neovim repo. NVIM_REV: defaults to latest release tag vX.Y.Z
ARG NVIM_REPO=https://github.com/neovim/neovim.git
ARG NVIM_REV=""
RUN REV="${NVIM_REV:-$(git ls-remote --tags --refs "$NVIM_REPO" | \
        sed -n 's|.*refs/tags/\(v[0-9]\+\.[0-9]\+\.[0-9]\+\)$|\1|p' | sort -V | tail -1)}" && \
    test -n "$REV" && \
    echo "Fetching neovim $REV" && \
    git init -q /src && \
    git -C /src fetch -q --depth=1 "$NVIM_REPO" "$REV" && \
    git -C /src checkout -q FETCH_HEAD

WORKDIR /src

# Build neovim with wasmtime (linked statically into it)
# LIBDIR=lib: parsers go to /usr/lib/nvim like Debian's.
RUN make CMAKE_BUILD_TYPE=Release \
         DEPS_CMAKE_FLAGS="-DENABLE_WASMTIME=ON" \
         CMAKE_EXTRA_FLAGS="-DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib -DENABLE_WASMTIME=ON" && \
    DESTDIR=/pkg cmake --install build && \
    test -d /pkg/usr/lib/nvim/parser && \
    /pkg/usr/bin/nvim --version | tee /dev/stderr | sed -n '1s/^NVIM v//p' | tr - '~' | grep . >/version && \
    /pkg/usr/bin/nvim --clean --headless -c 'lua if not vim._ts_add_language_from_wasm then os.exit(1) end' -c q

# Build treesitter parsers in a separate stage
FROM nvim AS parsers

# Pinned here so a replaced release file fails the build. When a new nvim needs
# other versions, the build fails too, printing the new hash: check and add it.
COPY <<'EOF' /toolchain.sha256
7ed56d152c52437397b9fcaa43cf341f49933cecc1ca291843f0d347c6e2cb3a  tree-sitter-0.27.2-linux-x64.gz
34fcc5c4fa7bdd2058a2a45a03b6eb9a49b03a93b6d52ec750f99b1516d98d33  tree-sitter-0.27.2-linux-arm64.gz
b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4  wasi-sdk-34.0-x86_64-linux.tar.gz
f7e243dff54d60bcc576e94d6166b69f410f2500ae4a9ceef34315be10e77971  wasi-sdk-34.0-arm64-linux.tar.gz
195ddc94f9bc89f45abdabb0b9eea86023d727ba90eac8b35b80f2544fc30572  binaryen-version_132-x86_64-linux.tar.gz
c58562417836c5d0493d89bdefc434933bdc097db641b483df86bcfa557a107f  binaryen-version_132-aarch64-linux.tar.gz
EOF

# Toolchain matching nvim's tree-sitter (cmake.deps/deps.txt): its CLI release,
# and the wasi-sdk and binaryen versions that CLI release pins.
RUN TS_VERSION=$(sed -n 's|^TREESITTER_URL .*/archive/v\([0-9.]*\)\.tar\.gz$|\1|p' /src/cmake.deps/deps.txt) && \
    test -n "$TS_VERSION" || { echo "nvim pins tree-sitter to a commit, not a release:"; \
      grep ^TREESITTER_URL /src/cmake.deps/deps.txt; exit 1; } && \
    case "$(dpkg --print-architecture)" in \
      amd64) TS_ARCH=x64; WASI_ARCH=x86_64; BINARYEN_ARCH=x86_64 ;; \
      arm64) TS_ARCH=arm64; WASI_ARCH=arm64; BINARYEN_ARCH=aarch64 ;; \
      *) echo "Unsupported architecture: $(dpkg --print-architecture)"; exit 1 ;; \
    esac && \
    RAW="https://raw.githubusercontent.com/tree-sitter/tree-sitter/v${TS_VERSION}/crates/loader" && \
    WASI_VERSION=$(curl -fsSL "$RAW/wasi-sdk-version") && \
    BINARYEN_VERSION=$(curl -fsSL "$RAW/binaryen-version") && \
    echo "tree-sitter $TS_VERSION, wasi-sdk $WASI_VERSION, binaryen $BINARYEN_VERSION" && \
    fetch() { \
      curl -fsSLo "/tmp/$1" "$2" && cd /tmp && \
      sha256sum "$1" | tee /dev/stderr | grep -qxFf /toolchain.sha256 || \
        { echo "ERROR: $1: download failed, or its hash is not in toolchain.sha256"; false; }; \
    } && \
    GITHUB=https://github.com && \
    TS="tree-sitter-${TS_VERSION}-linux-${TS_ARCH}.gz" && \
    WASI="wasi-sdk-${WASI_VERSION}-${WASI_ARCH}-linux.tar.gz" && \
    BINARYEN="binaryen-version_${BINARYEN_VERSION}-${BINARYEN_ARCH}-linux.tar.gz" && \
    fetch "$TS" "$GITHUB/tree-sitter/tree-sitter/releases/download/v${TS_VERSION}/tree-sitter-linux-${TS_ARCH}.gz" && \
    fetch "$WASI" "$GITHUB/WebAssembly/wasi-sdk/releases/download/wasi-sdk-${WASI_VERSION%%.*}/$WASI" && \
    fetch "$BINARYEN" "$GITHUB/WebAssembly/binaryen/releases/download/version_${BINARYEN_VERSION}/$BINARYEN" && \
    gunzip -c "/tmp/$TS" >/usr/local/bin/tree-sitter && \
    chmod +x /usr/local/bin/tree-sitter && \
    tree-sitter --version && \
    mkdir -p /opt/wasi-sdk /opt/binaryen && \
    tar -xzf "/tmp/$WASI" --strip-components=1 -C /opt/wasi-sdk && \
    tar -xzf "/tmp/$BINARYEN" --strip-components=1 -C /opt/binaryen && \
    rm "/tmp/$TS" "/tmp/$WASI" "/tmp/$BINARYEN"
ENV TREE_SITTER_WASI_SDK_PATH=/opt/wasi-sdk TREE_SITTER_BINARYEN_PATH=/opt/binaryen

# Clone nvim-treesitter for the grammar list (URL+rev) and queries
ARG NVIM_TREESITTER_REPO=https://github.com/nvim-treesitter/nvim-treesitter.git
ARG NVIM_TREESITTER_REV=main
RUN git clone --filter=blob:none "$NVIM_TREESITTER_REPO" /nvim-treesitter && \
    git -C /nvim-treesitter checkout --quiet "$NVIM_TREESITTER_REV" && \
    echo "$NVIM_TREESITTER_REPO $(git -C /nvim-treesitter log -1 --format='%H %cs')" | tee /nvim-treesitter.version

# Generates parsers.tsv: lang, repo, rev, checkout dir, grammar dir, "generate" or "-"
# Drops parsers that are already bundled with nvim.
COPY <<'EOF' /parsers.lua
local max_tier = tonumber(_G.arg[1])
for lang, parser in vim.spairs(dofile("/nvim-treesitter/lua/nvim-treesitter/parsers.lua")) do
  local info = parser.install_info
  local bundled = vim.uv.fs_stat("/pkg/usr/lib/nvim/parser/" .. lang .. ".so")
  if info and not bundled and (parser.tier or 4) <= max_tier then
    local repo = info.url:gsub("^%a+://", ""):gsub("[^%w._-]", "_")
    local checkout = "/grammars/" .. repo .. "@" .. info.revision
    io.write(table.concat({
      lang, info.url, info.revision, checkout,
      checkout .. "/" .. (info.location or ""),
      info.generate and "generate" or "-",
    }, "\t"), "\n")
  end
end
EOF

# Select all parsers up to MAX_TIER: 1 stable, 2 unstable, 3 unmaintained, 4 unsupported
ARG MAX_TIER=3
RUN VIMRUNTIME=/pkg/usr/share/nvim/runtime /pkg/usr/bin/nvim --clean -l /parsers.lua "$MAX_TIER" >/parsers.tsv && \
    test -s /parsers.tsv && echo "$(wc -l </parsers.tsv) parsers to build"

# Clone parser repos at their pinned revisions, fail if any can't be fetched
RUN cut -f2-4 /parsers.tsv | sort -u | xargs -P8 -L1 sh -c ' \
      git init -q "$2" && cd "$2" || exit 1; \
      for delay in 5 15 0; do \
        git fetch -q --depth=1 "$0" "$1" && git checkout -q FETCH_HEAD && exit; \
        sleep "$delay"; \
      done; \
      echo "FETCH FAILED: $0 $1"; exit 1'

# Compile parsers, network off, biggest parser.c first. For js-generated ones,
# use grammar.json (data) as nvim-treesitter does; never run grammar.js.
RUN --network=none \
    mkdir -p /out/parser /log && \
    cut -f1,5,6 /parsers.tsv | \
    while read -r lang dir gen; do \
      echo "$(stat -c %s "$dir/src/parser.c" 2>/dev/null || echo 999999999) $lang $dir $gen"; \
    done | sort -rn | \
    xargs -P"$(nproc)" -L1 sh -c ' \
      lang=$1 dir=$2; \
      if [ "$3" = generate ] && ! (cd "$dir" && tree-sitter generate src/grammar.json) >"/log/$lang" 2>&1; \
      then echo "$lang FAILED: generate: $(tail -3 "/log/$lang" | tr -s " \n" " ")"; \
      elif [ ! -f "$dir/src/parser.c" ]; then echo "$lang skip: no src/parser.c"; \
      elif tree-sitter build --wasm -o "/out/parser/$lang.wasm" "$dir" >"/log/$lang" 2>&1; then echo "$lang ok"; \
      else rm -f "/out/parser/$lang.wasm"; echo "$lang FAILED: $(tail -3 "/log/$lang" | tr -s " \n" " ")"; fi' | \
    sort | tee /build-report.txt && \
    echo "built $(ls /out/parser | wc -l) of $(wc -l </parsers.tsv)"

# Queries, nvim-treesitter's two plugins, and one to start treesitter highlighting
# for every filetype with a parser (nvim's ftplugins do only for a few)
RUN cd /nvim-treesitter && \
    mkdir -p /out/queries /out/plugin && \
    for q in runtime/queries/*/; do \
      lang=$(basename "$q"); \
      ls /pkg/usr/lib/nvim/parser/"$lang".* >/dev/null 2>&1 || cp -r "$q" "/out/queries/$lang"; \
    done && \
    cp plugin/query_predicates.lua /out/plugin/nvim-treesitter-query-predicates.lua && \
    cp plugin/filetypes.lua /out/plugin/nvim-treesitter-filetypes.lua && \
    printf '%s\n' \
      '-- Start treesitter highlighting for every filetype with a parser.' \
      '-- Off with vim.g.treesitter_autostart = false.' \
      'vim.api.nvim_create_autocmd("FileType", {' \
      '  group = vim.api.nvim_create_augroup("TreesitterAutostart", {}),' \
      '  callback = function(ev)' \
      '    if vim.g.treesitter_autostart ~= false and ev.match ~= "help" then' \
      '      pcall(vim.treesitter.start, ev.buf) -- no-op without a parser' \
      '    end' \
      '  end,' \
      '})' \
      >/out/plugin/treesitter-autostart.lua

# Load and parse with each parser, drop ones that fail. One nvim per parser
# (all of them wouldn't fit in shared 128MiB tree-sitter WASM store).
# A few broken parsers are fine, but fail the build if under 80% are left.
RUN --network=none \
    printf '%s\n' \
      'local lang, path, t = _G.arg[1], _G.arg[2], vim.uv.hrtime()' \
      'assert(vim.treesitter.language.add(lang, { path = path }))' \
      'vim.treesitter.get_string_parser(string.rep("x = 1\n", 2000), lang):parse()' \
      'print(string.format("%.1fms", (vim.uv.hrtime() - t) / 1e6))' \
      >/load-test.lua && \
    cd /out/parser && \
    ls *.wasm | VIMRUNTIME=/pkg/usr/share/nvim/runtime xargs -P"$(nproc)" -I{} sh -c ' \
      if out=$(/pkg/usr/bin/nvim --clean -l /load-test.lua "$(basename {} .wasm)" {} 2>&1); \
      then echo "{} ok $out"; else rm {}; echo "{} DROPPED: $(echo "$out" | tr "\n" " ")"; fi' | \
    sort | tee /load-report.txt && \
    COUNT=$(ls | wc -l) TOTAL=$(wc -l </parsers.tsv) && \
    echo "$COUNT of $TOTAL parsers packaged" | tee -a /load-report.txt && \
    test "$((COUNT * 100))" -ge "$((TOTAL * 80))" && \
    cat /nvim-treesitter.version /build-report.txt /load-report.txt >/wasm-parsers.txt

FROM nvim AS package

# Package parsers into /usr/lib/nvim, not /usr/share/nvim/site,
# where they wouldn't be affected by lazy.nvim's runtimepath trimming.
COPY --from=parsers /out /pkg/usr/lib/nvim
COPY --from=parsers /wasm-parsers.txt /pkg/usr/share/doc/neovim/

# Same alternatives and wrapper scripts as Debian's neovim package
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

# Package "neovim" to replace Debian's neovim + neovim-runtime.
# Epoch 1 so apt never upgrades it back to Debian's neovim.
RUN ARCH=$(dpkg --print-architecture) && \
    VERSION="$(cat /version)+wasm" && \
    mkdir -p debian && touch debian/control && \
    DEPENDS=$(dpkg-shlibdeps -O /pkg/usr/bin/nvim 2>/dev/null | sed -n 's/^shlibs:Depends=//p') && \
    rm -rf debian && \
    test -n "$DEPENDS" && \
    { \
      echo "Package: neovim"; \
      echo "Version: 1:${VERSION}"; \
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
