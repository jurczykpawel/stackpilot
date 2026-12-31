# Server-Side Google Tag Manager (sGTM)

Self-hosted GTM server container. Runs Google Tag Manager on your own server instead of Google's infrastructure, enabling 1st-party data collection and bypassing ad blockers.

## Installation

```bash
# Get CONTAINER_CONFIG from: GTM UI → Admin → Container Settings → Container Config
CONTAINER_CONFIG="ZW52LCJodHRwczovL..." \
  ./local/deploy.sh sgtm \
  --ssh=vps \
  --domain-type=cloudflare \
  --domain=gtm.example.com
```

## With TrackStack

A [TrackStack](https://github.com/jurczykpawel/trackstack) instance needs no visit to the Tag Manager panel:

```bash
./local/setup-trackstack.sh --instance=./trackstack --ssh=vps --domain-type=caddy
```

It publishes the banner and containers, installs this app at the address of the measurement server with its configuration and checks that everything answers. That address is `sgtm_url` in the brand file, by default `https://t.<domain>`. One measurement server per VPS.

With `--domain-type=caddy` make its DNS record first (also right when the record already exists, with or without the Cloudflare proxy); with `cloudflare` the command makes it.

The command downloads the TrackStack version it was tested with to `~/.cache/stackpilot/`; set `TRACKSTACK_DIR` to use your own checkout with its dependencies installed.

## Banner and consent log on your server

With `"hosting": { "type": "server" }` in `instance.json` the same command installs the banner on your VPS. **To log consents and withdrawals, also add `"consentLog": {}` to `instance.json`.** Without that setting the banner works but nothing is recorded. Every host of the instance needs a Caddy site block there first (`add-static-hosting.sh`, `add-app-hosting.sh`).

- The container runs in `/opt/stacks/trackstack-consent`; reinstalling the same instance reuses its Docker volume.
- The block of each host passes `/_c/*` to the container. While it is down, `consent.js` comes from a copy the installer keeps next to the container (the site itself needs none). The choice itself works then; its log entry waits only in the open page, so it can be lost. The previous file is kept as `<file>.before-consent`.
- The banner of another instance is replaced only with `CONSENT_REPLACE_INSTANCE=yes` in front of the command. The installer prints the previous volume name and saves a new `COMPOSE_PROJECT_NAME` in `.env` for the replacement. Keep that file for future installs.

For sites with imports, the installer uses Caddy and Python 3 on the VPS to check the expanded configuration. If it cannot verify an import, finds custom `handle_errors`, or encounters multiline quoted text, it stops before publishing. Follow path C in TrackStack’s `docs/client-setup.md` to set up routing manually.

Rare cases:

- **A site that replaces `Cache-Control`** (`header >Cache-Control …`): the last check cannot recognise the answer of the log and reports that the site is not forwarding choices, although it may be. Make a choice on the site and look it up with the `decisions` command below.
- **A line with a lone `}` inside multiline text of another site in the same file** can end the search for site blocks early, so a host after it is reported as having no block. Put that host in its own file in `/etc/caddy/conf.d/`.
- **A move from Cloudflare hosting:** while the old Worker still has a route for `/_c/*`, it can answer instead of your server and write choices to its own database. Remove its routes in the Cloudflare dashboard (**Workers Routes** of the zone) when the container runs, then run the command again.

One person's log entries, on the server in `/opt/stacks/trackstack-consent` (`<consentId>` is the choice number in their cookie settings, also in their consent cookie; a first refusal has no entry):

```bash
docker compose exec consent node server.mjs decisions '<consentId>'
docker compose exec consent node server.mjs erase '<consentId>'
```

The install sets up no backup of the database: that is a separate step, see `docs/client-setup.md` §4a of TrackStack.

## Configuration on the server

`CONTAINER_CONFIG` is kept in `/opt/stacks/sgtm/.env` (mode 600). A re-install with the same value just runs. A different value is refused, because it may belong to another site; confirm with `SGTM_REPLACE_CONFIG=yes`:

```bash
SGTM_REPLACE_CONFIG=yes CONTAINER_CONFIG="..." ./local/deploy.sh sgtm --ssh=vps --domain-type=caddy --domain=gtm.example.com
```

## Requirements

- **RAM:** ~256MB (container limit: 256MB)
- **Disk:** ~300MB (Docker image)
- **Port:** 8084
- **Domain:** Required — sGTM must be served over HTTPS on your custom subdomain
- **CONTAINER_CONFIG:** Base64-encoded config string from GTM UI

## Getting CONTAINER_CONFIG

1. Open Google Tag Manager → select your **server** container
2. Go to **Admin** → **Container Settings**
3. Copy the value from **Container Config** field
4. Pass it as the `CONTAINER_CONFIG` env variable when deploying

## After Installation

1. **Set server container URL in GTM:**
   - GTM → Admin → Container Settings → Server Container URL
   - Enter: `https://your-gtm-domain.example.com`

2. **Update client-side GA4 tag:**
   - In your web container, edit the GA4 Configuration tag
   - Set `server_container_url` to your sGTM domain

3. **Test:** Use GTM preview mode to verify events flow through sGTM

## Health Check

sGTM exposes health endpoints at `/healthy` and `/healthz` (HTTP 200 when ready). The container healthcheck runs the checker shipped in the image.

## Business Use Case

- Bypass ad blockers (1st-party domain)
- Server-side event enrichment before sending to GA4 / Meta CAPI / Google Ads
- Reduce client-side JavaScript load
- GDPR: process and filter data before it reaches third parties
