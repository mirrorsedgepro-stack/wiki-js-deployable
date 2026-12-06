#!/usr/bin/env bash
# Make dist/wikijs-offline-requirements-3.7.0-ubuntu24.04-<arch>.zip:   build/build-requirements.sh amd64|arm64
# Node.js, npm, every npm package in Wiki.js's lock files, its source, Chrome and build tools. Needs the internet.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH="${1:?amd64 or arm64}"
NODE=26.13.1
REV=68d0f1134291a1bdb4e73b25a50f3650150dd687    # the commit the 3.7.0 image was built from (its image.revision label)
# The image itself is the build tool: the same Node.js, and it has unzip, which Chrome's download needs.
IMG=ghcr.io/requarks/wiki@sha256:471bfce0dad2d0826616c75d54c33c53dbddae4a38a3608aa3655b596bb3fdd5
SRC_SHA=ba4e6cc290abc8c043647bd594077f6a39f1ef465551a42c40573f4ef6374c66
case "$ARCH" in
  amd64) CPU=x64; CHROME=linux; NODE_SHA=5c063e46bab0fbc1c17cc445d7ff129cbdcd0471be6ed83b6ab864f8143bc864 ;;
  arm64) CPU=arm64; CHROME=linux_arm; NODE_SHA=89e1853138db51e8b82d3e98ba9c0d3f2956a28e5e55ea1b7e12d25aae92d5dd ;;
  *) echo "amd64 or arm64" >&2; exit 2 ;;
esac
NAME="wikijs-offline-requirements-3.7.0-ubuntu24.04-$ARCH"; OUT="$PWD/work/$NAME"; TMP="$PWD/work/req-$ARCH"
rm -rf "$OUT" "$TMP"; mkdir -p "$OUT"/{node,debs,npm-cache,wiki-src,chrome} "$TMP" dist

curl -fsSL "https://nodejs.org/dist/v$NODE/node-v$NODE-linux-$CPU.tar.xz" -o "$OUT/node/node-v$NODE-linux-$CPU.tar.xz"
echo "$NODE_SHA  $OUT/node/node-v$NODE-linux-$CPU.tar.xz" | sha256sum --quiet -c
curl -fsSL "https://codeload.github.com/requarks/wiki/tar.gz/$REV" -o "$TMP/src.tgz"
echo "$SRC_SHA  $TMP/src.tgz" | sha256sum --quiet -c
tar -xzf "$TMP/src.tgz" -C "$OUT/wiki-src" --strip-components=1
cp -r "$OUT/wiki-src" "$TMP/src"

# Installing from the lock files fills the cache with exactly what they name, for the target's processor.
docker run --rm --user "$(id -u):$(id -g)" --entrypoint bash -e HOME=/tmp -e NODE_ENV=development -e CPU="$CPU" -e CHROME="$CHROME" -e PUPPETEER_SKIP_DOWNLOAD=1 \
  -v "$TMP/src:/src" -v "$OUT/npm-cache:/cache" -v "$OUT/chrome:/chrome" "$IMG" -euc '
  n="--cache /cache --os=linux --cpu=$CPU --libc=glibc --ignore-scripts --no-audit --no-fund --loglevel=error"
  for d in backend frontend blocks; do cd /src/$d; npm ci $n; done
  cd /src/backend; npm install $n --no-save "puppeteer@$(sed -n "s/^installVersion: *//p" modules/extensions/puppeteer/definition.yml)"
  v="$(node --input-type=module -e "import { PUPPETEER_REVISIONS as r } from \"puppeteer-core/internal/revisions.js\"; console.log(r[\"chrome-headless-shell\"])")"
  node_modules/.bin/browsers install "chrome-headless-shell@$v" --platform "$CHROME" --path /chrome
  rm -rf /cache/_logs /cache/_update-notifier-last-checked'

cp requirements/install-requirements.sh requirements/PACKAGES requirements/README.md "$OUT/"; echo "$ARCH" > "$OUT/ARCH"
find "$OUT/chrome" -name deb.deps -exec cat {} + | paste -sd, > "$OUT/CHROME_DEPS"
[[ -s "$OUT/CHROME_DEPS" ]]
SATISFY="$(cat "$OUT/CHROME_DEPS")" build/fetch-debs.sh "$ARCH" "$OUT/debs" $(cat requirements/PACKAGES) postgresql-18 nginx
# Only what the installer uses: npm and builds change the other folders, and it must still run after that.
(cd "$OUT" && find ARCH PACKAGES CHROME_DEPS debs node -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > SHA256SUMS)
rm -f "dist/$NAME.zip"
(cd work && zip -q -r -y -1 -n .deb:.xz "../dist/$NAME.zip" "$NAME")
(cd dist && sha256sum "$NAME.zip" > "$NAME.zip.sha256")
rm -rf "$TMP"
echo "$NAME.zip: $(du -h "dist/$NAME.zip" | cut -f1), $(ls "$OUT"/debs/*.deb | wc -l) Ubuntu packages"
