#!/usr/bin/env bash
# Install Wiki.js on Ubuntu 24.04 with no internet:   sudo bash install.sh
# Safe to run again: it carries on where it stopped, and never replaces an installed wiki's data.
set -euo pipefail
umask 077
cd "$(dirname "$(readlink -f "$0")")"
DIR="${WIKI_DIR:-/opt/wikijs}"
HTTP="${WIKI_HTTP_PORT:-80}"; HTTPS="${WIKI_HTTPS_PORT:-443}"; EMAIL="${WIKI_ADMIN_EMAIL:-admin@wiki.local}"
die() { echo "STOP: $*" >&2; exit 1; }
say() { echo "==> $*"; }

. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 24.04 ]] || die "this package is for Ubuntu 24.04, not ${PRETTY_NAME:-this system}"
[[ "$(dpkg --print-architecture)" == "$(cat ARCH)" ]] || die "this package is for $(cat ARCH), but this server is $(dpkg --print-architecture): use the other zip"
[[ $EUID -eq 0 ]] || die "run it with sudo"
if [[ -f "$DIR/.installed" ]]; then
  say "Already installed in $DIR: starting it"; cd "$DIR"; docker compose up -d --wait; exit 0
fi
free="$(df -Pk "$(dirname "$DIR")" | awk 'NR==2{print int($4/1048576)}')"
(( free >= 15 )) || die "needs 15 GB free, this disk has ${free} GB"
if [[ ! -f "$DIR/.env" ]]; then   # a rerun after a stop: the ports are then this wiki's own
  for p in "$HTTP" "$HTTPS"; do [[ -z "$(ss -ltnH "sport = :$p")" ]] || die "port $p is already in use (set WIKI_HTTP_PORT / WIKI_HTTPS_PORT)"; done
fi
say "Checking the files"
sha256sum --quiet -c SHA256SUMS || die "some files are damaged or missing: copy and unzip the package again"

# Only from this folder, whatever the server's own apt settings. apt keeps anything newer it already has.
local_apt() {
  local t; t="$(mktemp -d)"; chmod 755 "$t"
  cp -r debs "$t/debs"; mkdir -p "$t/lists/partial"
  echo "deb [trusted=yes] file:$t/debs ./" > "$t/sources.list"
  local o=(-o "Dir::Etc::SourceList=$t/sources.list" -o Dir::Etc::SourceParts=/dev/null -o "Dir::State::Lists=$t/lists" -o APT::Sandbox::User=root)
  apt-get "${o[@]}" -qq update
  DEBIAN_FRONTEND=noninteractive apt-get "${o[@]}" install -y -qq --no-install-recommends "$@"
  rm -rf "$t"
}
command -v docker >/dev/null || { say "Installing Docker"; local_apt docker-ce docker-ce-cli containerd.io docker-compose-plugin; }
command -v openssl >/dev/null || { say "Installing openssl"; local_apt openssl; }
[[ "${1:-}" != --packages-only ]] || exit 0
docker info >/dev/null 2>&1 || systemctl enable --now docker
docker compose version >/dev/null 2>&1 || die "this server's Docker has no Compose plugin. Remove that Docker (or add docker-compose-plugin) and run this again"

say "Loading the images"
for f in images/*.tar; do docker load -q -i "$f"; done

say "Setting up $DIR"
mkdir -p "$DIR/tls"; chmod 755 "$DIR"
cp -r compose.yaml web README.md "$DIR/"
chmod -R u=rwX,go=rX "$DIR"/{compose.yaml,web,README.md}
rnd() { head -c 64 /dev/urandom | base64 -w0 | tr -dc 'A-HJ-NP-Za-km-z2-9' | head -c "$1"; }
if [[ ! -f "$DIR/.env" ]]; then
  pw="$(rnd 20)"
  tz="$(cat /etc/timezone 2>/dev/null || true)"; tz="${tz#/}"
  [[ -n "$tz" && -f "/usr/share/zoneinfo/$tz" ]] || tz=Etc/UTC
  cat > "$DIR/.env" <<ENV
WIKI_DB_PASSWORD=$(rnd 32)
WIKI_HTTP_PORT=$HTTP
WIKI_HTTPS_PORT=$HTTPS
TZ=$tz
ADMIN_EMAIL=$EMAIL
ADMIN_PASS=$pw
ENV
fi
if [[ ! -s "$DIR/tls/wiki.crt" || ! -s "$DIR/tls/wiki.key" ]]; then
  san="DNS:$(hostname),DNS:localhost,IP:127.0.0.1"
  for ip in $(hostname -I); do san+=",IP:$ip"; done
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -days 1825 -subj "/CN=$(hostname | cut -c1-60)" \
    -addext "subjectAltName=$san" -keyout "$DIR/tls/wiki.key" -out "$DIR/tls/wiki.crt" 2>/dev/null
fi
cd "$DIR"
pw="$(sed -n 's/^ADMIN_PASS=//p' .env)"; EMAIL="$(sed -n 's/^ADMIN_EMAIL=//p' .env)"
[[ -n "$pw" ]] || die "$DIR/.env has no ADMIN_PASS, but the wiki is not marked installed: check $DIR by hand"

say "Starting the wiki (the first start sets up the database: a few minutes)"
docker compose up -d --wait
sql() { docker compose exec -T db psql -U wiki -d wiki -Atq -v ON_ERROR_STOP=1 "$@"; }
# The first start made the administrator with ADMIN_PASS. Make them choose their own at the first sign-in.
n="$(sql -v email="$EMAIL" <<'SQL'
update wiki.users set auth = (select jsonb_object_agg(k, case when v ? 'password' then v || '{"mustChangePwd":true}' else v end) from jsonb_each(auth) e(k, v))
 where email = :'email' returning 1;
SQL
)"
[[ "$n" == 1 ]] || die "the administrator $EMAIL was not found in the database"
ip="$(ip -4 -o addr show scope global | grep -vE ' (docker0|br-[0-9a-f]+|veth[^ ]*) ' | awk '{split($4,a,"/"); print a[1]; exit}')"
addr="https://${ip:-$(hostname)}"; [[ "$HTTPS" == 443 ]] || addr+=":$HTTPS"
cat > ADMIN_LOGIN.txt <<LOGIN
Address:  $addr
Email:    $EMAIL
Password: $pw
You must choose a new password at the first sign-in. Then delete this file.
LOGIN
sed -i '/^ADMIN_PASS=/d' .env
docker compose up -d --wait   # without ADMIN_PASS
touch .installed
say "Done: $addr"
echo "    The login is in $DIR/ADMIN_LOGIN.txt   (sudo cat $DIR/ADMIN_LOGIN.txt)"
