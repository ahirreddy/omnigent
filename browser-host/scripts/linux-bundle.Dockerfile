# The image Linux host bundles build in (build-bundle.sh --container). Debian 11 has glibc 2.31,
# so the host runs on Debian 11+, Ubuntu 20.04+ and RHEL 9 runners.
FROM debian:bullseye

# A C++20 compiler, static libjpeg-turbo, strip and objdump, and the libraries libcef.so links.
# Debian 11 is served from archive.debian.org now.
RUN sed -i 's|http://deb.debian.org/|http://archive.debian.org/|g' /etc/apt/sources.list \
  && apt-get update \
  && apt-get install -y --no-install-recommends \
    binutils build-essential ca-certificates libjpeg62-turbo-dev python3-venv \
    libasound2 libatk-bridge2.0-0 libatk1.0-0 libatspi2.0-0 libcairo2 libcups2 libdbus-1-3 \
    libdrm2 libexpat1 libgbm1 libglib2.0-0 libnspr4 libnss3 libpango-1.0-0 libx11-6 libxcb1 \
    libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2 \
  && rm -rf /var/lib/apt/lists/*

# Debian 11's CMake predates the 3.21 CEF needs; zstandard packs the archive.
ARG PIP_INDEX_URL=https://pypi.org/simple
RUN python3 -m venv /opt/bundle \
  && /opt/bundle/bin/pip install --no-cache-dir --index-url "$PIP_INDEX_URL" \
    "cmake>=3.21,<4" "zstandard==0.25.0"
ENV PATH=/opt/bundle/bin:$PATH OMNIGENT_BUNDLE_PYTHON=/opt/bundle/bin/python
