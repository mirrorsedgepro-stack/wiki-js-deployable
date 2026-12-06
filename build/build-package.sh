#!/usr/bin/env bash
# Make dist/wikijs-offline-3.7.0-ubuntu24.04-<arch>.zip:   build/build-package.sh amd64|arm64
# Needs the internet and Docker. Images for the target go straight to files with skopeo (in a container):
# `docker pull --platform` would replace this host's own images of the same name.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${1:?amd64 or arm64}"
case "$ARCH" in amd64|arm64) ;; *) echo "amd64 or arm64" >&2; exit 2 ;; esac
NAME="wikijs-offline-3.7.0-ubuntu24.04-$ARCH"; OUT="$PWD/work/$NAME"
rm -rf "$OUT"; mkdir -p "$OUT/images" "$OUT/debs" dist

image() { # source@digest, name in the package, file
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$OUT/images:/out" quay.io/skopeo/stable:latest copy -q --override-os linux --override-arch "$ARCH" \
    "docker://$1" "docker-archive:/out/$3.tar:$2"
}
image docker.io/library/postgres@sha256:64c8b0d31e4ab6ea665e8426ea406a94bf52de3c05b3a4a8bf713704eefa9328 wikijs-offline/postgres:18.7 postgres
image ghcr.io/requarks/wiki@sha256:471bfce0dad2d0826616c75d54c33c53dbddae4a38a3608aa3655b596bb3fdd5 wikijs-offline/wiki:3.7.0 wiki
image docker.io/library/nginx@sha256:8eb04fe3b385090e9aa02961f77398ad09b6bf33ab07f6669a5bb7acce22c0d3 wikijs-offline/nginx:1.30.8 nginx

build/fetch-debs.sh "$ARCH" "$OUT/debs" docker-ce docker-ce-cli containerd.io docker-compose-plugin openssl
ls "$OUT"/debs/docker-ce_*.deb >/dev/null

cp -r package/. "$OUT/"; cp README.md "$OUT/"; echo "$ARCH" > "$OUT/ARCH"
chmod -R u=rwX,go=rX "$OUT/images" "$OUT/debs" "$OUT/web"; chmod 755 "$OUT/install.sh"
(cd "$OUT" && find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS)
rm -f "dist/$NAME.zip"
(cd work && zip -q -r -1 -n .deb "../dist/$NAME.zip" "$NAME")
(cd dist && sha256sum "$NAME.zip" > "$NAME.zip.sha256")
echo "$NAME.zip: $(du -h "dist/$NAME.zip" | cut -f1), $(ls "$OUT"/debs/*.deb | wc -l) packages"
