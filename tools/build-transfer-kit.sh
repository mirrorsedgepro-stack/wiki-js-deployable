#!/usr/bin/env bash
# Build a USB kit that copies a running Wiki.js 3 (its whole database) onto a server installed by this repo.
#
#   tools/build-transfer-kit.sh OUT_DIR [amd64|arm64]       -> OUT_DIR/wiki-transfer-<date>/
#
# Run it on the connected machine that hosts the source wiki. It only reads from it: the Wiki.js image goes
# straight to a file with skopeo (as build/build-package.sh does, so this host's own images are never replaced),
# and the database is a pg_dump (a consistent snapshot of the live wiki). On the target, from the kit's folder:
# sudo bash import.sh (tools/import-dump.sh). Defaults fit the ARES-J wiki; for another source set:
#   WIKI_PG_CONTAINER   the source's Postgres container (database and role "wiki")      [ares-j-wiki-postgres-1]
#   WIKI_IMAGE          the Wiki.js image the source runs, by digest                   [the ARES-J pin]
#   WIKI_VERSION        its version, for the tag on the target                         [3.8.1]
#   WIKI_PASS_LOCK      a flock file the source's sync jobs hold; waited for, held while dumping
#   DISABLE_ACCOUNTS    accounts to switch off on the target, |-separated (ARES-J: its service and VGA accounts)
#   SOURCE_NAME         a line for the manifest
set -euo pipefail

OUT="${1:?usage: tools/build-transfer-kit.sh OUT_DIR [amd64|arm64]}"
ARCH="${2:-amd64}"
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PG="${WIKI_PG_CONTAINER:-ares-j-wiki-postgres-1}"
# Wiki.js 3.8.1, amd64 + arm64: the image the ARES-J wiki is built on (its bin/ares-images.sh pin).
WIKI_IMAGE="${WIKI_IMAGE:-ghcr.io/requarks/wiki@sha256:6cca7e54cedf22297b490174cb6072ca2ba0a0fa12c7d3941fa1b320736dc674}"
WIKI_VERSION="${WIKI_VERSION:-3.8.1}"
LOCK="${WIKI_PASS_LOCK:-/tmp/ares-wiki-pass.lock}"
DISABLE_ACCOUNTS="${DISABLE_ACCOUNTS-ARES-J Services|Gemma|hubadmin|sannyboi|vga-frenchy}"
SOURCE_NAME="${SOURCE_NAME:-ARES-J wiki}"
KIT="$OUT/wiki-transfer-$(date -u +%Y%m%d)"
say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

mkdir -p "$KIT"
say "Wiki.js $WIKI_VERSION image for linux/$ARCH ($WIKI_IMAGE)"
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$KIT:/out" quay.io/skopeo/stable:latest copy -q \
  --override-os linux --override-arch "$ARCH" \
  "docker://$WIKI_IMAGE" "docker-archive:/out/wiki-$WIKI_VERSION-$ARCH.tar:wikijs-offline/wiki:$WIKI_VERSION"
# The archive's own config must say the architecture asked for.
got="$(tar -xOf "$KIT/wiki-$WIKI_VERSION-$ARCH.tar" manifest.json | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["Config"])' \
  | xargs -I{} tar -xOf "$KIT/wiki-$WIKI_VERSION-$ARCH.tar" {} | python3 -c 'import json,sys; print(json.load(sys.stdin)["architecture"])')"
[[ "$got" == "$ARCH" ]] || { echo "the saved image is for $got, not $ARCH" >&2; exit 1; }
echo "    $(du -h "$KIT/wiki-$WIKI_VERSION-$ARCH.tar" | cut -f1), $got"

say "The wiki's database (pg_dump of $PG, its sync jobs held off)"
exec 9>>"$LOCK"
flock -w 900 9 || { echo "the lock $LOCK was not free within 15 minutes" >&2; exit 1; }
docker exec "$PG" pg_dump -U wiki -d wiki -Fc --no-owner --no-acl > "$KIT/wiki.dump"
q() { docker exec "$PG" psql -U wiki -d wiki -At -c "$1"; }
{
  echo "source=$SOURCE_NAME on $(hostname -s)"
  echo "built=$(date -u +%FT%TZ)"
  echo "wiki_version=$WIKI_VERSION"
  echo "arch=$ARCH"
  echo "dump_server_version=$(q 'show server_version')"
  for t in pages assets users blocks; do echo "$t=$(q "select count(*) from wiki.$t")"; done
} > "$KIT/manifest.txt"
exec 9>&-
docker exec -i "$PG" pg_restore -l < "$KIT/wiki.dump" > /dev/null || { echo "the dump does not read back" >&2; exit 1; }
echo "    $(du -h "$KIT/wiki.dump" | cut -f1); $(grep -E '^(pages|assets|users|blocks)=' "$KIT/manifest.txt" | tr '\n' ' ')"

say "Scripts and checksums"
cp "$TOOLS/import-dump.sh" "$KIT/import.sh"
cp "$TOOLS/survey.sh" "$KIT/survey.sh"
# The source's service accounts: switched off on the target (people get fresh passwords).
printf 'DISABLE_ACCOUNTS=%q\n' "$DISABLE_ACCOUNTS" > "$KIT/import.conf"
cat > "$KIT/README.txt" <<EOF
Wiki transfer kit ($SOURCE_NAME), built $(date -u +%F) for a wiki-js-deployable server, Ubuntu 24.04 $ARCH.

On the disconnected server, from this folder:
  sudo bash survey.sh        # optional, before: what is there now (writes survey-*.txt here)
  sudo bash import.sh        # backs up, then replaces the wiki with this copy (a few minutes)
  sudo cat /opt/wikijs/LOGINS.txt

Bring the stick back: the survey-*.txt files on it say what happened.
EOF
chmod 755 "$KIT/import.sh" "$KIT/survey.sh"
(cd "$KIT" && find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name 'survey-*' -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS)
say "Kit: $KIT ($(du -sh "$KIT" | cut -f1))"
