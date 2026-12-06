#!/usr/bin/env bash
# Install Node.js, npm and the build tools on Ubuntu 24.04 with no internet:
#   sudo bash install-requirements.sh [more packages from debs/, such as postgresql-18 nginx]
# postgresql-18 and nginx start as soon as they are installed, and nginx takes port 80, so they are only
# installed when named. The Docker package (install.sh) needs none of this.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
die() { echo "STOP: $*" >&2; exit 1; }
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 24.04 ]] || die "this package is for Ubuntu 24.04"
[[ "$(dpkg --print-architecture)" == "$(cat ARCH)" ]] || die "this package is for $(cat ARCH): use the other zip"
[[ $EUID -eq 0 ]] || die "run it with sudo"
archive="$(echo node/node-v*.tar.xz)"; node="/opt/$(basename "$archive" .tar.xz)"
for b in node npm npx; do
  l="/usr/local/bin/$b"
  [[ ! -e "$l" && ! -L "$l" ]] || [[ "$(readlink "$l")" == /opt/node-v* ]] || die "$l is from another Node.js: remove that first"
done
echo "==> Checking the files"
sha256sum --quiet -c SHA256SUMS || die "some files are damaged or missing: copy and unzip the package again"

echo "==> Installing the Ubuntu packages"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT; chmod 755 "$t"
cp -r debs "$t/debs"; mkdir -p "$t/lists/partial"
echo "deb [trusted=yes] file:$t/debs ./" > "$t/sources.list"
o=(-o "Dir::Etc::SourceList=$t/sources.list" -o Dir::Etc::SourceParts=/dev/null -o "Dir::State::Lists=$t/lists" -o APT::Sandbox::User=root)
export DEBIAN_FRONTEND=noninteractive
apt-get "${o[@]}" -qq update
xargs -a PACKAGES apt-get "${o[@]}" install -y -qq --no-install-recommends "$@"
apt-get "${o[@]}" satisfy -y -qq --no-install-recommends "$(cat CHROME_DEPS)"

echo "==> Installing Node.js"
mkdir -p "$node"; tar -xJf "$archive" -C "$node" --strip-components=1 --no-same-owner
for b in node npm npx; do ln -sfn "$node/bin/$b" "/usr/local/bin/$b"; done
echo "==> Done: node $(/usr/local/bin/node -v), npm $(PATH="/usr/local/bin:$PATH" npm -v)"
