# Wiki.js 3.7.0 requirements, offline, for Ubuntu 24.04

**To run the wiki you do not need this.** The main zip's images already hold Node.js, npm and the npm packages.
This is the same software outside Docker, with the build tools, for working on Wiki.js with no internet.

| Folder | What it is |
| --- | --- |
| `node/` | Node.js 26.13.1, which includes npm and npx |
| `npm-cache/` | Every npm package in Wiki.js's three lock files (backend, frontend, blocks; build tools too) and Puppeteer |
| `wiki-src/` | Wiki.js source, at the commit the 3.7.0 image was built from (AGPL-3.0) |
| `chrome/` | The headless Chrome that Puppeteer uses to render pages |
| `debs/` | git, pandoc, Python 3, compilers, Chrome's libraries, PostgreSQL 18, nginx, and all they depend on |

## Install

Check the zip with `sha256sum -c`, then unpack it with Python (`unzip` may not be installed yet):

    python3 -m zipfile -e wikijs-offline-requirements-3.7.0-ubuntu24.04-<arch>.zip .
    cd wikijs-offline-requirements-3.7.0-ubuntu24.04-<arch>
    sudo bash install-requirements.sh

PostgreSQL and nginx are only installed if you name them: `sudo bash install-requirements.sh postgresql-18 nginx`.
They start at once, and nginx takes port 80, so **do not add nginx on a server that runs the Docker wiki**.
This does not set up a wiki without Docker: it only installs the software.

## Use npm offline

As your own user, from the unpacked folder:

    C="$PWD/npm-cache"; chmod +x chrome/chrome-headless-shell/*/*/chrome-headless-shell
    (cd wiki-src/blocks   && npm ci --offline --cache "$C" && npm run build)
    (cd wiki-src/frontend && npm ci --offline --cache "$C" && npm run build)     # needs about 8 GB of memory
    (cd wiki-src/backend  && npm ci --offline --cache "$C")

Puppeteer, after the backend (the version is `installVersion` in `wiki-src/backend/modules/extensions/puppeteer/definition.yml`):

    (cd wiki-src/backend && PUPPETEER_SKIP_DOWNLOAD=1 npm install --offline --cache "$C" --no-save puppeteer@$(sed -n 's/^installVersion: *//p' modules/extensions/puppeteer/definition.yml))
    export PUPPETEER_CACHE_DIR="$PWD/chrome"

Only the packages in those lists are included: a different package or version needs the internet.
