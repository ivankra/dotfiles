# yt-dlp + ffmpeg + deno (JS runtime for YouTube challenges)

FROM debian:sid-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LC_ALL=C.UTF-8 \
    PATH=/opt/yt-dlp/bin:$PATH

RUN apt-get update -y && \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        ffmpeg \
        python3 \
        python3-venv \
        unzip && \
    rm -rf /var/lib/apt/lists/*

RUN ARCH=$(uname -m) && \
    curl -fL -o /tmp/deno.zip \
        "https://github.com/denoland/deno/releases/latest/download/deno-${ARCH}-unknown-linux-gnu.zip" && \
    unzip /tmp/deno.zip deno -d /usr/local/bin && \
    rm -f /tmp/deno.zip && \
    deno --version

RUN python3 -m venv /opt/yt-dlp && \
    pip install --no-cache-dir -U pip

# Git tip; layer rebuilds when master changes.
ADD https://github.com/yt-dlp/yt-dlp/archive/master.tar.gz /tmp/yt-dlp.tar.gz
RUN pip install --no-cache-dir "yt-dlp[default,curl-cffi] @ file:///tmp/yt-dlp.tar.gz" && \
    rm /tmp/yt-dlp.tar.gz && \
    yt-dlp --version

CMD ["yt-dlp", "--help"]
