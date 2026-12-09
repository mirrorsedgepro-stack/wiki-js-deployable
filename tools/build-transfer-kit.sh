#!/usr/bin/env bash
# Build a USB kit that copies a running Wiki.js 3 (its whole database) onto a server installed by this repo.
#
#   tools/build-transfer-kit.sh OUT_DIR [amd64|arm64]            -> OUT_DIR/wiki-transfer-<date>/
#   tools/build-transfer-kit.sh OUT_DIR [amd64|arm64] --sealed   -> the same, sealed for an untrusted carrier
#
# The copy never holds the source's credentials. The dump is cleaned in a throwaway Postgres before it is
# written, so the raw database never lands on disk. Cleaning removes:
#   - API keys, personal tokens, sessions and OAuth clients and codes;
#   - password hashes and 2FA secrets;
#   - the sign-in providers' client secrets, the mail password and DKIM key, and storage credentials;
#   - the wiki's own signing keys and session secret (import.sh puts the target's own back).
#
# --sealed is for a carrier anyone could read, such as a public GitHub release that a jump box downloads
# without signing in:
#   - the database, manifest and import.conf are encrypted (gpg AES-256, run in the source's own Postgres
#     image) with a random passphrase, written to OUT_DIR/wiki-transfer-<date>.passphrase and not into the kit;
#   - the large files are split into parts of 1900 MiB, under GitHub's 2 GiB limit for a release file;
#   - import.sh checks the parts, asks for the passphrase and unseals them.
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
#   SOURCE_HOST         the source's own address: page links to it are pointed at SITE_NAME   [wiki.tac-t.dev]
#   SITE_NAME, SITE_IP  the target's name and address, if known: links, certificate and /etc/hosts (see import.sh).
#                       They go only into import.conf, which --sealed encrypts.
set -euo pipefail

OUT="${1:?usage: tools/build-transfer-kit.sh OUT_DIR [amd64|arm64]}"
ARCH="${2:-amd64}"
SEALED=0; [[ "${3:-}" == --sealed ]] && SEALED=1
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PG="${WIKI_PG_CONTAINER:-ares-j-wiki-postgres-1}"
# Wiki.js 3.8.1, amd64 + arm64: the image the ARES-J wiki is built on (its bin/ares-images.sh pin).
WIKI_IMAGE="${WIKI_IMAGE:-ghcr.io/requarks/wiki@sha256:6cca7e54cedf22297b490174cb6072ca2ba0a0fa12c7d3941fa1b320736dc674}"
WIKI_VERSION="${WIKI_VERSION:-3.8.1}"
LOCK="${WIKI_PASS_LOCK:-/tmp/ares-wiki-pass.lock}"
DISABLE_ACCOUNTS="${DISABLE_ACCOUNTS-ARES-J Services|Gemma|hubadmin|sannyboi|vga-frenchy}"
SOURCE_NAME="${SOURCE_NAME:-ARES-J wiki}"
SOURCE_HOST="${SOURCE_HOST-wiki.tac-t.dev}"
SITE_NAME="${SITE_NAME:-}"; SITE_IP="${SITE_IP:-}"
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

say "The wiki's database (pg_dump of $PG, its sync jobs held off), cleaned of credentials"
# A throwaway Postgres from the source's own image, with no network, receives the dump and is cleaned.
PG_IMAGE="$(docker inspect -f '{{.Config.Image}}' "$PG")"
SCRATCH="wiki-transfer-clean-$$"
cleanup() { docker rm -f "$SCRATCH" >/dev/null 2>&1 || true; docker volume rm "$SCRATCH" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker volume create "$SCRATCH" >/dev/null
docker run -d --name "$SCRATCH" --network none -v "$SCRATCH:/var/lib/postgresql" \
  -e POSTGRES_USER=wiki -e POSTGRES_DB=wiki -e POSTGRES_HOST_AUTH_METHOD=trust "$PG_IMAGE" >/dev/null
for _ in $(seq 60); do docker exec "$SCRATCH" pg_isready -q -U wiki -d wiki 2>/dev/null && break; sleep 2; done
sleep 3  # -> the image's init restarts the server once; wait out that restart
for _ in $(seq 60); do docker exec "$SCRATCH" pg_isready -q -U wiki -d wiki 2>/dev/null && break; sleep 2; done
exec 9>>"$LOCK"
flock -w 900 9 || { echo "the lock $LOCK was not free within 15 minutes" >&2; exit 1; }
docker exec "$PG" pg_dump -U wiki -d wiki -Fc --no-owner --no-acl \
  | docker exec -i "$SCRATCH" pg_restore -U wiki -d wiki --no-owner --no-acl --exit-on-error \
  || { echo "copying the database into the throwaway Postgres failed" >&2; exit 1; }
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
docker exec -i "$SCRATCH" psql -X -q -v ON_ERROR_STOP=1 -U wiki -d wiki <<'SQL'
begin;
delete from wiki."apiKeys"; delete from wiki."personalTokens"; delete from wiki.sessions;
delete from wiki."oauthCodes"; delete from wiki."oauthClients"; delete from wiki."userKeys";
-- Password hashes and 2FA secrets (import.sh gives people fresh passwords).
update wiki.users set auth = coalesce((select jsonb_object_agg(k, case when jsonb_typeof(v) = 'object'
  then v - 'password' - 'tfaSecret' else v end) from jsonb_each(auth) e(k, v)), '{}'::jsonb)
  where jsonb_typeof(auth) = 'object';
-- Any secret-looking string in sign-in, storage and hook settings.
create function pg_temp.blank(c jsonb) returns jsonb language sql as $f$
  select case when jsonb_typeof(c) <> 'object' then c else coalesce((select jsonb_object_agg(k, case
    when k ~* '(secret|pass|private|token|accountkey|accesskey)' and jsonb_typeof(v) = 'string' then '""'::jsonb
    else pg_temp.blank(v) end) from jsonb_each(c) e(k, v)), '{}'::jsonb) end $f$;
update wiki.authentication set config = pg_temp.blank(config);
update wiki.storage set config = pg_temp.blank(config);
update wiki.hooks set "authHeader" = null;
-- The wiki's own keys: import.sh restores the target's; Wiki.js regenerates the unsubscribe secret on boot.
update wiki.settings set value = value - 'certs' - 'secret' where key = 'auth';
update wiki.settings set value = value - 'unsubscribeSecret' where key = 'notifications';
update wiki.settings set value = pg_temp.blank(value) where key = 'mail';
update wiki.settings set value = value || '{"dkimPrivateKey": ""}' where key = 'mail' and value ? 'dkimPrivateKey';
commit;
SQL
docker exec "$SCRATCH" pg_dump -U wiki -d wiki -Fc --no-owner --no-acl > "$KIT/wiki.dump"
cleanup
docker exec -i "$PG" pg_restore -l < "$KIT/wiki.dump" > /dev/null || { echo "the dump does not read back" >&2; exit 1; }
echo "    $(du -h "$KIT/wiki.dump" | cut -f1); $(grep -E '^(pages|assets|users|blocks)=' "$KIT/manifest.txt" | tr '\n' ' ')"

say "Scripts and checksums"
cp "$TOOLS/import-dump.sh" "$KIT/import.sh"
cp "$TOOLS/survey.sh" "$KIT/survey.sh"
# The source's service accounts: switched off on the target (people get fresh passwords).
printf 'DISABLE_ACCOUNTS=%q\nSOURCE_HOST=%q\nSITE_NAME=%q\nSITE_IP=%q\n' \
  "$DISABLE_ACCOUNTS" "$SOURCE_HOST" "$SITE_NAME" "$SITE_IP" > "$KIT/import.conf"
cat > "$KIT/README.txt" <<EOF
Wiki transfer kit ($SOURCE_NAME), built $(date -u +%F) for a wiki-js-deployable server, Ubuntu 24.04 $ARCH.

On the disconnected server, from this folder:
  sudo bash survey.sh        # optional, before: what is there now (writes survey-*.txt here)
  sudo bash import.sh        # backs up, then replaces the wiki with this copy (a few minutes)
  sudo cat /opt/wikijs/LOGINS.txt
(add the server's DNS name and IP to give the wiki that address: sudo bash import.sh wiki.example.net 10.0.0.5)

Bring the stick back: the survey-*.txt files on it say what happened.
EOF
chmod 755 "$KIT/import.sh" "$KIT/survey.sh"
if (( SEALED )); then
  say "Sealing: data encrypted, large files in parts"
  PASSFILE="$KIT.passphrase"
  ( umask 077; head -c 64 /dev/urandom | base64 -w0 | tr -dc 'A-HJ-NP-Za-km-z2-9' | cut -c1-24 | sed 's/.\{4\}/&-/g; s/-$//' > "$PASSFILE" )
  [[ $(wc -c < "$PASSFILE") -ge 29 ]] || { echo "could not make a passphrase" >&2; exit 1; }
  tar -C "$KIT" -cf - wiki.dump manifest.txt import.conf \
    | docker run --rm -i --network none -v "$PASSFILE:/pass:ro" --entrypoint sh "$PG_IMAGE" -c \
      'mkdir -p /tmp/g && gpg --homedir /tmp/g --batch --quiet --pinentry-mode loopback --passphrase-file /pass \
         --symmetric --cipher-algo AES256 --s2k-digest-algo SHA512 --s2k-count 65011712 --compress-algo none -o - 2>/dev/null' \
    | split -b 1900M -d -a 2 - "$KIT/data.tar.gpg.part-"
  [[ -s "$KIT/data.tar.gpg.part-00" ]] || { echo "encryption failed" >&2; exit 1; }
  split -b 1900M -d -a 2 "$KIT/wiki-$WIKI_VERSION-$ARCH.tar" "$KIT/wiki-$WIKI_VERSION-$ARCH.tar.part-"
  rm -f "$KIT/wiki.dump" "$KIT/manifest.txt" "$KIT/import.conf" "$KIT/wiki-$WIKI_VERSION-$ARCH.tar"
  cat > "$KIT/README.txt" <<EOF
Sealed wiki transfer kit ($SOURCE_NAME), built $(date -u +%F) for a wiki-js-deployable server, Ubuntu 24.04 $ARCH.
The data.tar.gpg parts are encrypted; the passphrase travels separately.

Put every file in one folder on the server (somewhere with 15 GB free, e.g. your home folder), then from it:
  sudo bash import.sh NAME IP   # checks the parts, asks for the passphrase, backs up, then replaces the wiki
  sudo cat /opt/wikijs/LOGINS.txt
NAME and IP are the server's DNS name and address (e.g. wiki.example.net 10.0.0.5); leave both out to use the
address the kit was built for.
EOF
fi
(cd "$KIT" && find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name 'survey-*' -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS)
say "Kit: $KIT ($(du -sh "$KIT" | cut -f1))"
