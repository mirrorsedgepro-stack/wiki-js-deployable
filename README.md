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

## Importing another wiki's data

To make this server an exact copy of another Wiki.js 3 (every page and its history, file, group, content block and
setting), build a transfer kit on the machine that hosts the source wiki, then run it here. Your own accounts are kept.

On the source machine (connected, Docker):

    tools/build-transfer-kit.sh /media/usb amd64     # or arm64; -> /media/usb/wiki-transfer-<date>/

The defaults fit the ARES-J wiki; the script's header lists what to set for another source.

The kit holds two large files, so use a stick of 16 GB or more formatted exFAT or ext4, not FAT32. The kit has:
- the source's Wiki.js image;
- a `pg_dump` of its database;
- `import.sh`, `survey.sh`, a manifest and checksums.

Then on this server, from the kit's folder:

    sudo bash import.sh
    sudo cat /opt/wikijs/LOGINS.txt

To give the wiki this server's own address, add its DNS name and IP: `sudo bash import.sh wiki.example.net 10.0.0.5`.
Links to the source's address are pointed at that name, a self-signed certificate is remade to name it, and the
name is added to `/etc/hosts` if DNS does not know it yet. This overrides any address the kit was built with, so one
kit can be imported on any network.

`import.sh` does this, in order:
1. Checks the files and the free space.
2. Backs up this wiki to `/opt/wikijs/backup-before-import-<time>.dump`.
3. Loads the image and replaces the database.
4. Switches off the source's GitLab/OIDC sign-in and removes its API keys, tokens and sessions.
5. Switches off the accounts the kit names, such as the source's service accounts.
6. Gives the source's other people fresh passwords. Each must change theirs at first sign-in; they are listed in `LOGINS.txt`.
7. Carries this server's own accounts over from the backup, with their passwords and groups. It skips any whose email the copy already has.
8. Starts the wiki and compares its counts with the kit's.
9. Runs the survey.

**When no USB stick can reach the server**, for example when the only connected machine is a virtual jump box
that can download from GitHub but not sign in to it, build the kit with `--sealed`:

    tools/build-transfer-kit.sh OUT amd64 --sealed     # passphrase -> OUT/wiki-transfer-<date>.passphrase

The database, manifest and settings are encrypted (gpg, AES-256) and every large file is split into parts under
GitHub's 2 GiB limit, so the kit can go on a public release. Without the passphrase it is unreadable. Pass the
passphrase on separately, never with the kit. On the jump box, download every file of the release into one folder
and copy it to the server (`scp -r`) into a folder with 15 GB free that you can write
to without sudo, such as your home folder. Then `sudo bash import.sh` there
checks the parts, asks for the passphrase and carries on as above. Delete the release once the import is done.

Every kit, sealed or not, is cleaned before it is written. It carries no API keys, tokens, sessions, password
hashes, sign-in or storage secrets, mail password, or the source wiki's own signing keys; the target keeps its own.

If it stops part-way, fix what it says and run it again: it keeps using the first backup. At the end it prints the
commands to roll back.

Re-running a newer kit later replaces the wiki again, so changes made here since the last import are lost, apart from
the accounts.

## Keeping a copy up to date

Continue using the full transfer procedure for installations. The delta helper for #5
only prepares a **private, unencrypted staging directory**. Never publish that directory.
It contains Git history, including commit messages, author details and deleted content.
It does not advance transfer state, change Wiki.js or replace the full kit.

On a connected development machine, test the Git step with a dedicated JCEE export
repository and the full commit ID already present on the destination.

```sh
python3 tools/test-delta-bundle.py
python3 tools/delta-bundle.py "$REPO" "$NEW_DIR" --since "$LAST" \
  --wiki-digest "$WIKI_DIGEST" --source-host "$SOURCE_HOST" --dry-run
```

Remove `--dry-run` to write the bundle and manifest locally. The helper checks the
baseline and every incoming tree for files outside `en/jcee/` except the root
`.gitignore`. Renames count as a deletion and an addition. The supplied image digest
is recorded for a future importer. Sealing, target verification, sync and rollback
still require a separate implementation and rehearsal before use on a real wiki.

## Building the zips

On a connected Linux machine with Docker: `build/build-package.sh amd64` and `build/build-package.sh arm64`.
`build/build-requirements.sh amd64|arm64` makes the requirements zips. Output goes to `dist/`. Images are pinned by digest; `build/fetch-debs.sh` downloads Docker's Ubuntu packages
and all their dependencies, checking signatures.

https://drive.google.com/file/d/13jzBQs07YQAMJFqGxsx8Rqm_cSz7EN7U/view?usp=sharing

