# StackPilot

**The AI-native self-hosting toolkit. Deploy 40+ production-optimized apps plus static sites (Astro, Next.js, Hugo, Eleventy, …) to any VPS — or to Cloudflare Pages — with a single command.**

![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
![Apps: 40+](https://img.shields.io/badge/Apps-40%2B-blue)
![Any VPS](https://img.shields.io/badge/Platform-Any%20VPS-orange)
[![GitHub Stars](https://img.shields.io/github/stars/jurczykpawel/stackpilot?style=social)](https://github.com/jurczykpawel/stackpilot)

[Docs](docs/) | [Issues](https://github.com/jurczykpawel/stackpilot/issues)

---

Replace $300+/month in SaaS subscriptions with a $5/month server. StackPilot is a Bash + SSH + Docker toolkit: one command per app.

```bash
git clone https://github.com/jurczykpawel/stackpilot.git
cd stackpilot
./local/deploy.sh n8n    # n8n is now running on your server
```

---

## Why StackPilot?

- **One command, production-ready**: Each app is deployed with a single `deploy.sh` call. Memory limits, log rotation, health checks, security headers, and database provisioning are handled automatically.
- **Zero platform overhead**: No web dashboard to maintain, no background services eating RAM. Just Bash scripts, SSH, and Docker. Your server resources go to your apps, not the platform.
- **Database flexibility**: Bundled containers (auto-provisioned, zero config) or external databases. WordPress also supports SQLite. Your choice, per app.
- **40+ curated apps**: Not a marketplace of untested community templates. Every app config is tuned and tested for small VPS environments (512MB--2GB RAM).

---

## Who Is This For?

**Solopreneurs, freelancers, and small teams** who:

- Pay for Zapier, Mailchimp, Airtable, Typeform and watch bills grow with every contact
- Want data on **their own server** — not in someone else's cloud
- Prefer a one-time setup investment over endless monthly subscriptions
- Need **leverage** — automation that runs 24/7 without per-execution fees

---

## Table of Contents

- [Why StackPilot?](#why-stackpilot)
- [Who Is This For?](#who-is-this-for)
- [Apps](#apps)
- [How It Works Together](#how-it-works-together)
- [Quick Start](#quick-start)
- [Deployment Modes](#deployment-modes)
- [Domain and HTTPS Setup](#domain-and-https-setup)
- [Savings Calculator](#savings-calculator)
- [Server Requirements](#server-requirements)
- [How It Compares](#how-it-compares)
- [Diagnostics](#diagnostics)
- [FAQ](#faq)
- [Roadmap](#roadmap)
- [Contributing](#contributing)
- [Support](#support)
- [Repository Structure](#repository-structure)
- [Tech Stack](#tech-stack)
- [Star History](#star-history)
- [Acknowledgments](#acknowledgments)
- [Author](#author)
- [License](#license)

---

## Apps

### Automation and Operations

| App | Replaces | Description |
| :--- | :--- | :--- |
| [n8n](apps/n8n/) | Zapier / Make | Workflow automation. Connect CRM, email, payments, APIs. |
| [Uptime Kuma](apps/uptime-kuma/) | UptimeRobot | Uptime monitoring with push/email/Slack alerts. |
| [Dockge](apps/dockge/) | Portainer | Manage Docker Compose stacks via a web UI. |
| [ntfy](apps/ntfy/) | Pushover | Self-hosted push notification server. |
| [Redis](apps/redis/) | - | In-memory cache. Speeds up n8n, WordPress, and others. |
| [Watchtower](apps/watchtower/) | - | Monitor Docker containers for image updates. Alerts or auto-updates on new releases. |

### Communication and Marketing

| App | Replaces | Description |
| :--- | :--- | :--- |
| [Listmonk](apps/listmonk/) | Mailchimp | High-performance newsletter and mailing list manager. |
| [Mailstack](apps/mailstack/) | Web3Forms | Forms and transactional email with an encrypted delivery log; Pro panel and webhooks, on Cloudflare Workers or your server (`--plan=`). |
| [Plunk](apps/plunk/) | SendGrid / Resend | Transactional and marketing email on AWS SES; bundled PostgreSQL, Redis and storage. |
| [MailCheap](apps/mailcheap/) | Mailchimp / beehiiv | Newsletter platform with API/MCP; locally built image and bundled MongoDB. |
| [Notifuse](apps/notifuse/) | Mailchimp / Brevo | Email marketing and transactional email with bundled PostgreSQL. |
| [Keila](apps/keila/) | Mailchimp / Brevo | Email marketing platform. Campaigns, newsletters, subscriber management. |
| [Typebot](apps/typebot/) | Typeform | Conversational forms and chatbots. Lead capture, surveys. |
| [Postiz](apps/postiz/) | Buffer / Hootsuite | Schedule posts to X, LinkedIn, Instagram, Facebook, TikTok. |
| [PostStack](apps/poststack/) | Buffer / Hootsuite / ManyChat | Multi-channel social media management: publishing, scheduling, inbox auto-replies, and CRM (Facebook, Instagram, YouTube, Telegram, Gmail). |
| [Cap](apps/cap/) | Loom | Screen recording and video sharing. |
| [Cookie Hub](apps/cookie-hub/) | Cookiebot | Deprecated: use [TrackStack](https://github.com/jurczykpawel/trackstack) (`./local/setup-trackstack.sh`). Centralized GDPR consent server for all your sites. |
| [Social Media Generator](apps/social-media-generator/) | Canva (basic) | Generate brand-consistent social media graphics from HTML templates. |

### Web and Content

| App | Replaces | Description |
| :--- | :--- | :--- |
| [WordPress](apps/wordpress/) | WordPress.com | Performance Edition: Nginx + PHP-FPM + Redis Object Cache. |
| [Sellf](apps/sellf/) | Gumroad | Digital product storefront. Zero fees, zero commissions. |
| [FileBrowser](apps/filebrowser/) | Dropbox / Tiiny.host | Private file manager with web UI + static hosting. |
| [LinkStack](apps/linkstack/) | Linktree | Link-in-bio page with admin panel. |
| [LittleLink](apps/littlelink/) | Linktree | Ultra-lightweight link-in-bio page (pure HTML). |
| [Umami](apps/umami/) | Google Analytics | Privacy-focused web analytics. No cookies, GDPR-compliant. |
| [AFFiNE](apps/affine/) | Notion / Miro | Knowledge base with docs, whiteboards, and databases. Open-source. |
| [Immich](apps/immich/) | Google Photos | Self-hosted photo and video library. Face recognition, CLIP search, mobile backup. |

### Security and Storage

| App | Replaces | Description |
| :--- | :--- | :--- |
| [Vaultwarden](apps/vaultwarden/) | 1Password / Bitwarden | Password manager for individuals and teams. |
| [MinIO](apps/minio/) | AWS S3 | S3-compatible object storage. |

### Developer Tools

| App | Replaces | Description |
| :--- | :--- | :--- |
| [Stirling PDF](apps/stirling-pdf/) | Adobe Acrobat | Edit, merge, sign PDFs in the browser. |
| [Gotenberg](apps/gotenberg/) | - | Document conversion API (HTML/DOCX/ODT to PDF). ~150MB RAM. |
| [ConvertX](apps/convertx/) | CloudConvert | Convert 800+ file formats in the browser. |
| [captions-cli](apps/captions-cli/) | Submagic / CapCut Pro | Burn karaoke captions onto videos via SSH. Local Whisper + ffmpeg. ~870 MB image (slim). |
| [NocoDB](apps/nocodb/) | Airtable | Spreadsheet-style database. CRM, projects, orders. |
| [Supabase](apps/supabase/) | Firebase / Neon | Self-hosted PostgreSQL + Auth + Storage + Realtime + Studio. |
| [MCP Docker](apps/mcp-docker/) | - | Let AI assistants manage Docker containers on your server. |
| [sGTM](apps/sgtm/) | - | Server-side Google Tag Manager. 1st-party analytics, reliable tracking without ad blockers. |
| [KSeF Gateway](apps/ksef-gateway/) | - | REST API for Poland's national e-invoicing system (KSeF): send and receive invoices, PDFs with a verification QR code. |
| [Countdown Timer](apps/countdown-timer/) | - | Animated countdown GIF generator for emails and landing pages. (PHP, no Docker) |
| [Coolify](apps/coolify/) | Heroku / Vercel / Netlify | Self-hostable PaaS — deploy apps, databases, and services from Git. Requires 4GB+ RAM, 8GB recommended (takes over ports 80/443). |

### AI and Data

| App | Replaces | Description |
| :--- | :--- | :--- |
| [PicoClaw](apps/picoclaw/) | OpenClaw | Ultra-lightweight AI assistant (Telegram/Discord/Slack). ~10MB image, 64MB RAM. Security-hardened. |
| [Crawl4AI](apps/crawl4ai/) | Firecrawl | Web crawler that turns sites into clean Markdown for LLMs and RAG pipelines. |

> Every app has its own `README.md` with detailed docs, requirements, and configuration options.

---

## How It Works Together

These apps are not isolated islands. Together they form a **business operating system**.

**Example: automated e-book sales funnel**

```
Customer --> Typebot (chatbot) --> Sellf (Stripe payment)
                                        |
                                  n8n (webhook)
                                 /    |    \     \
                            NocoDB  Email  Invoice  Listmonk
                            (CRM)  (ebook)  (API)  (newsletter)
                                        |
                                  Umami (conversion)
```

1. **Typebot** -- the customer chats with a bot that qualifies their needs
2. **Sellf** -- the bot directs them to checkout for the e-book
3. **n8n** -- detects the payment and automatically: adds the customer to CRM (**NocoDB**), sends the e-book via email, generates an invoice, subscribes them to a newsletter (**Listmonk**)
4. **Umami** -- tracks the conversion

Everything on your server. Zero per-execution fees. Zero limits.

---

## Quick Start

### Prerequisites

- A VPS with 1GB+ RAM (Hetzner, DigitalOcean, Vultr, Linode, OVH, or any provider)
- A domain name (optional but recommended)
- A terminal with SSH access

### 1. Set up SSH

```bash
# Linux / macOS
bash <(curl -s https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/local/setup-ssh.sh)

# Windows (PowerShell)
iwr -useb https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/local/setup-ssh.ps1 | iex
```

The script generates an SSH key, configures `~/.ssh/config` with the alias `vps`, and copies the key to your server.

> **Windows users without Git Bash / WSL?** PowerShell has native `ssh` and `scp`, but the `./local/*.sh` scripts are bash. After step 1 above, **skip step 2** and use the server-side flow instead — see [Windows / no bash locally](#windows--no-bash-locally) below.

### 2. Clone the toolkit

```bash
git clone https://github.com/jurczykpawel/stackpilot.git
cd stackpilot
```

### 3. Install foundations and deploy

```bash
./local/deploy.sh system/docker-setup.sh    # Docker + log optimization
./local/deploy.sh system/caddy-install.sh   # Reverse proxy with auto-SSL
./local/deploy.sh n8n                       # Your first app
```

`deploy.sh` handles everything: checks server resources, prompts for domain and database configuration, deploys the app, and verifies it is running.

### One-line install (any app)

If you are already SSHed into a fresh server and just want a single app, skip the git clone:

```bash
curl -fsSL https://stackpilot.techskills.academy/n8n | bash
```

Replace `n8n` with any [supported app](https://stackpilot.techskills.academy). The script bootstraps StackPilot to `/opt/stackpilot` (if not already there) and runs `deploy.sh` for that app. Pass flags through after `--`:

```bash
curl -fsSL https://stackpilot.techskills.academy/n8n | bash -s -- --domain-type=cloudflare --domain=n8n.example.com --yes
```

### Windows / no bash locally

If you only have PowerShell (no WSL, no Git Bash), the local `./local/*.sh` scripts won't run on your machine. Use the dual-mode flow: SSH into the server first, then run StackPilot directly on it.

```powershell
# In PowerShell — connect to your server
ssh vps
```

```bash
# On the server (one-time bootstrap — clones StackPilot into /opt/stackpilot and adds to PATH)
curl -fsSL https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/system/bootstrap.sh | bash

# Reload shell so the commands are on PATH, then deploy as usual
exec $SHELL
deploy.sh system/docker-setup.sh
deploy.sh system/caddy-install.sh
deploy.sh n8n --domain-type=cloudflare --domain=n8n.example.com --db-source=bundled
```

For commands that take a local directory (e.g. `add-static-hosting.sh ./my-site`), upload the directory first with `scp` (built into PowerShell):

```powershell
scp -r .\my-site\ vps:/tmp/my-site/
ssh vps
```

```bash
add-static-hosting.sh lm.example.com /tmp/my-site /var/www/lm.example.com
```

To update StackPilot later, re-run the bootstrap one-liner.

### 4. Set up backups

```bash
./local/setup-backup.sh     # Encrypted restic backup: files, Docker volumes, databases (R2, B2, S3, SFTP)
```

---

### Consent banner and server-side measurement (TrackStack)

One command publishes a [TrackStack](https://github.com/jurczykpawel/trackstack) instance (consent banner and Tag Manager containers), installs its measurement server with HTTPS and checks that everything answers:

```bash
./local/setup-trackstack.sh --instance=./trackstack --ssh=vps --domain-type=caddy
```

Needs Node.js 26+, git, a filled instance directory and the TrackStack keys in environment variables. With `hosting.type: "server"` the banner runs on your VPS. Add `"consentLog": {}` to `instance.json` to record choices. See [apps/sgtm](apps/sgtm/README.md#with-trackstack).

## Deployment Modes

### CLI Mode

Run `deploy.sh` from your local machine. It connects to your server over SSH, handles domain configuration, database provisioning, and health checks.

```bash
./local/deploy.sh <app> [options]

# Options:
#   --ssh=ALIAS           SSH alias (default: vps)
#   --domain-type=TYPE    cloudflare | caddy | local | cytrus (Mikrus)
#   --domain=DOMAIN       Your domain (e.g. n8n.example.com)
#   --db-source=SOURCE    bundled | custom
#   --yes, -y             Skip all confirmation prompts

# Examples:
./local/deploy.sh n8n --domain-type=cloudflare --domain=n8n.example.com
./local/deploy.sh uptime-kuma --domain-type=local --yes
./local/deploy.sh wordpress --domain-type=caddy --domain=blog.example.com
```

---

## Domain and HTTPS Setup

Three options, depending on your needs:

| Method | Setup | SSL | Best for |
| :--- | :--- | :--- | :--- |
| **Caddy auto-HTTPS** | Automatic | Let's Encrypt | Most users. Zero config HTTPS. |
| **Cloudflare DNS** | One-time setup | Cloudflare + Let's Encrypt | Custom domains, CDN, DDoS protection. |
| **SSH tunnel** | None | N/A | Local development, testing. |

### Caddy (recommended)

Caddy automatically provisions Let's Encrypt certificates for every domain you expose. Deploying with `--domain-type=caddy` installs it when the server does not have it yet; if Caddy cannot be installed or cannot serve the domain, the deploy exits with an error. An existing Caddyfile is kept: StackPilot only adds `import /etc/caddy/conf.d/*.caddy` to it.

```bash
./local/deploy.sh n8n --domain-type=caddy --domain=n8n.example.com
ssh vps 'sp-expose n8n.example.com 5678'      # Or expose a running service yourself
```

### Cloudflare

For custom domains with Cloudflare DNS management:

```bash
./local/setup-cloudflare.sh                   # One-time API token setup
./local/dns-add.sh n8n.example.com            # Add DNS record
ssh vps 'sp-expose n8n.example.com 5678'      # Expose with HTTPS
```

Details: [docs/cloudflare-domain-setup.md](docs/cloudflare-domain-setup.md)

### SSH tunnel (no domain needed)

Access any app locally without a public domain:

```bash
ssh -L 5678:localhost:5678 vps
# Open http://localhost:5678 in your browser
```

Details: [docs/ssh-tunnels.md](docs/ssh-tunnels.md)

---

## Savings Calculator

### Self-hosted vs. SaaS

| Tool | Replaces | SaaS price/month | Self-hosted |
| :--- | :--- | :--- | :--- |
| n8n | Zapier Pro | $29--99 | $0 |
| Listmonk | Mailchimp (5k contacts) | $50+ | $0 |
| Typebot | Typeform Pro | $50+ | $0 |
| NocoDB | Airtable Pro | $20+ | $0 |
| Sellf | Gumroad (10% commission) | $$$ | $0 |
| Uptime Kuma | UptimeRobot Pro | $7+ | $0 |
| Vaultwarden | 1Password Teams | $8/user | $0 |
| Postiz | Buffer Pro | $15+ | $0 |
| WordPress | WordPress.com Business | $25+ | $0 |
| Stirling PDF | Adobe Acrobat Pro | $15+ | $0 |
| Cap | Loom Business | $15+ | $0 |
| FileBrowser | Tiiny.host Pro | $6+ | $0 |
| ConvertX | CloudConvert | $9+ | $0 |
| Umami | Plausible | $9+ | $0 |
| Crawl4AI | ScrapingBee | $49+ | $0 |
| **Total SaaS** | | **~$300+/month** | |

### Example: solopreneur selling courses

**SaaS stack:** Zapier + Mailchimp + Typeform + UptimeRobot + hosting = **~$150/month (~$1,800/year)**

**StackPilot:** Any VPS with 2GB RAM (~$5/month) + domain (~$10/year) = **~$70/year**

**Savings: ~$1,730/year (96%)**

---

## Server Requirements

| Stack | RAM |
| :--- | :--- |
| Base (Caddy + Dockge) | ~100MB |
| + n8n | ~500MB |
| + Listmonk + Uptime Kuma | ~800MB |
| + Typebot + Sellf | ~1.5GB |
| Full stack (10+ tools) | ~1.8GB |
| Coolify (PaaS, 280+ apps) | ~500--800MB (platform only) |

> Stirling PDF and Crawl4AI require 2GB+ RAM. Lightweight alternative for PDF conversion: Gotenberg (~150MB).

---

## How It Compares

| | StackPilot | Coolify | Dokku | Kamal |
| :--- | :--- | :--- | :--- | :--- |
| **Approach** | Bash + SSH + Docker | Full PaaS platform | Git-push PaaS | Docker/SSH deploy tool |
| **GitHub stars** | New | ~50k | ~32k | ~14k |
| **Min. RAM** | 512MB | 2GB+ | 1GB+ | 512MB |
| **Pre-built apps** | 36 production-optimized + static site hosting | 280+ (community) | Via plugins | None (bring your own) |
| **Complexity** | Single deploy command | Web dashboard | CLI + buildpacks | YAML config files |
| **Dependencies** | Bash, SSH, Docker | Docker, Traefik, PostgreSQL, Redis | Docker, Nginx, buildpacks | Docker, Ruby |
| **Domain/SSL** | Caddy auto-HTTPS or Cloudflare | Traefik + Let's Encrypt | Nginx + Let's Encrypt | Traefik or manual |
| **Best for** | Solopreneurs, small teams | Teams wanting a full PaaS | Heroku-like git workflows | Rails/Docker deployments |

---

## Diagnostics

```bash
# Check if a container is running
ssh vps 'docker ps | grep service-name'

# View logs (last 50 lines)
ssh vps 'cd /opt/stacks/service-name && docker compose logs --tail 50'

# Check if a port responds (200/302 = OK)
ssh vps 'curl -s -o /dev/null -w "%{http_code}" http://localhost:PORT'

# Resource usage across all containers
ssh vps 'docker stats --no-stream'
```

> Access any app without a domain using SSH tunnels: [docs/ssh-tunnels.md](docs/ssh-tunnels.md)

---

## FAQ

**What VPS providers are supported?**
Any provider that gives you a Linux VPS with SSH access: Hetzner, DigitalOcean, Vultr, Linode, OVH, and others. StackPilot only needs Docker and SSH. If you use [Mikrus](https://mikr.us) (a popular Polish VPS), StackPilot auto-detects it and unlocks extra features: free `.byst.re` subdomains and shared databases via API.

**Can I achieve Lighthouse 100/100/100/100 on a budget VPS?**
Yes. Static sites hosted on Mikrus (a $5/month Polish VPS) behind Cloudflare CDN can achieve perfect Lighthouse scores (Performance, Accessibility, Best Practices, SEO — all 100). The key is proper development: defer non-critical resources (fonts, analytics) after `window.load`, avoid CPU-intensive CSS like SVG `feTurbulence`, inline small assets as base64 to eliminate LCP from external network requests, and use `font-display: optional` to prevent font-swap LCP spikes.

**How much RAM do I need?**
512MB handles Caddy + 1 lightweight app. n8n needs about 1GB with an external database and about 1.5GB with the bundled one, so a 1GB server fits n8n with an external database and little else. 2GB runs n8n with its bundled database plus a few lightweight apps, or a stack of 10+ lightweight apps without n8n. Coolify requires 4GB+ (8GB recommended).

**How do databases work?**
Apps that need PostgreSQL or MySQL can use a bundled database container (auto-provisioned, zero config) or connect to an external database you provide. WordPress also supports SQLite for simple sites.

**Is this secure?**
Apps run in isolated Docker containers. With `cloudflare` or `caddy` domains, public traffic goes through Caddy over HTTPS, and application ports are bound to `127.0.0.1` by default. Exceptions: Cytrus domains on Mikrus (the app listens on all interfaces because Cytrus connects to the port directly), the Supabase PostgreSQL pooler (ports 5432 and 6543), and Sellf, WordPress and Coolify, which manage their own listeners. Encrypted off-site backups are supported out of the box.

**How do I update an app?**
Run `deploy.sh <app> --update` (from your computer: `./local/deploy.sh <app> --ssh=ALIAS --update`). It pulls the latest image and restarts the app with its existing configuration. Running `deploy.sh <app>` again re-runs the installer: it writes the configuration anew but keeps the passwords and keys of the existing installation, and data in Docker volumes is preserved. Changes that need action on existing installations are listed in [CHANGELOG.md](CHANGELOG.md).

**Can I deploy custom Docker apps?**
Yes. Add your own `apps/<name>/install.sh` installer (see GUIDE.md) -- you are not limited to the built-in apps.

**How is this different from Coolify?**
Coolify is a full PaaS platform (like a self-hosted Heroku) with a web dashboard, built-in Traefik, and its own PostgreSQL/Redis. It is powerful but heavyweight. StackPilot is minimal: Bash scripts + SSH + Docker. No platform overhead, no web UI to maintain. Note: Coolify itself can be deployed *via* StackPilot on servers with 4GB+ RAM (8GB recommended).

---

## Roadmap

### Completed

- [x] 40+ production-optimized app deployments
- [x] CLI deploy with interactive prompts
- [x] Caddy auto-HTTPS and Cloudflare DNS integration
- [x] Bundled database provisioning (PostgreSQL, MySQL, SQLite)
- [x] Encrypted restic backups of files, Docker volumes and databases (Cloudflare R2, Backblaze B2, S3, SFTP)
- [x] WordPress multi-instance support with shared Redis
- [x] Windows support (PowerShell SSH setup)

- [x] Multi-language support (English + Polish, 1,300+ translated messages)
- [x] Provider plugin system (Mikrus auto-detected, extensible)
- [x] Comprehensive test suite (unit, static, E2E)
- [x] CI pipeline (GitHub Actions)
- [x] Optional [agent discovery files](apps/static-hosting/README.md#agent-ready) with `add-static-hosting.sh --agent-ready`
- [x] Static and PHP hosting support (`add-static-hosting.sh`, `add-php-hosting.sh`)
- [x] One-command static deploy to Cloudflare Pages (`deploy-static-cf.sh`, see [docs](docs/cloudflare-pages-deploy.md))
- [x] Path-level HTTP redirects (`add-redirect.sh`, `remove-redirect.sh`) with per-domain `conf.d/` layout

### Planned

- [ ] Web dashboard for server overview
- [ ] One-click app updates with rollback
- [ ] Multi-server management
- [ ] App marketplace with community contributions
- [ ] Monitoring dashboard (resource usage, alerts)

---

## Contributing

Contributions are welcome. Whether it is a bug report, feature request, new app template, or documentation improvement -- all contributions help.

See [CONTRIBUTING.md](CONTRIBUTING.md) for development workflow, commit conventions, and how to submit a pull request.

---

## Support

If you run into issues or have questions:

- **Bug reports and feature requests**: [GitHub Issues](https://github.com/jurczykpawel/stackpilot/issues)
- **Discussions**: [GitHub Discussions](https://github.com/jurczykpawel/stackpilot/discussions)
- **Security**: Found a vulnerability? Do not open a public issue. Use [GitHub Security Advisories](https://github.com/jurczykpawel/stackpilot/security/advisories/new).

---

## Multi-Language Support

StackPilot supports multiple languages for all user-facing messages. English is the default; Polish is fully supported.

```bash
# Use Polish messages
export TOOLBOX_LANG=pl
./local/deploy.sh n8n

# Or set it permanently in config
echo "TOOLBOX_LANG=pl" >> ~/.config/stackpilot/config
```

All 1,300+ messages are translated. To add a new locale, create `locale/xx.sh` following the pattern in `locale/en.sh`. See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

---

## Provider Support

StackPilot works with any VPS provider out of the box. For [Mikrus](https://mikr.us) (a popular Polish VPS), additional features are available automatically:

| Feature | Generic VPS | Mikrus VPS |
| :--- | :--- | :--- |
| App deployment | Yes | Yes |
| Cloudflare/Caddy domains | Yes | Yes |
| Bundled/custom databases | Yes | Yes |
| Free `.byst.re` subdomains | - | Yes (auto-detected) |
| Shared database via API | - | Yes (auto-detected) |
| Upgrade suggestions | Generic | Mikrus-specific pricing |

Mikrus features are auto-detected (no configuration needed). On non-Mikrus servers, the provider system is invisible.

To add support for a new provider, create a plugin in `lib/providers/your-provider/`. See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

---

## Testing

StackPilot includes a comprehensive test suite:

```bash
# Run all local tests (unit + static validation)
./tests/run.sh

# Run only unit tests
./tests/run.sh unit

# Run only static validation (shellcheck, contract checks, compose syntax)
./tests/run.sh static

# Run E2E integration tests on a real server
./tests/run.sh e2e --ssh=your-vps

# Quick mode: ~3-4 apps per suite, ~10-15 minutes
./tests/run.sh e2e --ssh=your-vps --quick

# Single suite or single app
./tests/run.sh e2e --ssh=your-vps --suite=deploy-no-db
./tests/run.sh e2e --ssh=your-vps --app=ntfy

# Email apps: fresh deployment, HTTP and database persistence across restart
./tests/run.sh e2e --ssh=your-vps --suite=email-apps
# Optional public HTTPS checks through the existing Cloudflare/Caddy flow
./tests/run.sh e2e --ssh=your-vps --suite=email-apps \
  --domain-type=cloudflare --domain-suffix=sp-test.example.com

# One-line installer on clean Debian 12 and Ubuntu 22.04/24.04 (local Docker, privileged containers)
./tests/e2e/oneliner-docker.sh

# --domain-type=caddy on clean Debian 12 (local Docker, privileged containers)
./tests/e2e/caddy-domain-docker.sh

# Run everything
./tests/run.sh all --ssh=your-vps
```

| Suite | What it checks |
| :--- | :--- |
| Unit | CLI parser, i18n, database/domain setup, ports, resources, providers, installer configuration and runner behavior |
| Static | ShellCheck, installer contract, generated Compose syntax and locale coverage |
| E2E (quick/full) | Real-server deployment, health and cleanup across the selected application suites |
| E2E `email-apps` | Fresh deployment, HTTP health and console, optional public HTTPS, database persistence and unchanged credentials across restart |

**E2E suites:**

| Suite | Apps tested | Requirement |
| :--- | :--- | :--- |
| `deploy-no-db` | ntfy, uptime-kuma, filebrowser, minio, gotenberg, linkstack | SSH access |
| `deploy-postgres` | umami, nocodb, listmonk, n8n, typebot, affine, postiz | SSH access |
| `email-apps` | plunk, mailcheap, notifuse; HTTP and DB persistence | Fresh stack names; Plunk SES bootstrap config and prebuilt MailCheap image; optional Cloudflare credentials |
| `deploy-mysql` | wordpress | SSH access |
| `deploy-tcp` | redis, mcp-docker | SSH access |
| `domain-cloudflare` | ntfy, littlelink, cookie-hub | Cloudflare API token |
| `domain-caddy` | ntfy | Public domain + IPv6 |
| `provider-mikrus` | provider detection, shared DB | Mikrus VPS (`/klucz_api`) |
| `cytrus-domain` | ntfy via auto-subdomain | Mikrus VPS |
| `backup-flow` | umami: restic backup, data loss, restore | SSH access |
| `static-hosting` | Caddy file_server + CF DNS | Cloudflare API token |
| `php-hosting` | Caddy + PHP-FPM | Cloudflare API token |
| `health-check` | static analysis + runtime | SSH access |
| `update-flow` | deploy → stop → re-deploy | SSH access |
| `i18n` | ntfy with `TOOLBOX_LANG=pl` | SSH access |

Apps that require more RAM/disk than the server has are automatically **skipped** (not failed). On a 1GB VPS the heavy apps (typebot, affine, postiz, crawl4ai) skip; on a 2-4GB VPS they run.

The `email-apps` suite refuses existing stacks and cleans only resources it created. Public test names are `<app>-<domain-suffix>` (for example `notifuse-sp-test.example.com`). It does not send emails; complete provider setup and delivery checks separately before using campaigns. See each app README for prerequisites.

CI runs unit + static tests on every push and PR. E2E tests run nightly or on-demand.

---

## Repository Structure

```
local/           -> User-facing scripts (deploy, backup, setup, DNS)
apps/<app>/      -> App installers: install.sh + README.md
lib/             -> Shared libraries (CLI parser, DB setup, domain setup, health checks)
lib/providers/   -> Provider plugins (mikrus/, generic hooks)
locale/          -> Language files (en.sh, pl.sh)
system/          -> System scripts (Docker, Caddy, backup, power tools)
tests/           -> Test suites (unit/, static/, e2e/)
docs/            -> Documentation (Cloudflare, backups, SSH tunnels, CLI reference)
```

Configuration is stored in `~/.config/stackpilot/`.

---

## Tech Stack

| Technology | Role |
| :--- | :--- |
| **Bash** | Install scripts, deploy, backup, diagnostics |
| **Docker / Docker Compose** | Application containerization |
| **Caddy** | Reverse proxy with automatic HTTPS (Let's Encrypt) |
| **SSH / rsync** | Remote server management and file sync |
| **Cloudflare API** | Automatic DNS configuration |
| **restic** | Encrypted, deduplicated backups (Cloudflare R2, Backblaze B2, S3, SFTP) |

---

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=jurczykpawel/stackpilot&type=Date)](https://star-history.com/#jurczykpawel/stackpilot&Date)

---

## Acknowledgments

- [Caddy](https://caddyserver.com/) — Reverse proxy with automatic HTTPS
- [Docker](https://www.docker.com/) — Containerization that makes it all possible
- [Model Context Protocol](https://modelcontextprotocol.io/) — The standard for AI tool integration
- All the open-source app creators whose software this toolkit deploys

---

## Author

**Pawel** ([@jurczykpawel](https://github.com/jurczykpawel))

- [Sellf](https://github.com/jurczykpawel/sellf) -- Open-source digital product storefront
- [StackPilot](https://github.com/jurczykpawel/stackpilot) -- The AI-native self-hosting toolkit

---

## Support

StackPilot is free, but the test servers every release runs on are not. If it saved
you a weekend of Docker debugging, you can chip in for the hosting bill:

[![☁️ Pay the hosting bill](https://img.shields.io/badge/☁️_Pay_the_hosting_bill-FFDD00)](https://sellf.techskills.academy/checkout/tip-stackpilot?utm_source=github&utm_medium=readme&utm_campaign=tip-jar)

## License

MIT -- see [LICENSE](LICENSE) for details.

---

*Self-hosted infrastructure toolkit. Deploy 40+ open-source apps (n8n, WordPress, Listmonk, Typebot, NocoDB, Vaultwarden, and more) to any VPS with one command. Replace $300+/month in SaaS subscriptions with a $5/month server.*

![](https://stats.techskills.academy/pixels/github?url=/readme/stackpilot)
