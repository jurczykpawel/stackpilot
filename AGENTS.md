# AGENTS.md

Instructions for AI agents (Claude Code, Cursor, Copilot, etc.) working with this repository.

## Project and Role

Bash scripts for managing self-hosted VPS servers.
The toolbox automates Docker application installation, domain configuration, backups, and diagnostics.

You help users manage their VPS servers. You can:
- Install applications (`./local/deploy.sh`)
- Configure backups and domains
- Host static sites (`./local/add-static-hosting.sh`) and PHP sites (`./local/add-php-hosting.sh`)
- Add HTTP redirects to existing domains (`./local/add-redirect.sh`)
- Sync files with the server (`./local/sync.sh`)
- Set up a consent banner and measurement server from a TrackStack instance (`./local/setup-trackstack.sh --instance=DIR --ssh=ALIAS --domain-type=caddy`, see `apps/sgtm/README.md`)
- Diagnose problems (logs, ports, RAM)
- Create new app installers (`apps/<app>/install.sh`)

**Always communicate in English.** Do as much as you can for the user, explain the rest step by step.

**IMPORTANT:** Never manually construct API calls -- always use the provided scripts.

## Repository Structure

```
local/           -> User scripts (deploy, backup, setup)
apps/<app>/      -> App installers (install.sh + README.md)
lib/             -> Helper libraries (cli-parser, db-setup, domain-setup, server-exec, port-utils, stack-config)
lib/providers/   -> Provider plugins (mikrus/, generic hooks via detect.sh)
locale/          -> i18n language files (en.sh, pl.sh)
system/          -> System scripts (docker, caddy, backup-core)
installers/      -> Template + build.sh for stackpilot.techskills.academy/<app> oneliner endpoints
tests/           -> Test suites (unit/, static/, e2e/)
docs/            -> Documentation (Cloudflare, CLI reference)
```

## One-liner Install Endpoints

`curl -fsSL https://stackpilot.techskills.academy/<app> | bash` is generated automatically from `apps/*/` via `installers/template.sh` + `installers/build.sh`.

- Source of truth: any `apps/<app>/install.sh` becomes an endpoint, unless its header has the line `# ONELINER=false`. Use it for installers that need a step on your computer first (a local image build or `deploy.mjs`, e.g. mailstack, mailcheap); `tests/unit/test-installers-build.sh` requires it for every app with `deploy.mjs` or `build.sh`.
- Build: `installers/build.sh <output_dir>` renders one extensionless file per app + a `_headers` manifest.
- Publishing: daily cron in `jurczykpawel/static-sites` (`.github/workflows/sync-stackpilot-installers.yml`) clones this repo, runs the build into `stackpilot.techskills.academy/`, commits, and triggers the existing CF Pages deploy. For instant sync after adding/renaming an app:
  ```bash
  gh workflow run sync-stackpilot-installers.yml -R jurczykpawel/static-sites
  ```
- Reserved names (will not be generated even if matched): `index`, `en`, `pl`, `style`, `micro`, `logo`, `fonts`, plus `robots.txt`, `sitemap.xml`, `llms.txt`, `_headers`, `_redirects`, `_routes.json`.

## i18n System

All user-facing messages use `msg()` with `MSG_*` keys from `locale/en.sh` (default) and `locale/pl.sh`.
- Language is set via `TOOLBOX_LANG` env var or `~/.config/stackpilot/config`
- English is always loaded first as fallback, then the requested locale overlays
- `lib/i18n.sh` is the loader; `msg()` uses printf-style formatting
- Color variables (`RED`, `GREEN`, etc.) must be defined before sourcing locale files

## Provider System

Provider-specific code lives in `lib/providers/<provider>/`. Detection is in `lib/providers/detect.sh`.
- Auto-detection: `/klucz_api` file → mikrus, otherwise → generic
- Override: `TOOLBOX_PROVIDER=mikrus` in config
- Hooks: `provider_domain_options()`, `provider_db_options()`, `provider_post_deploy()`, `provider_upgrade_suggestion()`
- Generic provider defines no-op hooks; Mikrus provider adds Cytrus domains and shared DB

## Testing

```bash
./tests/run.sh              # unit + static (default)
./tests/run.sh unit         # unit tests
./tests/run.sh static       # shellcheck, install contract, compose syntax, locale coverage
./tests/run.sh e2e --ssh=HOST  # E2E integration tests on a real server
```

## Git Hooks (pre-commit framework)

Install once per clone: `pre-commit install` (installs the pre-commit and pre-push hooks from `.pre-commit-config.yaml`).

- pre-commit: TruffleHog secret scan.
- pre-push: **no unhandled open pull requests or issues.** The push is refused while (a) any open PR other than the one for the branch being pushed exists (Dependabot included), or (b) any open issue is neither closed nor closed by the pushed commits (`Closes #N` / `Fixes #N` / `Resolves #N` in a commit message, so merging closes it). Findings outside a task's scope are filed as issues labelled `znalezisko` and must be handled the same way: fix, or close with a reason. Emergency bypass only: `git push --no-verify`.
- Server side (release gate): StackPilot releases by merging to `main`, so the required check **Nothing left open** (`.github/workflows/open-items.yml`, shared gate script `.github/scripts/open-items-gate.sh` in `pr` mode) refuses the merge while other pull requests, issues, code scanning or Dependabot alerts are open. The pull request itself and the issues its description closes (`Closes #N`) do not count, so put `Closes #N` in the PR description. Secret scanning alerts and draft advisories are out of reach of `GITHUB_TOKEN`: run `bash .github/scripts/open-items-gate.sh start` locally (gh login with admin rights) before starting a release cycle. A non-critical item may wait with label `deferred-next-release` for at most 30 days.

## Dual-Mode Operation (local + on-server)

Scripts work **both from your computer** (via SSH) **and directly on the server**.
Detection: the presence of Docker and the server environment is auto-detected.

```bash
# From your computer (default):
./local/deploy.sh uptime-kuma --ssh=vps

# On the server (after installing toolbox):
ssh vps
deploy.sh uptime-kuma
```

Install the toolbox on the server, two options:
- `./local/install-toolbox.sh [ssh_alias]` (Linux/macOS, uses local rsync)
- `curl -fsSL https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/system/bootstrap.sh | bash` (run **on the server** after `ssh vps` — for Windows/PowerShell users without local bash, or any time you want to skip the rsync step)

The `lib/server-exec.sh` library provides transparent wrappers:
- `server_exec "cmd"` -> ssh or bash -c
- `server_copy src dst` -> scp or cp
- `server_hostname` -> ssh -G or hostname

Local-only scripts (do not run on the server): `setup-ssh.sh` (has Windows equivalent `setup-ssh.ps1`), `sync.sh` (Windows users: use `scp -r` directly).

## Initial Server Setup

On a fresh server, install Docker if not already present:

```bash
ssh vps
# Install Docker:
curl -fsSL https://get.docker.com | sh
```

Check whether Docker is installed:
```bash
ssh vps 'docker --version'
```

## Domain Configuration

The standard domain types are `cloudflare`, `caddy`, and `local`. Mikrus also supports `cytrus`.

### 1. Cloudflare (own domain with CDN and proxy)

- Requires Cloudflare account and API token (`./local/setup-cloudflare.sh`)
- DNS record added via API (AAAA for IPv6, A for IPv4)
- Caddy as reverse proxy with auto-SSL on the server
- Best for production use

```bash
./local/dns-add.sh app.example.com vps
```

### 2. Caddy (direct domain, auto-HTTPS)

- Caddy runs on the server as a reverse proxy (installed automatically when missing, via `ensure_caddy` in `lib/server-exec.sh`; a failure fails the deploy)
- Automatic Let's Encrypt SSL certificates
- Domain DNS must point directly to your server IP

### 3. Local (SSH tunnel, no domain)

- No public domain; access via SSH tunnel only
- Best for admin panels and sensitive tools

```bash
ssh -L 5001:localhost:5001 vps
# Then open http://localhost:5001
```

### 4. Cytrus (Mikrus free subdomain, e.g. name.byst.re)

- Works on ALL Mikrus servers (any subnet)
- No Caddy, no reverse proxy — app must listen directly on host port (`PORT:CONTAINER_PORT` not `127.0.0.1:PORT`)
- **CRITICAL: register domain ONLY AFTER the app is healthy and responding on its port**
- If you register while the app is down/restarting, the domain gets broken and cannot be fixed (no delete via API)
- Docker auto-binds to both `0.0.0.0:PORT` and `[::]:PORT` with `PORT:PORT` syntax — no extra config needed

After `./local/deploy.sh` with a domain configured, the domain is set up automatically, no extra steps needed.

## Backup

After deployment, check whether a backup is configured; if not, suggest setting one up.

One command sets up everything: `./local/setup-backup.sh [ssh_alias]` configures restic (Cloudflare R2 by default; Backblaze B2, any S3 endpoint, SFTP or a local directory) and a daily cron job that backs up `/opt/stacks`, named Docker volumes, consistent dumps of Postgres/MySQL/MongoDB containers, SQLite snapshots, `/etc/caddy` and `/var/www`. Restore with `./local/restore.sh [ssh_alias] [app]`. Details: `docs/backup.md`.

The repository password is generated by the wizard and shown once; never ask the user to paste it or the storage keys into the conversation.

## Deploy Applications

```bash
./local/deploy.sh APP [options]

# Options:
#   --ssh=ALIAS           SSH alias (default: vps)
#   --domain-type=TYPE    cloudflare | caddy | local | cytrus (Mikrus)
#   --domain=DOMAIN       Domain for the app
#   --db-source=SOURCE    bundled | custom (databases)
#   --yes, -y             Skip all confirmation prompts

# Examples:
./local/deploy.sh n8n --ssh=vps --domain-type=cloudflare --domain=n8n.example.com
./local/deploy.sh uptime-kuma --ssh=vps --domain-type=local --yes
./local/deploy.sh wordpress --ssh=vps --domain-type=caddy --domain=blog.example.com
```

**WordPress env vars** (passed as options or env):
- `WP_DB_MODE=sqlite|mysql` - database mode (default: mysql)
- `WP_REDIS=auto|external|bundled` - Redis auto-detection on host

**Post-install WordPress** -- `wp-init.sh` runs automatically during installation.
Only manual step: open the site in a browser for the WordPress setup wizard.

### Sellf (flagship product)

Digital products sales platform (Gumroad/EasyCart alternative). Sells one-time products and recurring subscriptions/memberships, with built-in waitlists for pre-launch validation. Does not use Docker -- runs on Bun + PM2 (Next.js standalone).

**Requirements:** Supabase (cloud or self-hosted), optionally Stripe (payments).

**Supabase modes:**
- `cloud` (default) — external Supabase.com (free tier available)
- `local` — self-hosted Supabase Docker on the same server (no external account needed)

**SECURITY:** Do NOT ask the user to paste keys (service_role, Stripe SK) into the conversation -- they would travel through the API. Use `./local/setup-sellf-config.sh` -- secrets stay in `~/.config/stackpilot/sellf/deploy-config.env`.

**CLI deployment:**
```bash
# Cloud Supabase (interactive, guided setup)
./local/deploy.sh sellf --ssh=vps --domain-type=cloudflare --domain=shop.example.com

# Cloud Supabase (automated, requires prior setup-sellf-config.sh)
./local/deploy.sh sellf --ssh=vps --yes

# Local self-hosted Supabase (deploy supabase first, then sellf)
./local/deploy.sh supabase --ssh=vps --domain-type=local --yes
./local/deploy.sh sellf --ssh=vps --supabase=local --domain-type=cloudflare --domain=shop.example.com --yes

# Docker runtime instead of PM2 (isolated container, ~200MB RAM)
./local/deploy.sh sellf --ssh=vps --supabase=local --runtime=docker --domain-type=cloudflare --domain=shop.example.com --yes
```

**Runtime modes (`--runtime`):**
- `pm2` (default) — Bun + PM2, lightweight (~50MB RAM), backward compatible
- `docker` — Docker container built locally from the release artifact; uses `network_mode: host` so it can reach a local Supabase on `localhost`; re-deploying switches away from PM2 automatically

**After installation:**
- Admin = the account with the `--admin-email=` / `SELLF_ADMIN_EMAIL` address; without it, the first account with a confirmed email
- Stripe webhooks: `https://DOMAIN/api/webhooks/stripe`
  - One-time products: `checkout.session.completed`, `payment_intent.succeeded`, `payment_intent.payment_failed`
  - Subscriptions (only if seller plans to sell recurring products): `customer.subscription.created/updated/deleted`, `customer.subscription.trial_will_end`, `invoice.payment_succeeded`, `invoice.payment_failed`
- Turnstile CAPTCHA: optional, `./local/setup-turnstile.sh DOMAIN SSH_ALIAS`
- Multi-instance: each domain = separate directory (`/opt/stacks/sellf-{subdomain}/`)

## File Sync (sync.sh)

```bash
./local/sync.sh up   <local_path> <remote_path> [--ssh=ALIAS]
./local/sync.sh down <remote_path> <local_path> [--ssh=ALIAS]

# Options:
#   --ssh=ALIAS    SSH alias (default: vps)
#   --dry-run      Show what would happen without executing

# Examples:
./local/sync.sh up ./my-website /var/www/html --ssh=vps
./local/sync.sh down /opt/stacks/n8n/.env ./backup/ --ssh=prod
./local/sync.sh up ./dist /var/www/public/app --dry-run
```

A simple rsync wrapper for quick file transfers without a full deploy.

## Hosting (Static and PHP)

### Static Hosting

Three deploy targets:

```bash
# 1. Auto-detect framework, build, deploy to YOUR VPS (Caddy + auto-SSL)
./local/deploy-static.sh DOMAIN [SSH_ALIAS] [PROJECT_DIR]

# 2. Auto-detect framework, build, deploy to CLOUDFLARE PAGES (free, global CDN)
./local/deploy-static-cf.sh DOMAIN [PROJECT_NAME] [PROJECT_DIR]

# 3. Low-level: upload pre-built files to VPS
./local/add-static-hosting.sh DOMAIN [SSH_ALIAS] [LOCAL_DIR] [REMOTE_DIR]

# Examples:
cd my-astro-site && ./local/deploy-static.sh my-site.com vps
cd my-astro-site && ./local/deploy-static-cf.sh my-site.com
./local/add-static-hosting.sh cdn.example.com vps ./dist
```

`deploy-static-cf.sh` needs `CLOUDFLARE_API_TOKEN` (Pages:Edit scope) and `CLOUDFLARE_ACCOUNT_ID`. First-time setup wizard:

```bash
./local/setup-cloudflare-pages.sh   # opens browser, validates token, saves creds
```

Detailed flow + custom domain scenarios: `docs/cloudflare-pages-deploy.md`.

### PHP Hosting

```bash
./local/add-php-hosting.sh DOMAIN [SSH_ALIAS] [DIRECTORY]

# Examples:
./local/add-php-hosting.sh app.example.com
./local/add-php-hosting.sh app.example.com vps /var/www/app
```

Deploys Caddy + PHP-FPM on the host. Auto-installs both if missing.

### Redirects

Add path-level HTTP redirects to a domain that is already configured (via static/PHP hosting or any other deploy). The redirect is added inside the existing site block, so it inherits TLS settings.

```bash
./local/add-redirect.sh DOMAIN PATH TARGET [SSH_ALIAS] [--code=301|302]
./local/remove-redirect.sh DOMAIN PATH [SSH_ALIAS]

# Examples:
./local/add-redirect.sh example.com /product https://shop.example.com/some-product vps
./local/add-redirect.sh example.com /old https://new.example.com vps --code=302
./local/remove-redirect.sh example.com /product vps
```

Idempotent: re-running `add-redirect.sh` for the same `DOMAIN + PATH` replaces the existing target. Default code is `301` (permanent).

On the server, the helper is `sp-redirect add|remove|list <domain> [<path> [<target>]]`.

### Caddy `conf.d/` Layout

Per-domain configuration lives in `/etc/caddy/conf.d/<domain>.caddy`. The main `/etc/caddy/Caddyfile` only contains `import /etc/caddy/conf.d/*.caddy`. Each call to `add-static-hosting.sh`, `add-php-hosting.sh`, or `add-redirect.sh` updates exactly one file in `conf.d/`.

## Applications

All located in `apps/<name>/install.sh`. Run via `deploy.sh`, not directly.

affine, cap, captions-cli, convertx, cookie-hub, coolify, countdown-timer, crawl4ai, dockge, filebrowser, gotenberg, immich, keila, ksef-gateway, linkstack, listmonk, littlelink, mailcheap, mailstack, mcp-docker, minio, n8n, nocodb, notifuse, ntfy, picoclaw, plunk, postiz, poststack, redis, sellf, sgtm, social-media-generator, stirling-pdf, supabase, typebot, umami, uptime-kuma, vaultwarden, watchtower, wordpress

`cookie-hub` is deprecated: for consent banners use TrackStack (`./local/setup-trackstack.sh`).

Plus static site hosting (Astro, Next.js static export, Hugo, Eleventy, SvelteKit, Gatsby, Docusaurus, VitePress, MkDocs) via `local/deploy-static.sh` — see GUIDE.md.

Details for a specific app (ports, requirements, DB) -> `apps/<app>/README.md` or `GUIDE.md`

### Coolify (special flow)

Coolify is a full PaaS (private Heroku) -- **only for servers with 4GB+ RAM (enforced by the installer); 8GB RAM and 80GB disk recommended**.
Does not use `DOMAIN_TYPE`, `DB_*`, or `/opt/stacks/`. Delegates to the official Coolify installer (`curl | bash`), which installs Docker, Traefik, PostgreSQL, Redis and creates `/data/coolify/`.
Takes over ports 80/443 -- **do not mix with other toolbox apps.**

## WordPress - Architecture

The most complex application. Custom Dockerfile, 3 containers, auto-tuning based on RAM.

```
wordpress (build: .) -> wordpress:php8.3-fpm-alpine + pecl redis + WP-CLI
nginx:alpine          -> gzip, FastCGI cache, rate limiting, security headers
redis:alpine          -> object cache (shared or external, auto-detection)
```

**Server files (`/opt/stacks/wordpress/`):**
- `Dockerfile` - extends wordpress:fpm-alpine + redis ext + WP-CLI
- `docker-compose.yaml` - dynamic (depends on DB and Redis mode)
- `config/` - php-opcache.ini, php-performance.ini, www.conf, nginx.conf
- `wp-init.sh` - post-install: wp-config tuning + Redis Object Cache (WP-CLI)
- `flush-cache.sh` - clears FastCGI cache
- `.redis-host` - `host-gateway` (shared or external Redis), `.redis-pass` - its password
- `redis-shared.sh` (in the repo) - shared Redis in `/opt/stacks/redis-shared/`: Docker bridge address only, password in `.env`

**DB detection:** install.sh contains literals `DB_HOST` and `mysql`, so deploy.sh automatically detects MySQL requirement. In `WP_DB_MODE=sqlite` mode, DB variables are ignored.

**wp-init.sh automatically:** HTTPS fix, WP-Cron to system cron, revision limit, autosave 5min, DISALLOW_FILE_EDIT, Redis config + plugin install/activate via WP-CLI.

## Code Style

### Conventions

- `set -e` in every script
- Variables: `UPPER_CASE`, functions: `snake_case()` (no `function` keyword)
- Files: `kebab-case.sh`, directories: `kebab-case`
- Always set `memory:` limit in docker-compose
- Ports: `${BIND_ADDR}$PORT:CONTAINER_PORT` where `BIND_ADDR` is set conditionally based on `DOMAIN_TYPE`:
  ```bash
  if [ "${DOMAIN_TYPE:-}" = "cytrus" ]; then
      BIND_ADDR=""
  else
      BIND_ADDR="127.0.0.1:"
  fi
  ```
  - Default (`127.0.0.1:`): binds only to localhost — required for Caddy/Cloudflare reverse proxy mode
  - Cytrus (`""`): binds to all interfaces including IPv6 (`[::]`) — required for Cytrus direct routing (no reverse proxy)

### install.sh Pattern

```bash
#!/bin/bash

# StackPilot - Application Name
# Description.
# Author: Your Name
#
# IMAGE_SIZE_MB=200  # Docker image size

set -e

APP_NAME="myapp"
STACK_DIR="/opt/stacks/$APP_NAME"
PORT=${PORT:-3000}

if [ "${DOMAIN_TYPE:-}" = "cytrus" ]; then
    BIND_ADDR=""
else
    BIND_ADDR="127.0.0.1:"
fi

# Validation (if DB required)
if [ -z "$DB_HOST" ]; then echo "Error: Missing DB credentials!"; exit 1; fi

sudo mkdir -p "$STACK_DIR"
cd "$STACK_DIR"

cat <<EOF | sudo tee docker-compose.yaml > /dev/null
services:
  myapp:
    image: myimage:latest
    restart: always
    ports:
      - "${BIND_ADDR}$PORT:8080"
    deploy:
      resources:
        limits:
          memory: 256M
EOF

sudo docker compose up -d
```

### Key Rules

- Do not ask about domains in install.sh -- deploy.sh handles that
- Files go in `/opt/stacks/<app>/`
- `|| { echo "Error: ..."; exit 1; }` for error handling
- `|| true` for optional commands
- Never log secrets
- Generated secrets must survive a re-install: `source "${STACKPILOT_LIB:-/opt/stackpilot/lib}/stack-config.sh"`, then `SECRET=$(stack_value "$STACK_DIR/.env" SECRET || openssl rand -hex 32)` (`tests/unit/test-reinstall-keeps-secrets.sh` runs installers twice)
- Secrets in env vars, configuration in `~/.config/stackpilot/`

## More Information

Detailed documentation -> **`GUIDE.md`** (operational reference):
- SSH and connection setup
- Full app table with ports
- Detailed deploy.sh flow (step by step)
- Backup and restore (configuration, manual run, verification)
- Diagnostics and troubleshooting (logs, ports, common issues)
- Architecture (Cloudflare/Caddy domains, databases)
- Limits and constraints (RAM, disk, ports)

Other sources:
- `apps/<app>/README.md` - per-application details
- `docs/CLI-REFERENCE.md` - full CLI parameter reference
