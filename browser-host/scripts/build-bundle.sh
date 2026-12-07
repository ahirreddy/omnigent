#!/usr/bin/env bash
# Build this machine's omnigent-browser-host bundle and its checksum manifest.
#
# Usage: build-bundle.sh [--out DIR] [--cef-root DIR] [--jobs N] [--container]
#   --out DIR       where the bundle, its .sha256 and manifest.json go (default browser-host/dist)
#   --cef-root DIR  an extracted CEF minimal distribution (default: fetch and verify the pin)
#   --jobs N        parallel build jobs (default: CPU count)
#   --container     Linux: build in linux-bundle.Dockerfile's Debian 11 image (glibc 2.31), as
#                   releases do; PIP_INDEX_URL may name a PyPI mirror for the image's CMake
#
# Platforms: linux-x86_64, linux-arm64, darwin-arm64. Linux fetches CEF with fetch-cef-linux.sh;
# macOS reuses the Mac app's apps/apple/scripts/fetch-cef.sh. libjpeg-turbo is linked
# statically. The archive is deterministic for a given build: sorted entries, fixed owner and
# mtime. It carries license notices under licenses/: Omnigent's, CEF's, Chromium's
# CREDITS.html and libjpeg-turbo's; packing fails without one, or when a Linux file needs a
# glibc newer than 2.31 (package_bundle.py --max-glibc). manifest.json has the shape of
# omnigent/runner/browser_provisioning/host_release.json; runners take it through
# OMNIGENT_BROWSER_HOST_MANIFEST. Prints the manifest path.
#
# Build dependencies: CMake 3.21+, a C++20 compiler, static libjpeg-turbo on Linux, and a Python with the
# zstandard module (the repository's .venv, or OMNIGENT_BUNDLE_PYTHON). On Linux the linker also needs the libraries libcef.so loads
# (`omnigent browser install --system-packages` names and installs them).
set -euo pipefail

die() { echo "build-bundle: error: $*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$HOST_DIR/.." && pwd)"
OUT="$HOST_DIR/dist"
CEF_ROOT=""
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
CONTAINER=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="${2:-}"; shift 2 ;;
    --cef-root) CEF_ROOT="${2:-}"; shift 2 ;;
    --jobs) JOBS="${2:-}"; shift 2 ;;
    --container) CONTAINER=1; shift ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) die "unknown argument '$1'" ;;
  esac
done

# CEF's CMake guesses x86_64 on Linux aarch64 (it checks for "arm64"), so the arch is explicit.
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64|Linux-amd64) PLATFORM=linux-x86_64; CEF_ARCH=x86_64 ;;
  Linux-aarch64|Linux-arm64) PLATFORM=linux-arm64; CEF_ARCH=arm64 ;;
  Darwin-arm64) PLATFORM=darwin-arm64; CEF_ARCH=arm64 ;;
  *) die "unsupported platform $(uname -s) $(uname -m)" ;;
esac
# A copy of the tree without .git (a build VM) names its commit in OMNIGENT_BUNDLE_COMMIT.
COMMIT="${OMNIGENT_BUNDLE_COMMIT:-$(git -C "$REPO_DIR" rev-parse HEAD 2>/dev/null || echo unknown)}"

if [[ "$CONTAINER" == 1 ]]; then
  [[ "$PLATFORM" == linux-* ]] || die "--container builds Linux bundles only"
  command -v docker >/dev/null 2>&1 || die "--container needs docker"
  # The image may not reach CEF's CDN; fetch and verify the pin here.
  [[ -n "$CEF_ROOT" ]] || CEF_ROOT="$("$SCRIPT_DIR/fetch-cef-linux.sh")"
  mkdir -p "$OUT"
  OUT="$(cd "$OUT" && pwd)"
  CEF_ROOT="$(cd "$CEF_ROOT" && pwd)"
  IMAGE=omnigent-browser-host-build:bullseye
  docker build -q -t "$IMAGE" --build-arg "PIP_INDEX_URL=${PIP_INDEX_URL:-https://pypi.org/simple}" \
    -f "$SCRIPT_DIR/linux-bundle.Dockerfile" "$SCRIPT_DIR" >&2
  exec docker run --rm --user "$(id -u):$(id -g)" \
    -e "OMNIGENT_BUNDLE_COMMIT=$COMMIT" -e OMNIGENT_BUNDLE_CONTAINER=1 \
    -v "$REPO_DIR:$REPO_DIR" -v "$CEF_ROOT:$CEF_ROOT:ro" -v "$OUT:$OUT" -w "$REPO_DIR" "$IMAGE" \
    bash "$SCRIPT_DIR/build-bundle.sh" --out "$OUT" --cef-root "$CEF_ROOT" --jobs "$JOBS"
fi

PYTHON="${OMNIGENT_BUNDLE_PYTHON:-}"
if [[ -z "$PYTHON" ]]; then
  if [[ -x "$REPO_DIR/.venv/bin/python" ]]; then PYTHON="$REPO_DIR/.venv/bin/python"; else PYTHON=python3; fi
fi
"$PYTHON" -c 'import zstandard' 2>/dev/null \
  || die "$PYTHON has no zstandard module; set OMNIGENT_BUNDLE_PYTHON to one that does"
for tool in cmake c++; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool '$tool' not found on PATH"
done

if [[ -z "$CEF_ROOT" ]]; then
  if [[ "$PLATFORM" == linux-* ]]; then
    CEF_ROOT="$("$SCRIPT_DIR/fetch-cef-linux.sh")"
  else
    "$REPO_DIR/apps/apple/scripts/fetch-cef.sh" --arch arm64 >&2
    vendor="$REPO_DIR/apps/apple/Vendor/cef"
    read -r version distribution _arch _layout source_tag < "$vendor/out/CEF_VERSION"
    CEF_ROOT="$vendor/dist${source_tag:+-$source_tag}/cef_binary_${version}_macosarm64_${distribution}"
  fi
fi
[[ -d "$CEF_ROOT/include" ]] || die "no CEF distribution at '$CEF_ROOT'"
CEF_NAME="$(basename "$CEF_ROOT")"
CEF_VERSION="${CEF_NAME#cef_binary_}"
CEF_VERSION="${CEF_VERSION%_*_minimal}"
VERSION="$(sed -n 's/^project(omnigent_browser_host VERSION \([0-9.]*\).*/\1/p' "$HOST_DIR/CMakeLists.txt")"
[[ -n "$VERSION" ]] || die "cannot read the host version from CMakeLists.txt"

# The image's compiler gets its own build tree.
BUILD="$HOST_DIR/build/bundle-$PLATFORM${OMNIGENT_BUNDLE_CONTAINER:+-container}"
echo "build-bundle: building $PLATFORM $VERSION with CEF $CEF_VERSION in $BUILD" >&2
configure=(-DCEF_ROOT="$CEF_ROOT" -DCMAKE_BUILD_TYPE=Release -DPROJECT_ARCH="$CEF_ARCH" -DRB_STATIC_JPEG=ON)
pack_options=(--platform "$PLATFORM" --version "$VERSION")
if [[ "$PLATFORM" == darwin-* ]]; then
  # The final executable's load command does not record a newer target in an input archive.
  minimum=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$HOST_DIR/mac/Info.plist.in")
  mac_target=(-DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum" -DCMAKE_OSX_ARCHITECTURES="$CEF_ARCH")
  jpeg_build="$BUILD/bundle-jpeg"
  cmake -S "$HOST_DIR/cmake/bundle-jpeg" -B "$jpeg_build" "${mac_target[@]}" >&2
  CMAKE_BUILD_PARALLEL_LEVEL="$JOBS" cmake --build "$jpeg_build" >&2
  jpeg_archive="$jpeg_build/stage/lib/libjpeg.a"
  configure+=("${mac_target[@]}" -DJPEG_INCLUDE_DIR:PATH="$jpeg_build/stage/include"
              -DJPEG_LIBRARY:FILEPATH="$jpeg_archive" -DJPEG_LIBRARY_RELEASE:FILEPATH="$jpeg_archive")
  pack_options+=(--macos-jpeg "$jpeg_archive")
fi
cmake -S "$HOST_DIR" -B "$BUILD" "${configure[@]}" >&2
cmake --build "$BUILD" -j "$JOBS" --target omnigent-browser-host >&2

if [[ "$PLATFORM" == linux-* ]]; then
  # Nothing but CEF's own libraries may be missing; libjpeg is linked in.
  if ldd "$BUILD/host/omnigent-browser-host" | grep -i 'libjpeg' >&2; then
    die "the host still links libjpeg dynamically"
  fi
  # CEF's Linux libcef.so carries debug info (2.4 GB on arm64); runners need none of it.
  command -v strip >/dev/null 2>&1 || die "required tool 'strip' not found on PATH"
  find "$BUILD/host" -maxdepth 1 -type f \( -name '*.so' -o -name '*.so.*' \
    -o -name omnigent-browser-host \) -exec strip --strip-unneeded {} +
else
  if otool -L "$BUILD/host/omnigent-browser-host.app/Contents/MacOS/omnigent-browser-host" \
      | grep -i 'jpeg' >&2; then
    die "the host still links libjpeg dynamically"
  fi
fi

# libjpeg-turbo is linked in, so its license ships, from the installation the build linked.
NOTICES="$BUILD/notices"
rm -rf "$NOTICES"
mkdir -p "$NOTICES"
JPEG_LIBRARY="$(sed -n 's/^JPEG_LIBRARY_RELEASE:FILEPATH=//p' "$BUILD/CMakeCache.txt")"
[[ -f "$JPEG_LIBRARY" ]] || die "CMakeCache.txt names no linked libjpeg (got '$JPEG_LIBRARY')"
JPEG_DOCS="$(cd "$(dirname "$JPEG_LIBRARY")/.." && pwd -P)/share/doc/libjpeg-turbo"
if [[ -f "$JPEG_DOCS/LICENSE.md" && -f "$JPEG_DOCS/README.ijg" ]]; then
  cat "$JPEG_DOCS/LICENSE.md" "$JPEG_DOCS/README.ijg" >"$NOTICES/libjpeg-turbo-LICENSE.txt"
elif JPEG_PACKAGE="$(dpkg-query -S "$JPEG_LIBRARY" 2>/dev/null)"; then
  # Debian and Ubuntu: the package's copyright file holds all of libjpeg-turbo's licenses.
  cp "/usr/share/doc/${JPEG_PACKAGE%%:*}/copyright" "$NOTICES/libjpeg-turbo-LICENSE.txt"
else
  die "no libjpeg-turbo license for $JPEG_LIBRARY: neither $JPEG_DOCS nor a dpkg package has one"
fi

mkdir -p "$OUT"
"$PYTHON" "$SCRIPT_DIR/package_bundle.py" \
  --host-dir "$BUILD/host" "${pack_options[@]}" \
  --cef-version "$CEF_VERSION" --commit "$COMMIT" --out "$OUT" \
  --notice "omnigent-LICENSE.txt=$REPO_DIR/LICENSE" \
  --notice "omnigent-NOTICE.txt=$REPO_DIR/NOTICE" \
  --notice "cef-LICENSE.txt=$CEF_ROOT/LICENSE.txt" \
  --notice "chromium-CREDITS.html=$CEF_ROOT/CREDITS.html" \
  --notice "libjpeg-turbo-LICENSE.txt=$NOTICES/libjpeg-turbo-LICENSE.txt"
