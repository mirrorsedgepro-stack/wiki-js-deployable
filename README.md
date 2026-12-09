# Wiki.js offline installer for Ubuntu 24.04

Installs Wiki.js 3.7.0 on an Ubuntu 24.04 server that has **no internet**. One zip holds everything:
Docker and its Ubuntu packages, and the Wiki.js, PostgreSQL 18 and nginx images. Node.js, npm and every npm
package Wiki.js needs are inside the Wiki.js image (upstream's, unchanged).

| Zip | For |
| --- | --- |
| `wikijs-offline-3.7.0-ubuntu24.04-amd64.zip` | x86-64 (Intel / AMD) |
| `wikijs-offline-3.7.0-ubuntu24.04-arm64.zip` | ARM64 |

Download them from this repo's **Releases** page (they are too big for git). `dpkg --print-architecture` tells you which you need.

## Install

Needs: Ubuntu 24.04 LTS, 15 GB free disk, 4 GB memory, ports 80 and 443 free.

1. Copy the zip and its `.sha256` file to the server. Each zip is about 1.2 GB, so any USB drive works.
2. On the server, in that folder (python3 comes with Ubuntu; `unzip` may not):

       sha256sum -c wikijs-offline-*.zip.sha256
       python3 -m zipfile -e wikijs-offline-3.7.0-ubuntu24.04-<arch>.zip .
       cd wikijs-offline-3.7.0-ubuntu24.04-<arch>
       sudo bash install.sh

3. Read the login it made: `sudo cat /opt/wikijs/ADMIN_LOGIN.txt`
4. Open the address shown. The browser warns once about the certificate, because the server made its own.
   Sign in, choose a new password, then delete `ADMIN_LOGIN.txt`.

Options, as environment variables (for example `sudo WIKI_HTTPS_PORT=8443 bash install.sh`):
`WIKI_DIR` (default `/opt/wikijs`), `WIKI_HTTP_PORT` (80), `WIKI_HTTPS_PORT` (443), `WIKI_ADMIN_EMAIL` (`admin@wiki.local`).

If it stops, fix what it says and run it again: it carries on, and never replaces an installed wiki's data.
`sudo bash install.sh --packages-only` installs only Docker.

Each server gets its own database password, administrator password and TLS certificate; none are in the zip.

## npm and the other requirements

The main zip already has everything the wiki needs to run. To have the same software outside Docker (Node.js, npm and
every npm package Wiki.js uses, its source, headless Chrome, git, pandoc, compilers, PostgreSQL 18, nginx), for example
to build Wiki.js with no internet, also take `wikijs-offline-requirements-3.7.0-ubuntu24.04-<arch>.zip` (about 0.7 GB)
from the same release. How to use it: [requirements/README.md](requirements/README.md).

## Looking after it

    cd /opt/wikijs
    sudo docker compose ps                  # state
    sudo docker compose logs --tail 50 wiki
    sudo docker compose stop                # stop;  start again: sudo docker compose up -d
    sudo docker compose exec -T db pg_dump -U wiki -d wiki -Fc > wiki-backup.dump   # back up

It starts again by itself after a reboot. **`docker compose down -v` deletes the wiki's data.** To use your own
certificate, replace `tls/wiki.crt` and `tls/wiki.key`, then `sudo docker compose restart web`.

## Surveying a server

`tools/survey.sh` records what a server has, without changing anything or printing any secret. It records:
- the OS, CPU type, memory and disk;
- the Docker and Compose versions;
- the wiki's containers and images;
- the Wiki.js and PostgreSQL versions;
- page, file, account and block counts;
- the sign-in methods and listening ports;
- the last 50 wiki log lines.

Of `.env` it shows key names only. Copy it to a USB stick, then on the server:

    sudo bash survey.sh            # writes survey-<host>-<time>.txt next to itself, on the stick
    sudo WIKI_DIR=/srv/wiki bash survey.sh   # if the wiki is not in /opt/wikijs

Bring the stick back to read the result.

## Building the zips

On a connected Linux machine with Docker: `build/build-package.sh amd64` and `build/build-package.sh arm64`.
`build/build-requirements.sh amd64|arm64` makes the requirements zips. Output goes to `dist/`. Images are pinned by digest; `build/fetch-debs.sh` downloads Docker's Ubuntu packages
and all their dependencies, checking signatures.
