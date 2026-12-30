# CLI Reference - StackPilot

Complete command-line interface documentation for StackPilot.

## Table of Contents

- [Overview](#overview)
- [Configuration Priority](#configuration-priority)
- [deploy.sh - Main Script](#deploysh---main-script)
- [setup-trackstack.sh](#setup-trackstacksh)
- [Global Options](#global-options)
- [Database Configuration](#database-configuration)
- [Domain Configuration](#domain-configuration)
- [Operating Modes](#operating-modes)
- [Config File](#config-file)
- [Per-Application Environment Variables](#per-application-environment-variables)
- [Examples](#examples)
- [Static Site Deployment](#static-site-deployment)

---

## Maintenance commands

- `local/update-all.sh [--ssh=ALIAS] [--only=a,b] [--skip=c,d] [--yes]` previews updates. Add `--yes` to apply. Compose stacks without running containers require explicit selection with `--only`. Unknown names in `--only` abort the run.
- `sp-expose DOMAIN PORT --cf-lock` restricts the reverse proxy to Cloudflare and forwards visitor IPs. Enable Cloudflare proxying for the domain first.
- `apps/n8n/backup.sh --key-saved` keeps seven logical backups. Use this flag only after verifying the encryption key in your password manager. Exports omit the key and all archives remain by default.

## Overview

StackPilot supports three operating modes:

1. **Interactive** - the script prompts for missing values
2. **Semi-automatic** - some values from CLI, rest interactively
3. **Fully automated** - all values from CLI + `--yes`

```bash
# Interactive
./local/deploy.sh uptime-kuma --ssh=vps

# Fully automated
./local/deploy.sh uptime-kuma --ssh=vps --domain-type=caddy --domain=status.example.com --yes
```

---

## Configuration Priority

Values are resolved in the following order (highest priority first):

```
1. CLI flags             --db-host=psql.example.com
2. Environment vars      DB_HOST=psql.example.com ./deploy.sh ...
3. Config file           ~/.config/stackpilot/defaults.sh
4. Interactive prompts   (only when --yes is not set)
```

---

## deploy.sh - Main Script

```bash
./local/deploy.sh APP [options]
```

### Arguments

| Argument | Description |
|----------|-------------|
| `APP` | Application name (e.g. `n8n`, `uptime-kuma`) or path to a script |

### Examples

```bash
# By application name
./local/deploy.sh n8n

# By path
./local/deploy.sh apps/n8n/install.sh

# System script
./local/deploy.sh system/caddy-install.sh
```

---

## setup-trackstack.sh

```bash
./local/setup-trackstack.sh --instance=DIR [--ssh=ALIAS] [--domain-type=caddy|cloudflare] [--yes]
```

Order: `trackstack check`, `plan`, confirmation (`--yes` skips it), `publish`, `server-config`, `deploy.sh sgtm` at the server address, `status`. The exit code is that of `status`. An instance without a server container needs no `--domain-type` and ends after `status`. More than one server container or address is refused before publishing.

With `hosting.type: "server"` the command reads hosts from `brands/*.json`. Without hosts it skips the banner. To log consents and withdrawals, add `"consentLog": {}` to `instance.json`.

Before `plan` it checks Docker Compose, the current instance and each host’s Caddy block. A block with custom `handle_errors` needs manual setup (path C in TrackStack’s `docs/client-setup.md`). After `publish` it builds the banner copies, installs `/opt/stacks/trackstack-consent` and routes `/_c/*` for the listed hosts only.

| Variable | Meaning |
|----------|---------|
| `TRACKSTACK_DIR` | Existing TrackStack checkout with dependencies installed. Without it version `v1.2.0` is cloned to `~/.cache/stackpilot/` |
| `GTM_SA_KEY`, `CLOUDFLARE_API_TOKEN`, `TRACKSTACK_SECRET_*` | Keys, read by TrackStack itself |
| `SGTM_REPLACE_CONFIG=yes` | Replace the configuration of another sGTM already on the server |
| `CONSENT_REPLACE_INSTANCE=yes` | Replace another instance’s banner and keep its log in a separate volume |

## Global Options

### SSH

| Flag | Description | Default |
|------|-------------|---------|
| `--ssh=ALIAS` | SSH alias from `~/.ssh/config` | `vps` |

```bash
./local/deploy.sh n8n --ssh=vps
./local/deploy.sh n8n --ssh production
```

### Operating Modes

| Flag | Description |
|------|-------------|
| `--yes`, `-y` | Skip all confirmation prompts. All required parameters must be provided. |
| `--dry-run` | Show what would be done without actually executing. |
| `--help`, `-h` | Show help. |

---

## Database Configuration

Used by applications that require PostgreSQL (n8n, listmonk, keila, umami, nocodb, typebot) or MySQL (wordpress, cap).

### Flags

| Flag | Description | Default |
|------|-------------|---------|
| `--db-source=TYPE` | `bundled` (Docker container) or `custom` | prompt |
| `--db-host=HOST` | Database host | prompt |
| `--db-port=PORT` | Database port | `5432` |
| `--db-name=NAME` | Database name | prompt |
| `--db-schema=SCHEMA` | PostgreSQL schema | `public` |
| `--db-user=USER` | Database user | prompt |
| `--db-pass=PASS` | Database password | prompt |

### --db-source=bundled

Runs a PostgreSQL/MySQL container alongside the application. Credentials are generated automatically.

```bash
./local/deploy.sh nocodb --ssh=vps --db-source=bundled --domain-type=caddy --domain=nocodb.example.com --yes
```

### --db-source=custom

Manual database configuration with your own credentials.

```bash
./local/deploy.sh n8n --ssh=vps \
  --db-source=custom \
  --db-host=psql.example.com \
  --db-port=5432 \
  --db-name=n8n_db \
  --db-user=n8n_user \
  --db-pass=secretpassword \
  --domain-type=cloudflare \
  --domain=n8n.example.com \
  --yes
```

---

## Domain Configuration

### Flags

| Flag | Description | Default |
|------|-------------|---------|
| `--domain=DOMAIN` | Application domain | prompt |
| `--domain-type=TYPE` | `cloudflare`, `caddy`, `local`, or `cytrus` (Mikrus) | prompt |

### --domain-type=cloudflare

Own domain managed via Cloudflare. DNS record added through Cloudflare API, Caddy serves as reverse proxy with auto-SSL on the server.

```bash
./local/deploy.sh uptime-kuma --ssh=vps --domain-type=cloudflare --domain=status.example.com --yes
```

### --domain-type=caddy

Direct domain with Caddy reverse proxy and automatic Let's Encrypt SSL. DNS must point directly to your server IP. Caddy is installed automatically when missing; the deploy exits with an error if the domain cannot be configured.

```bash
./local/deploy.sh n8n --ssh=vps \
  --domain-type=caddy \
  --domain=n8n.example.com \
  --yes
```

### --domain-type=local

No domain. Access via SSH tunnel only.

```bash
./local/deploy.sh dockge --ssh=vps --domain-type=local --yes
# Access: ssh -L 5001:localhost:5001 vps  then open http://localhost:5001
```

---

## Operating Modes

### Interactive Mode (default)

The script prompts for missing values.

```bash
./local/deploy.sh n8n --ssh=vps
# > Choose database source [bundled/custom]: _
# > Enter domain: _
```

### --yes Mode (automated)

Requires all values upfront. Missing values result in an error.

```bash
# OK - all values provided
./local/deploy.sh uptime-kuma --ssh=vps --domain-type=local --yes

# ERROR - missing required values
./local/deploy.sh n8n --ssh=vps --yes
# > Error: --db-source is required in --yes mode
```

### --dry-run Mode

Shows what would be done without executing. The variables passed to the installer are listed by name; only `DEPLOY_SSH_ALIAS`, `DOMAIN` and `PORT` are shown with their values.

```bash
./local/deploy.sh n8n --ssh=vps --dry-run
# [dry-run] Simulating execution:
#   scp apps/n8n/install.sh vps:/tmp/sp-deploy-123.sh
#   ssh -t vps "export DEPLOY_SSH_ALIAS='vps' DOMAIN='n8n.example.com' DB_SOURCE DB_HOST DB_PORT DB_NAME DB_SCHEMA DB_USER DB_PASS DOMAIN_TYPE; bash '/tmp/sp-deploy-123.sh'"
```

---

## Config File

Default values can be saved in `~/.config/stackpilot/defaults.sh`:

```bash
# ~/.config/stackpilot/defaults.sh

export DEFAULT_SSH="vps"
export DEFAULT_DB_PORT="5432"
export DEFAULT_DB_SCHEMA="public"
export DEFAULT_DOMAIN_TYPE="cloudflare"
```

Available variables:

| Variable | Description |
|----------|-------------|
| `DEFAULT_SSH` | Default SSH alias |
| `DEFAULT_DB_PORT` | Default database port |
| `DEFAULT_DB_SCHEMA` | Default PostgreSQL schema |
| `DEFAULT_DOMAIN_TYPE` | Default domain type |

---

## Per-Application Environment Variables

Each application accepts environment variables. deploy.sh automatically passes them to the installer.

### Database Applications (PostgreSQL)

**n8n, listmonk, keila, umami, nocodb, typebot**

```bash
DB_HOST=...     # Database host
DB_PORT=...     # Port (default 5432)
DB_NAME=...     # Database name
DB_USER=...     # User
DB_PASS=...     # Password
DB_SCHEMA=...   # Schema (default public)
DOMAIN=...      # Optional domain
```

### Redis

```bash
REDIS_PASS=...  # Password (auto-generated if empty)
```

### Vaultwarden

```bash
ADMIN_TOKEN=... # Admin token (auto-generated if empty)
DOMAIN=...      # Optional domain
```

### Cap (Loom alternative)

Requires MySQL + S3.

```bash
# Option 1: External MySQL
DB_HOST=mysql.example.com
DB_PORT=3306
DB_NAME=cap
DB_USER=capuser
DB_PASS=secret

# Option 2: Local MySQL
MYSQL_ROOT_PASS=rootsecret

# Option 1: External S3
S3_ENDPOINT=https://xxx.r2.cloudflarestorage.com
S3_PUBLIC_URL=https://cdn.example.com
S3_REGION=auto
S3_BUCKET=cap-videos
S3_ACCESS_KEY=xxx
S3_SECRET_KEY=yyy

# Option 2: Local MinIO
USE_LOCAL_MINIO=true

# Required
DOMAIN=cap.example.com
```

### Sellf

Sellf defaults to **Bun + PM2** (lightweight, ~50MB RAM). A Docker runtime mode is also available for isolated container deployments.

```bash
# Interactive setup (recommended)
./local/deploy.sh sellf --ssh=vps

# With Cloudflare domain
./local/deploy.sh sellf --ssh=vps --domain-type=cloudflare --domain=shop.example.com

# With local self-hosted Supabase (deploy supabase first)
./local/deploy.sh supabase --ssh=vps --domain-type=local --yes
./local/deploy.sh sellf --ssh=vps --supabase=local --domain-type=cloudflare --domain=shop.example.com --yes

# Docker runtime mode (isolated container, ~200MB RAM)
./local/deploy.sh sellf --ssh=vps --supabase=local --runtime=docker --domain-type=cloudflare --domain=shop.example.com --yes
```

**Runtime flag:**

| Flag | Description |
|------|-------------|
| `--runtime=pm2` | Default. Bun + PM2, ~50MB RAM. |
| `--runtime=docker` | Docker container built from release artifact. Uses `network_mode: host` so it can reach local Supabase. |

Optional environment variables (to skip interactive prompts):

```bash
# Supabase (from dashboard > Settings > API)
SUPABASE_URL=https://xxx.supabase.co
SUPABASE_ANON_KEY=eyJ...
SUPABASE_SERVICE_KEY=eyJ...

# Stripe (from dashboard.stripe.com/apikeys)
STRIPE_PK=pk_live_...
STRIPE_SK=sk_live_...
STRIPE_WEBHOOK_SECRET=whsec_...  # optional, added after installation

# Domain
DOMAIN=shop.example.com
```

**Requirements:** VPS with 1GB+ RAM, Supabase account (free tier or self-hosted), Stripe account (optional)

### FileBrowser

```bash
DOMAIN=...         # Optional admin panel domain
DOMAIN_PUBLIC=...  # Optional public hosting domain
PORT=...           # FileBrowser port (default 8095)
PORT_PUBLIC=...    # Static hosting port (default 8096)
```

Installation examples:

```bash
# Cloudflare - full setup (admin + public)
DOMAIN_PUBLIC=static.example.com ./local/deploy.sh filebrowser \
  --ssh=vps --domain-type=cloudflare --domain=files.example.com --yes

# Admin only (no public hosting)
./local/deploy.sh filebrowser --ssh=vps --domain-type=caddy --domain=files.example.com --yes

# Add public hosting later
./local/add-static-hosting.sh static.example.com vps
```

### Static hosting discovery files

`./local/add-static-hosting.sh DOMAIN [SSH_ALIAS] [LOCAL_DIR] [REMOTE_DIR] [--agent-ready[=commercial|nonprofit|personal]]`

The bare flag selects commercial. See [profile and redeploy behavior](../apps/static-hosting/README.md#agent-ready).

### Typebot

```bash
# Database
DB_HOST=...
DB_PORT=...
DB_NAME=...
DB_USER=...
DB_PASS=...

# Domain (auto-generates builder.DOMAIN and DOMAIN)
DOMAIN=typebot.example.com
```

### Simple Applications (DOMAIN only)

**uptime-kuma, ntfy, dockge, stirling-pdf, linkstack, cookie-hub, littlelink**

`cookie-hub` is deprecated, use [`setup-trackstack.sh`](#setup-trackstacksh).

```bash
DOMAIN=...  # Optional domain
```

---

## Examples

### Full CI/CD Automation

```bash
#!/bin/bash
# deploy-production.sh

./local/deploy.sh n8n \
  --ssh=production \
  --db-source=custom \
  --db-host=psql.production.internal \
  --db-port=5432 \
  --db-name=n8n_prod \
  --db-user=n8n \
  --db-pass="$N8N_DB_PASSWORD" \
  --domain-type=cloudflare \
  --domain=n8n.company.com \
  --yes
```

### Quick Deploy with Caddy

```bash
./local/deploy.sh uptime-kuma --ssh=vps --domain-type=caddy --domain=status.example.com --yes
```

### Deploy Without a Domain (SSH Tunnel)

```bash
./local/deploy.sh dockge --ssh=vps --domain-type=local --yes
# Access: ssh -L 5001:localhost:5001 vps
```

### Dry Run Before Production

```bash
./local/deploy.sh n8n \
  --ssh=production \
  --db-source=custom \
  --db-host=psql.example.com \
  --domain-type=cloudflare \
  --domain=n8n.company.com \
  --dry-run
```

### Deploy with Config File

```bash
# ~/.config/stackpilot/defaults.sh
export DEFAULT_SSH="vps"
export DEFAULT_DOMAIN_TYPE="cloudflare"

# Now just:
./local/deploy.sh uptime-kuma --domain=status.example.com --yes
```

---

## Platform Compatibility

StackPilot works on:

| System | Status | Notes |
|--------|--------|-------|
| macOS | Supported | Full support |
| Linux (Ubuntu, Debian, etc.) | Supported | Full support |
| Windows + WSL2 | Supported | Recommended for Windows |
| Windows + Git Bash | Partial | See below |

### Windows + Git Bash

Git Bash with the default MinTTY terminal has issues with interactive SSH sessions. The script automatically detects this environment and shows a warning.

**Solutions:**

1. **Windows Terminal (recommended)** - run Git Bash inside Windows Terminal
2. **winpty** - prefix for commands:
   ```bash
   winpty ./local/deploy.sh n8n --ssh=vps
   ```
3. **Automated mode** - use `--yes` to skip interactive prompts:
   ```bash
   ./local/deploy.sh uptime-kuma --ssh=vps --domain-type=local --yes
   ```
4. **WSL2 (best option)** - install Ubuntu from the Microsoft Store

**The `--yes` mode works without issues** on Git Bash since it requires no interactive prompts.

---

## Static Site Deployment

Three sibling scripts share the same framework auto-detection (Astro, Next.js static export, Hugo, Eleventy, SvelteKit static, Gatsby, Docusaurus, VitePress, MkDocs) and differ only in deploy target.

### `deploy-static.sh` — to your VPS (Caddy + auto-SSL)

```bash
./local/deploy-static.sh DOMAIN [SSH_ALIAS] [PROJECT_DIR]

# Examples:
cd my-astro-site
./local/deploy-static.sh my-site.com vps
./local/deploy-static.sh my-site.com mikrus ./my-astro-site
```

Detects framework, builds, delegates to `add-static-hosting.sh` for upload + Caddy + SSL. See [GUIDE.md → Static Site Hosting](../GUIDE.md#static-site-deployment-deploy-static-sites-astro-nextjs-hugo--in-one-command).

### `deploy-static-cf.sh` — to Cloudflare Pages (zero cost, global CDN)

```bash
./local/deploy-static-cf.sh DOMAIN [PROJECT_NAME] [PROJECT_DIR]

# Examples:
cd my-astro-site
./local/deploy-static-cf.sh my-site.com
./local/deploy-static-cf.sh blog.my-site.com my-blog ./blog-source
./local/deploy-static-cf.sh my-slug.pages.dev    # default-host only, no custom domain
```

| Argument       | Required | Default                                              |
| -------------- | -------- | ---------------------------------------------------- |
| `DOMAIN`       | yes      | —                                                    |
| `PROJECT_NAME` | no       | Derived from `DOMAIN` (`.` → `-`, lowercase, ≤58 ch) |
| `PROJECT_DIR`  | no       | `.` (current directory)                              |

**Credentials** (env vars first, fallback to `~/.config/cloudflare/config`):

- `CLOUDFLARE_API_TOKEN` — needs `Account → Cloudflare Pages → Edit` (and optionally `Zone → DNS → Edit` for auto-CNAME on custom domains)
- `CLOUDFLARE_ACCOUNT_ID` — 32 hex chars from CF dashboard sidebar

Missing credentials → the script prints step-by-step setup instructions and exits before any build runs.

Custom domain attach is idempotent; if the token has `Zone:DNS:Edit` and the domain lives in a CF zone on the same account, the CNAME is auto-created. Full reference: [`docs/cloudflare-pages-deploy.md`](./cloudflare-pages-deploy.md).

### `setup-cloudflare-pages.sh` — first-time credentials wizard

```bash
./local/setup-cloudflare-pages.sh
```

Interactive flow: opens the CF token-creation page with the right scope template preselected, validates the token against `/user/tokens/verify`, auto-fetches the Account ID when possible, probes `Pages:Edit`, then offers three save locations (shell rc, `~/.config/cloudflare/config`, or print-only).

Re-running on existing working credentials is a no-op.

---

## Troubleshooting

### "Error: --db-source is required in --yes mode"

In `--yes` mode, all required values must be provided. Add the missing flag or remove `--yes` for interactive mode.

### Bundled DB issues

If the bundled PostgreSQL container fails to start, check logs with `docker compose logs db` inside the app's stack directory. Common causes: port conflict, insufficient disk space.

### Domain not working immediately

After configuring a domain, it may take up to 60 seconds before it starts responding. The script automatically waits for propagation.

### SSH connection refused

Check that the SSH alias is correctly configured in `~/.ssh/config`:

```
Host vps
    HostName 203.0.113.10
    User root
    Port 22
```

### Cloudflare optimization

`./local/setup-cloudflare-optimize.sh shop.example.com --app=nextjs` changes cache rules for this hostname only.
Add `--zone-settings` to apply SSL Full (which can downgrade Full Strict), Brotli, Always HTTPS, minimum TLS 1.2, Early Hints, HTTP/2 and HTTP/3 across **all hostnames** in the zone.
The script prints each previous value before writing and skips settings it cannot read.
