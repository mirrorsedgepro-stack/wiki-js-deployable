#!/usr/bin/env bash
# Read-only survey of a Wiki.js server installed by this repo's install.sh (or any Docker Compose Wiki.js).
#
#   sudo bash survey.sh            # writes survey-<host>-<UTC time>.txt next to this script
#   sudo WIKI_DIR=/opt/wikijs bash survey.sh
#
# It changes nothing and prints no secret: from .env it shows key names only, never values, and it reads
# counts from the database, not content. Run it from the USB stick, so the result is on the stick to bring back.
set -uo pipefail

WIKI_DIR="${WIKI_DIR:-/opt/wikijs}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$HERE/survey-$(hostname -s 2>/dev/null || echo host)-$(date -u +%Y%m%dT%H%M%SZ).txt"

section() { printf '\n== %s\n' "$1"; }
# Each probe runs on its own; one that fails says so and the survey goes on.
run() { "$@" 2>&1 || echo "(exit $?: $*)"; }
compose() { (cd "$WIKI_DIR" && docker compose "$@"); }
sql() { compose exec -T db psql -U wiki -d wiki -At -c "$1" 2>&1 || echo "(query failed)"; }

{
  echo "Wiki.js server survey, $(date -u +%FT%TZ)"
  echo "survey.sh from wiki-js-deployable; WIKI_DIR=$WIKI_DIR; run as uid $(id -u)"

  section "Host"
  run hostnamectl --static
  run grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release
  echo "arch: $(dpkg --print-architecture 2>/dev/null || uname -m)   kernel: $(uname -r)"
  echo "cpus: $(nproc)"
  run free -h
  section "Disk"
  run df -h / /var/lib/docker "$WIKI_DIR"

  section "Docker"
  run docker version --format 'engine {{.Server.Version}}, client {{.Client.Version}}'
  run docker compose version
  run docker info --format 'root dir {{.DockerRootDir}}, storage {{.Driver}}, containers {{.Containers}} ({{.ContainersRunning}} running)'
  run docker image ls --format '{{.Repository}}:{{.Tag}}  {{.ID}}  {{.Size}}'

  section "$WIKI_DIR"
  if [[ -d "$WIKI_DIR" ]]; then
    run ls -la "$WIKI_DIR"
    [[ -f "$WIKI_DIR/.env" ]] && echo ".env keys (values not shown): $(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$WIKI_DIR/.env" | tr -d = | tr '\n' ' ')"
    run grep -nE '^\s*image:' "$WIKI_DIR/compose.yaml"

    section "Containers"
    run compose ps --format 'table {{.Service}}\t{{.Image}}\t{{.Status}}'

    section "Versions"
    echo "wiki: $(compose exec -T wiki sh -c 'grep -m1 "\"version\"" /wiki/backend/package.json' 2>/dev/null | tr -d ' ,' || echo '?')"
    echo "postgres: $(sql 'show server_version')"
    echo "database size: $(sql 'select pg_size_pretty(pg_database_size(current_database()))')"

    section "Content (counts only)"
    for t in pages pageHistory assets users groups blocks comments tags; do
      echo "$t: $(sql "select count(*) from wiki.\"$t\"")"
    done
    echo "site hostnames (* = any; a set name makes https://127.0.0.1 and the health check 404): $(sql "select string_agg(hostname, ', ') from wiki.sites")"
    echo "sign-in strategies (module:enabled): $(sql "select string_agg(module || ':' || \"isEnabled\", ', ') from wiki.authentication")"
    echo "content blocks (key version): $(sql "select string_agg(block || ' ' || coalesce(definition->>'version', '?'), ', ' order by block) from wiki.blocks where \"isCustom\"")"
    echo "top folders: $(sql "select string_agg(f || ' ' || n, ', ') from (select split_part(path, '/', 1) f, count(*) n from wiki.pages group by 1 order by 2 desc limit 15) t")"

    section "Wiki log (last 50 lines)"
    run compose logs --no-color --tail 50 wiki
  else
    echo "not found: set WIKI_DIR to where compose.yaml is"
  fi

  section "Listening ports"
  run ss -ltnp

  section "Reachability (from this server)"
  run curl -ks -o /dev/null -w 'https://127.0.0.1/_api/sites/current -> %{http_code}\n' https://127.0.0.1/_api/sites/current
} > "$OUT" 2>&1

echo "Survey written: $OUT"
