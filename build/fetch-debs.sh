#!/usr/bin/env bash
# Make an apt repository in a folder:   build/fetch-debs.sh amd64|arm64 FOLDER PACKAGE...
# It holds the packages and everything they depend on. apt resolves them as if nothing were installed, so
# even a minimal Ubuntu has what it needs. Signatures are checked here, on download.
# SATISFY="a, b | c" adds packages for a Debian dependency line too.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${1:?amd64 or arm64}"; DEBS="$(realpath "${2:?folder}")"; shift 2
case "$ARCH" in amd64) MIRROR=http://archive.ubuntu.com/ubuntu ;; arm64) MIRROR=http://ports.ubuntu.com/ubuntu-ports ;; *) echo "amd64 or arm64" >&2; exit 2 ;; esac
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o work/docker.asc
curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc -o work/pgdg.asc
docker run --rm -e ARCH="$ARCH" -e MIRROR="$MIRROR" -e PKGS="$*" -e SATISFY="${SATISFY:-}" -v "$DEBS:/debs" \
  -v "$PWD/work/docker.asc:/docker.asc:ro" -v "$PWD/work/pgdg.asc:/pgdg.asc:ro" ubuntu:24.04 bash -euc '
  export DEBIAN_FRONTEND=noninteractive
  apt-get -qq update >/dev/null; apt-get -qq install -y --no-install-recommends ca-certificates gnupg apt-utils >/dev/null 2>&1
  gpg --show-keys --with-colons /docker.asc | grep -q "^fpr:::::::::9DC858229FC7DD38854AE2D88D81803C0EBFCD88:" || { echo "wrong Docker key" >&2; exit 1; }
  gpg --show-keys --with-colons /pgdg.asc | grep -q "^fpr:::::::::B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8:" || { echo "wrong PostgreSQL key" >&2; exit 1; }
  mkdir -p /a/lists/partial /a/cache/archives/partial /a/etc; : > /a/status; cp /docker.asc /pgdg.asc /a/; chmod 644 /a/*.asc
  k=/usr/share/keyrings/ubuntu-archive-keyring.gpg
  for s in noble noble-updates noble-security; do echo "deb [arch=$ARCH signed-by=$k] $MIRROR $s main universe"; done > /a/etc/sources.list
  echo "deb [arch=$ARCH signed-by=/a/docker.asc] https://download.docker.com/linux/ubuntu noble stable" >> /a/etc/sources.list
  echo "deb [arch=$ARCH signed-by=/a/pgdg.asc] https://apt.postgresql.org/pub/repos/apt noble-pgdg main" >> /a/etc/sources.list
  o="-o APT::Architecture=$ARCH -o APT::Architectures=$ARCH -o Dir::Etc::SourceList=/a/etc/sources.list -o Dir::Etc::SourceParts=/dev/null -o Dir::State::Lists=/a/lists -o Dir::State::status=/a/status -o Dir::Cache=/a/cache -o APT::Sandbox::User=root"
  apt-get $o -qq update
  apt-get $o -qq -y --no-install-recommends --download-only install $PKGS >/dev/null
  [ -z "$SATISFY" ] || apt-get $o -qq -y --no-install-recommends --download-only satisfy "$SATISFY" >/dev/null
  cp /a/cache/archives/*.deb /debs/
  cd /debs && for f in *%3a*; do [ ! -e "$f" ] || mv "$f" "${f//%3a/.}"; done   # apt decodes %3a in a file: path
  apt-ftparchive packages . > Packages
  chown -R '"$(id -u):$(id -g)"' /debs'
