#!/usr/bin/env bash
# Replace this server's wiki with another Wiki.js's data: its database dump, run under the same Wiki.js image.
#
#   sudo bash import.sh            # from the transfer kit's folder (wiki.dump, wiki-*.tar, manifest.txt, SHA256SUMS)
#   sudo bash import.sh NAME IP    # the same, for a server at NAME and IP: overrides SITE_NAME and SITE_IP in import.conf,
#                                  # so one kit serves any network (IP may be left out; NAME alone is checked by name)
#
# A sealed kit (build-transfer-kit.sh --sealed: data.tar.gpg.part-*, wiki-*.tar.part-*) is checked, the passphrase
# asked for, and unsealed into the same folder first (about 7 GB more), decrypted with the gpg in this server's own
# Postgres image, so the host needs nothing extra.
#
# What it does, in order (it stops at the first failure; nothing is overwritten before step 1 succeeds):
#   1. backs up this wiki: WIKI_DIR/backup-before-import-<time>.dump and compose.yaml.before-import-<time>
#   2. loads the kit's Wiki.js image (it must be this host's architecture) and points compose.yaml at it
#   3. replaces the database with the kit's dump
#   4. adjusts it for this server: GitLab/OIDC sign-in off; the source's API keys, tokens and sessions removed;
#      the accounts in import.conf's DISABLE_ACCOUNTS switched off; every other person in the copy given a fresh
#      local password they must change at first sign-in, saved to WIKI_DIR/LOGINS.txt (root only); then this
#      server's own accounts carried over from the backup, with their own passwords and groups, and this
#      server's own signing keys and session secret put back (the kit carries none)
#   5. starts the wiki, waits for it to be healthy, and compares its counts with manifest.txt
#      If import.conf or the command line names this server (SITE_NAME, SITE_IP): page links to the source's address (SOURCE_HOST) are
#      pointed at SITE_NAME, a self-signed certificate gains SITE_NAME and SITE_IP, and SITE_NAME is added to
#      /etc/hosts when DNS does not know it (a DNS record that says another address is reported, not overridden)
#   6. runs survey.sh, so the stick carries the result back
#
# Options, as environment variables: WIKI_DIR (default /opt/wikijs), MIN_FREE_GB (default 15).
# Re-running replaces the wiki again: anything changed on it since the last import is lost (the backup keeps it).
set -euo pipefail
ARG_NAME="${1:-}"; ARG_IP="${2:-}"
NAME_RE='^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; IP_RE='^([0-9]{1,3}\.){3}[0-9]{1,3}$'

WIKI_DIR="${WIKI_DIR:-/opt/wikijs}"
MIN_FREE_GB="${MIN_FREE_GB:-15}"
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TS="$(date -u +%Y%m%dT%H%M%SZ)"

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok() { printf '    ok  %s\n' "$*"; }
warn() { printf '    !!  %s\n' "$*"; }
die() { printf '\033[1;31mimport: %s\033[0m\n' "$*" >&2; exit 1; }
compose() { (cd "$WIKI_DIR" && docker compose "$@"); }
# psql in the db container as the wiki role (a superuser there); SQL on stdin, so psql variables work.
psql_in() { compose exec -T db psql -X -q -v ON_ERROR_STOP=1 -U wiki -At "$@"; }
manifest() { sed -n "s/^$1=//p" "$KIT/manifest.txt" | head -1; }

[[ $EUID -eq 0 ]] || die "run it with sudo"
[[ -f "$WIKI_DIR/compose.yaml" ]] || die "no $WIKI_DIR/compose.yaml: install the wiki first, or set WIKI_DIR"
[[ -z "$ARG_NAME" || "$ARG_NAME" =~ $NAME_RE ]] || die "$ARG_NAME is not a host name (usage: import.sh [NAME [IP]])"
[[ -z "$ARG_IP" || "$ARG_IP" =~ $IP_RE ]] || die "$ARG_IP is not an IPv4 address (usage: import.sh [NAME [IP]])"
[[ -f "$KIT/SHA256SUMS" ]] || die "the kit has no SHA256SUMS"
# The checksums cover what the kit was built with; files unsealed from it, or parts removed after, are skipped.
(cd "$KIT" && sha256sum -c --quiet --ignore-missing SHA256SUMS) || die "a file in the kit is damaged (SHA256SUMS): copy the kit again"
shopt -s nullglob
sealed=("$KIT"/data.tar.gpg.part-*)
shopt -u nullglob
if [[ ${#sealed[@]} -gt 0 && ! -f "$KIT/wiki.dump" ]]; then
  say "Unsealing the kit"
  kit_free="$(df --output=avail -BG "$KIT" | tail -1 | tr -dc 0-9)"
  [[ "$kit_free" -ge 8 ]] || die "$KIT has ${kit_free} GB free; unsealing needs 8: copy the kit somewhere roomier, e.g. /opt"
  pg_image="$(sed -nE 's/^[[:space:]]*image:[[:space:]]*["'\'']?([^"'\''[:space:]]*postgres[^"'\''[:space:]]*).*/\1/p' "$WIKI_DIR/compose.yaml" | head -1)"
  [[ -n "$pg_image" ]] || die "no Postgres image named in $WIKI_DIR/compose.yaml"
  secret_dir="$(mktemp -d)"; trap 'rm -rf "$secret_dir"' EXIT
  for try in 1 2 3; do
    read -rs -p "    Passphrase (as given with the kit; dashes optional): " phrase </dev/tty; echo
    # -> Typed with or without dashes, in any spacing: put it back in its 4-character groups.
    phrase="$(printf '%s' "$phrase" | tr -dc 'A-Za-z0-9' | sed 's/.\{4\}/&-/g; s/-$//')"
    ( umask 077; printf '%s' "$phrase" > "$secret_dir/pass" )
    if cat "${sealed[@]}" | docker run --rm -i --network none -v "$secret_dir/pass:/pass:ro" --entrypoint sh "$pg_image" -c \
         'mkdir -p /tmp/g && gpg --homedir /tmp/g --batch --quiet --pinentry-mode loopback --passphrase-file /pass -d 2>/dev/null' \
       | tar -x -C "$KIT" wiki.dump manifest.txt import.conf; then
      break
    fi
    rm -f "$KIT/wiki.dump" "$KIT/manifest.txt" "$KIT/import.conf"
    [[ $try -lt 3 ]] || die "could not decrypt: wrong passphrase, or a damaged part"
    echo "    That did not decrypt; try again."
  done
  rm -rf "$secret_dir"
  ok "data decrypted"
  shopt -s nullglob
  for first in "$KIT"/wiki-*.tar.part-00; do
    out="${first%.part-00}"
    [[ -f "$out" ]] || { cat "${out}".part-* > "$out.joining" && mv "$out.joining" "$out"; }
    ok "image joined: $(basename "$out")"
  done
  shopt -u nullglob
fi
for f in wiki.dump manifest.txt SHA256SUMS; do [[ -f "$KIT/$f" ]] || die "the kit has no $f"; done
shopt -s nullglob
tars=("$KIT"/wiki-*.tar)
shopt -u nullglob
[[ ${#tars[@]} -eq 1 ]] || die "the kit needs exactly one wiki-*.tar image file"
DISABLE_ACCOUNTS=""; SITE_NAME=""; SITE_IP=""; SOURCE_HOST=""
HOSTS_FILE="${HOSTS_FILE:-/etc/hosts}"
# shellcheck source=/dev/null
[[ -f "$KIT/import.conf" ]] && . "$KIT/import.conf"
[[ -n "$ARG_NAME" ]] && { SITE_NAME="$ARG_NAME"; SITE_IP="$ARG_IP"; }
[[ -z "$SITE_NAME" || "$SITE_NAME" =~ $NAME_RE ]] || die "SITE_NAME ($SITE_NAME) is not a host name"
[[ -z "$SITE_IP" || "$SITE_IP" =~ $IP_RE ]] || die "SITE_IP ($SITE_IP) is not an IPv4 address"
[[ -z "$SOURCE_HOST" || "$SOURCE_HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die "import.conf: SOURCE_HOST is not a host name"

say "Checking the kit"
ok "checksums"
root_dir="$(docker info -f '{{.DockerRootDir}}')"
free_gb="$(df --output=avail -BG "$root_dir" | tail -1 | tr -dc 0-9)"
[[ "$free_gb" -ge "$MIN_FREE_GB" ]] || die "$root_dir has ${free_gb} GB free; it needs $MIN_FREE_GB"
ok "${free_gb} GB free in $root_dir"
echo "    from: $(manifest source)   wiki $(manifest wiki_version)   pages $(manifest pages)   assets $(manifest assets)"

say "1/6 Backing up this wiki first"
compose up -d db >/dev/null
for _ in $(seq 60); do compose exec -T db pg_isready -q -h 127.0.0.1 -U wiki -d wiki && break; sleep 2; done
# A run that stopped part-way has already switched compose.yaml to the kit's image: its backup is the wiki as it
# was before any import, so keep using it rather than backing up a half-imported database.
prev="$(find "$WIKI_DIR" -maxdepth 1 -name 'backup-before-import-*.dump' -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-)"
if [[ -n "$prev" ]] && grep -qE "image:[[:space:]]*wikijs-offline/wiki:$(manifest wiki_version)([[:space:]]|$)" "$WIKI_DIR/compose.yaml"; then
  backup="$prev"
  compose_before="$(find "$WIKI_DIR" -maxdepth 1 -name 'compose.yaml.before-import-*' -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-)"
  ok "an import already ran here: keeping the wiki's earlier backup $backup"
else
  backup="$WIKI_DIR/backup-before-import-$TS.dump"
  compose exec -T db pg_dump -U wiki -d wiki -Fc > "$backup" || die "the backup failed; nothing was changed"
  chmod 600 "$backup"
  compose_before="$WIKI_DIR/compose.yaml.before-import-$TS"
  cp -p "$WIKI_DIR/compose.yaml" "$compose_before"
  ok "$backup ($(du -h "$backup" | cut -f1))"
fi

say "2/6 Loading the Wiki.js image"
tag="$(docker load -i "${tars[0]}" | sed -n 's/^Loaded image: //p' | tail -1)"
[[ -n "$tag" ]] || die "docker load named no image"
img_arch="$(docker image inspect -f '{{.Architecture}}' "$tag")"
host_arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
[[ "$img_arch" == "$host_arch" ]] || die "the image is for $img_arch, this server is $host_arch: build the kit for $host_arch"
sed -i -E "s#^([[:space:]]*image:[[:space:]]*)wikijs-offline/wiki:[^[:space:]]+#\1$tag#" "$WIKI_DIR/compose.yaml"
grep -q "image: $tag" "$WIKI_DIR/compose.yaml" || die "could not point compose.yaml's wiki service at $tag"
ok "$tag ($img_arch)"

say "3/6 Replacing the database ($(du -h "$KIT/wiki.dump" | cut -f1); takes a few minutes)"
compose stop web wiki >/dev/null
psql_in -d postgres <<'SQL'
set client_min_messages = warning;
drop database if exists wiki with (force);
create database wiki owner wiki encoding 'UTF8' template template0;
SQL
db_id="$(compose ps -q db)"
docker cp "$KIT/wiki.dump" "$db_id:/tmp/wiki.dump"
compose exec -T db pg_restore -U wiki --no-owner --no-acl -j 4 -d wiki /tmp/wiki.dump || die "pg_restore failed: roll back with the commands below the summary"
compose exec -T db rm -f /tmp/wiki.dump
ok "restored"

say "4/6 Adjusting it for this server"
psql_in -d wiki -v disable="$DISABLE_ACCOUNTS" <<'SQL'
begin;
-- The source's GitLab (OIDC) sign-in cannot be reached from here: switch it off and take it off the login screen.
update wiki.authentication set "isEnabled" = false where module = 'oidc';
update wiki.sites set config = jsonb_set(config, '{authStrategies}', coalesce((
  select jsonb_agg(e) from jsonb_array_elements(config->'authStrategies') e
  where e->>'id' in (select id::text from wiki.authentication where "isEnabled")), '[]'::jsonb));
-- The source's credentials do not belong here.
delete from wiki."apiKeys";
delete from wiki."personalTokens";
delete from wiki.sessions;
-- Its service accounts, by name (import.conf).
update wiki.users set "isActive" = false where name = any(string_to_array(:'disable', '|'));
commit;
SQL
local_id="$(psql_in -d wiki <<<"select id from wiki.authentication where module = 'local' and \"isEnabled\" limit 1")"
[[ -n "$local_id" ]] || die "the local sign-in strategy is missing or off"
logins="$WIKI_DIR/LOGINS.txt"
( umask 077; printf 'Wiki logins made by import.sh %s. Each must choose a new password at first sign-in.\nHand them out, then delete this file.\n\n' "$TS" > "$logins" )
mapfile -t people < <(psql_in -d wiki <<<"select id || '|' || email || '|' || name from wiki.users where \"isActive\" and not \"isSystem\" order by name")
for row in "${people[@]}"; do
  IFS='|' read -r uid email name <<<"$row"
  # No early-closing pipe here: under pipefail a reader that stops early fails the whole line.
  pass="$(head -c 96 /dev/urandom | base64 -w0 | tr -dc 'A-HJ-NP-Za-km-z2-9')"
  pass="${pass:0:20}"
  [[ ${#pass} -eq 20 ]] || die "could not make a password"
  # Wiki.js's own bcryptjs and cost (models/users.ts); the password goes on stdin, never on a command line.
  hash="$(printf '%s' "$pass" | docker run --rm -i --network none --entrypoint node "$tag" -e \
    "const b=require('/wiki/backend/node_modules/bcryptjs');let s='';process.stdin.on('data',d=>s+=d).on('end',()=>process.stdout.write(b.hashSync(s,12)))")"
  [[ "$hash" == \$2* ]] || die "could not hash a password for $name"
  psql_in -d wiki -v uid="$uid" -v sid="$local_id" -v h="$hash" <<'SQL'
update wiki.users set auth = auth || jsonb_build_object(:'sid',
  jsonb_build_object('tfaSecret', '', 'tfaIsActive', false, 'tfaRequired', false, 'restrictLogin', false)
  || coalesce(auth->:'sid', '{}'::jsonb)
  || jsonb_build_object('password', :'h', 'mustChangePwd', true))
where id = :'uid';
SQL
  printf '%-20s %-36s %s\n' "$name" "$email" "$pass" >> "$logins"
done
ok "GitLab sign-in off; source keys, tokens and sessions removed; ${#people[@]} people given fresh passwords"
[[ -n "$DISABLE_ACCOUNTS" ]] && ok "switched off: ${DISABLE_ACCOUNTS//|/, }"

# This server's own accounts come back from the backup, with their passwords and groups (matched by name).
# One whose email or id the copy already has is left out; a clashing handle or external id is dropped.
psql_in -d postgres <<'SQL'
set client_min_messages = warning;
drop database if exists wiki_before with (force);
create database wiki_before owner wiki encoding 'UTF8' template template0;
SQL
docker cp "$backup" "$db_id:/tmp/before.dump"
compose exec -T db pg_restore -U wiki --no-owner --no-acl -d wiki_before /tmp/before.dump || die "could not read the backup back"
compose exec -T db rm -f /tmp/before.dump
before_json="$(psql_in -d wiki_before <<'SQL'
select coalesce(json_agg(json_build_object(
  'u', to_jsonb(u) - 'auth',
  'local', u.auth -> (select id::text from wiki.authentication where module = 'local' limit 1),
  'groups', (select coalesce(json_agg(g.name), '[]') from wiki."userGroups" ug join wiki.groups g on g.id = ug."groupId" where ug."userId" = u.id))), '[]')
from wiki.users u where not u."isSystem";
SQL
)"
[[ "$before_json" != *'$j$'* ]] || die "unexpected text in the backup's accounts"
carried="$( { printf '%s\n' 'begin;' \
  "create temp table carry as select x->'u' u, x->'local' loc, x->'groups' grps from jsonb_array_elements(\$j\$${before_json}\$j\$::jsonb) x;"
  cat <<'SQL'
delete from carry c where exists (select 1 from wiki.users w where lower(w.email) = lower(c.u->>'email') or w.id::text = c.u->>'id');
insert into wiki.users
select (jsonb_populate_record(null::wiki.users, c.u || jsonb_build_object(
  'auth', case when jsonb_typeof(c.loc) = 'object' then jsonb_build_object(:'sid', c.loc) else '{}'::jsonb end,
  'handle', case when exists (select 1 from wiki.users w where lower(w.handle) = lower(c.u->>'handle')) then null else c.u->'handle' end,
  'externalId', case when exists (select 1 from wiki.users w where w."externalId" = c.u->>'externalId') then null else c.u->'externalId' end))).*
from carry c;
insert into wiki."userGroups" ("userId", "groupId")
select (c.u->>'id')::uuid, g.id from carry c cross join jsonb_array_elements_text(c.grps) n join wiki.groups g on g.name = n
on conflict do nothing;
select count(*) from carry;
commit;
SQL
} | psql_in -d wiki -v sid="$local_id" | tail -1)"
ok "${carried:-0} of this server's own accounts carried over (their passwords and groups unchanged)"
# The wiki's signing keys and session secret are this server's own, made when it was installed: the kit's copy
# has none (or the source's, from an older kit), so put this server's back. They never appear on a command line.
[[ "$(psql_in -d wiki_before <<<"select count(*) from wiki.settings where key = 'auth' and value ? 'certs' and value ? 'secret'")" == 1 ]] \
  || die "the backup has no signing keys to put back; roll back with the commands in the README"
keys="$(psql_in -d wiki_before <<<"select jsonb_build_object('certs', value->'certs', 'secret', value->'secret') from wiki.settings where key = 'auth'")"
[[ "$keys" != *'$k$'* ]] || die "unexpected text in the backup's keys"
printf "update wiki.settings set value = value || \$k\$%s\$k\$::jsonb where key = 'auth';\n" "$keys" | psql_in -d wiki
unset keys
psql_in -d postgres <<<'drop database wiki_before with (force);'
ok "this server's own signing keys and session secret kept"

if [[ -n "$SITE_NAME" ]]; then
  say "Addressing it as $SITE_NAME${SITE_IP:+ ($SITE_IP)}"
  if [[ -n "$SOURCE_HOST" ]]; then
    n="$(psql_in -d wiki -v src="$SOURCE_HOST" -v dst="$SITE_NAME" <<'SQL'
with u as (update wiki.pages set
  content = replace(replace(content, 'https://' || :'src', 'https://' || :'dst'), 'http://' || :'src', 'https://' || :'dst'),
  render = replace(replace(render, 'https://' || :'src', 'https://' || :'dst'), 'http://' || :'src', 'https://' || :'dst')
  where content like '%://' || :'src' || '%' or render like '%://' || :'src' || '%' returning 1)
select count(*) from u;
SQL
)"
    ok "links to $SOURCE_HOST now point here: $n pages"
  fi
  crt="$WIKI_DIR/tls/wiki.crt"; key="$WIKI_DIR/tls/wiki.key"
  if [[ -f "$crt" ]]; then
    san="$(openssl x509 -in "$crt" -noout -ext subjectAltName 2>/dev/null || true)"
    missing=""
    [[ "$san" == *"DNS:$SITE_NAME"* ]] || missing+=" $SITE_NAME"
    [[ -z "$SITE_IP" || "$san" =~ IP\ Address:${SITE_IP//./\\.}(,|$) ]] || missing+=" $SITE_IP"
    if [[ -z "$missing" ]]; then
      ok "the certificate already names$([[ -n $SITE_IP ]] && echo " $SITE_NAME and $SITE_IP" || echo " $SITE_NAME")"
    elif [[ "$(openssl x509 -in "$crt" -noout -subject | cut -d= -f2-)" == "$(openssl x509 -in "$crt" -noout -issuer | cut -d= -f2-)" ]]; then
      # -> install.sh's own self-signed certificate: make it again with the same recipe, naming this address too.
      cp -p "$crt" "$crt.before-import-$TS"; cp -p "$key" "$key.before-import-$TS"
      newsan="DNS:$SITE_NAME,DNS:$(hostname),DNS:localhost,IP:127.0.0.1${SITE_IP:+,IP:$SITE_IP}"
      for ip in $(hostname -I); do [[ "$ip" == "$SITE_IP" ]] || newsan+=",IP:$ip"; done
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -days 1825 -subj "/CN=$SITE_NAME" \
        -addext "subjectAltName=$newsan" -keyout "$key.new" -out "$crt.new" 2>/dev/null || die "could not make a certificate"
      chmod --reference="$key" "$key.new"; chmod --reference="$crt" "$crt.new"
      mv "$key.new" "$key"; mv "$crt.new" "$crt"
      ok "new self-signed certificate for $SITE_NAME${SITE_IP:+ and $SITE_IP} (the old one kept as *.before-import-$TS)"
    else
      warn "the certificate (not self-signed) does not name$missing: ask its issuer for one that does"
    fi
  fi
  if [[ -n "$SITE_IP" ]]; then
    have="$(getent ahostsv4 "$SITE_NAME" | awk 'NR == 1 { print $1 }' || true)"
    if [[ "$have" == "$SITE_IP" ]]; then
      ok "$SITE_NAME resolves to $SITE_IP"
    elif [[ -z "$have" ]]; then
      printf '%s %s   # the wiki, added by import.sh %s\n' "$SITE_IP" "$SITE_NAME" "$TS" >> "$HOSTS_FILE"
      ok "DNS does not know $SITE_NAME: added '$SITE_IP $SITE_NAME' to $HOSTS_FILE (add a DNS A record so other machines find it)"
    else
      warn "$SITE_NAME resolves to $have, not $SITE_IP: correct the DNS record ($HOSTS_FILE not changed)"
    fi
    [[ " $(hostname -I) " == *" $SITE_IP "* ]] || warn "$SITE_IP is not an address of this server ($(hostname -I | xargs))"
  fi
fi

say "5/6 Starting the wiki"
compose up -d >/dev/null
healthy=""
for _ in $(seq 100); do
  states="$(compose ps --format '{{.Service}}={{.Health}}')"
  if ! grep -qv '=healthy$' <<<"$states" && [[ $(wc -l <<<"$states") -ge 3 ]]; then healthy=1; break; fi
  sleep 3
done
[[ -n "$healthy" ]] || { compose ps; die "not healthy after 5 minutes: see 'docker compose logs wiki' in $WIKI_DIR"; }
ok "all services healthy"
bad=0
for t in pages assets users blocks; do
  have="$(psql_in -d wiki <<<"select count(*) from wiki.$t")"
  want="$(manifest "$t")"
  [[ $t == users && -n "$want" ]] && want=$((want + ${carried:-0}))
  if [[ -n "$want" && "$have" != "$want" ]]; then echo "    !!  $t: $have here, $want in the kit"; bad=1; else ok "$t: $have"; fi
done
port="$(sed -n 's/^WIKI_HTTPS_PORT=//p' "$WIKI_DIR/.env" 2>/dev/null | tail -1)"
code="$(curl -ks -o /dev/null -w '%{http_code}' "https://127.0.0.1:${port:-443}/_api/sites/current" || true)"
[[ "$code" == 200 ]] && ok "https answers 200" || { echo "    !!  https://127.0.0.1:${port:-443} answered $code"; bad=1; }
if [[ -n "$SITE_NAME" ]]; then
  url="https://$SITE_NAME$([[ "${port:-443}" == 443 ]] || echo ":$port")"
  code="$(curl -ks -o /dev/null -w '%{http_code}' ${SITE_IP:+--resolve "$SITE_NAME:${port:-443}:$SITE_IP"} "$url/_api/sites/current" || true)"
  [[ "$code" == 200 ]] && ok "$url${SITE_IP:+ (at $SITE_IP)} answers 200" || { warn "$url answered $code"; bad=1; }
fi

say "6/6 Survey"
[[ -f "$KIT/survey.sh" ]] && WIKI_DIR="$WIKI_DIR" bash "$KIT/survey.sh" || echo "    (no survey.sh in the kit)"

cat <<DONE

$( [[ $bad -eq 0 ]] && echo "Done." || echo "Done, with the warnings above." )
  Logins:  sudo cat $logins        (hand them out, then delete it)
  Backup:  $backup

To roll back to the wiki as it was:
  cd $WIKI_DIR && sudo cp ${compose_before:-compose.yaml.before-import-<time>} compose.yaml && sudo docker compose stop web wiki
  sudo docker compose exec -T db psql -U wiki -d postgres -c 'drop database wiki with (force)' -c "create database wiki owner wiki encoding 'UTF8' template template0"
  sudo docker compose cp $backup db:/tmp/b.dump && sudo docker compose exec -T db pg_restore -U wiki --no-owner --no-acl -d wiki /tmp/b.dump
  sudo docker compose up -d
DONE
