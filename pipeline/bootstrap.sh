#!/bin/sh
# Installs the pinned external CLIs the maqs pipeline uses, on macOS (Homebrew) and
# Ubuntu 24.04 (release binaries or source builds). `--check` installs nothing: it prints each
# tool's version and fails only when one is missing; `maqs check-tools` compares them with the pins.
# Pins here must match maqs/tools.py PINS; `maqs check-tools` is the authority.
# On Ubuntu nothing is installed unverified: each download must match its pinned SHA-256
# (in install_ubuntu, per architecture) and each source clone its pinned commit (below),
# because a release asset or a tag can change after it was pinned. A version bump updates both.
set -eu

VERSATILES_VERSION="5.16.0"
PMTILES_VERSION="1.31.2"
OSMIUM_VERSION="1.19.1"
LIBOSMIUM_VERSION="2.23.1"
TIPPECANOE_VERSION="2.79.0"

# The commit each version's tag names: `git ls-remote <url> 'refs/tags/<tag>' 'refs/tags/<tag>^{}'`,
# the `^{}` line for an annotated tag. These three tags are lightweight.
LIBOSMIUM_COMMIT="97dccf105391d410701ae8bd52170dc0ee041373"
OSMIUM_COMMIT="18ac055a71ffebefb3b7407c0d324e2532770a79"
TIPPECANOE_COMMIT="68ab8dcc229f95b8b25877697d5e8d66783af503"

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

os="$(uname -s)"
arch="$(uname -m)"

have() { command -v "$1" >/dev/null 2>&1; }

# fetch_verified dest url sha256: downloads url to dest, then stops unless its SHA-256 is sha256.
fetch_verified() {
  curl -fsSL -o "$1" "$2"
  printf '%s  %s\n' "$3" "$1" | sha256sum -c - || { echo "$2 does not match its pinned SHA-256" >&2; exit 1; }
}

# clone_at dir url tag commit: clones tag into dir, then stops unless the checkout is commit.
clone_at() {
  git clone -q --depth 1 -b "$3" "$2" "$1"
  [ "$(git -C "$1" rev-parse HEAD)" = "$4" ] || { echo "$2 tag $3 is not commit $4" >&2; exit 1; }
}

version_of() {
  case "$1" in
    versatiles) versatiles --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 ;;
    pmtiles)    pmtiles version 2>/dev/null | head -1 | sed -E 's/^pmtiles ([^,]+),.*/\1/' ;;
    osmium)     osmium --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 ;;
    tippecanoe) tippecanoe --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 ;;
  esac
}

report() {
  status=0
  for tool in versatiles pmtiles osmium tippecanoe; do
    if have "$tool"; then
      printf '%-11s %s\n' "$tool" "$(version_of "$tool")"
    else
      printf '%-11s missing\n' "$tool"; status=1
    fi
  done
  return $status
}

if [ "$CHECK_ONLY" = 1 ]; then report; exit $?; fi

install_macos() {
  have brew || { echo "Homebrew is required on macOS" >&2; exit 1; }
  brew tap versatiles-org/versatiles >/dev/null
  brew install versatiles pmtiles osmium-tool tippecanoe
}

install_ubuntu() {
  sudo apt-get update -q
  sudo apt-get install -y -q curl ca-certificates build-essential cmake git \
    libboost-program-options-dev libbz2-dev zlib1g-dev libexpat1-dev liblz4-dev \
    nlohmann-json3-dev libprotozero-dev libsqlite3-dev

  # The SHA-256 digest GitHub records for each release asset:
  # `gh release view v<version> -R <owner/repo> --json assets`, each asset's `digest`.
  case "$arch" in
    x86_64)
      vt_arch="x86_64"; pm_arch="x86_64"
      vt_sha256="6b3bc8e11c8f586e8de222d3f27266ee6e3ab77d7ae2f70555a4a8d71639d891"
      pm_sha256="3ed7dbf4ec2e6dfe5e25b6f70d1ffc932729f93c86db353bf514dd71010a312f" ;;
    aarch64|arm64)
      vt_arch="aarch64"; pm_arch="arm64"
      vt_sha256="48b6a5265e6d41e3e870cccfb15c34271dcc6bf304d30c2a0ce0a04c7d20eeff"
      pm_sha256="f8bd47e7ea866863489cad588fbaf2f31f42e5821f7a03f009b3769f05801cb1" ;;
    *) echo "unsupported arch $arch" >&2; exit 1 ;;
  esac

  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  if [ "$(version_of versatiles)" != "$VERSATILES_VERSION" ]; then
    fetch_verified "$tmp/versatiles.deb" \
      "https://github.com/versatiles-org/versatiles-rs/releases/download/v${VERSATILES_VERSION}/versatiles-linux-gnu-${vt_arch}.deb" \
      "$vt_sha256"
    sudo dpkg -i "$tmp/versatiles.deb"
  fi
  # The deb installs to /usr/bin; CI caches and looks in /usr/local/bin. Put a real copy
  # there, not a link: the cache restores a link as a link, and its target is not cached.
  # Replace a link, a missing or stale binary; keep a regular one at the pinned version.
  if [ -x /usr/bin/versatiles ]; then
    local_vt=/usr/local/bin/versatiles
    if [ -L "$local_vt" ] || [ ! -x "$local_vt" ] \
      || [ "$("$local_vt" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)" != "$VERSATILES_VERSION" ]; then
      sudo install -m 0755 /usr/bin/versatiles "$local_vt"
    fi
  fi
  if [ "$(version_of pmtiles)" != "$PMTILES_VERSION" ]; then
    fetch_verified "$tmp/pmtiles.tgz" \
      "https://github.com/protomaps/go-pmtiles/releases/download/v${PMTILES_VERSION}/go-pmtiles_${PMTILES_VERSION}_Linux_${pm_arch}.tar.gz" \
      "$pm_sha256"
    tar -xzf "$tmp/pmtiles.tgz" -C "$tmp" pmtiles
    sudo install -m 0755 "$tmp/pmtiles" /usr/local/bin/pmtiles
  fi
  if [ "$(version_of osmium)" != "$OSMIUM_VERSION" ]; then
    clone_at "$tmp/libosmium" https://github.com/osmcode/libosmium "v${LIBOSMIUM_VERSION}" "$LIBOSMIUM_COMMIT"
    clone_at "$tmp/osmium-tool" https://github.com/osmcode/osmium-tool "v${OSMIUM_VERSION}" "$OSMIUM_COMMIT"
    cmake -S "$tmp/osmium-tool" -B "$tmp/osmium-build" -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF \
      -DOSMIUM_INCLUDE_DIR="$tmp/libosmium/include" >/dev/null
    cmake --build "$tmp/osmium-build" -j "$(nproc)" >/dev/null
    sudo install -m 0755 "$tmp/osmium-build/src/osmium" /usr/local/bin/osmium
  fi
  if [ "$(version_of tippecanoe)" != "$TIPPECANOE_VERSION" ]; then
    clone_at "$tmp/tippecanoe" https://github.com/felt/tippecanoe "${TIPPECANOE_VERSION}" "$TIPPECANOE_COMMIT"
    make -C "$tmp/tippecanoe" -j "$(nproc)" >/dev/null
    sudo make -C "$tmp/tippecanoe" install >/dev/null
  fi
}

case "$os" in
  Darwin) install_macos ;;
  Linux)  install_ubuntu ;;
  *) echo "unsupported OS $os" >&2; exit 1 ;;
esac

report
