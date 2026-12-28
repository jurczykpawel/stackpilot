#!/bin/bash
set -e
APP_NAME="poststack"
STACK_DIR="/opt/stacks/$APP_NAME"
# Keep this migration identical in the two standalone scripts (install and update).
CONF="$STACK_DIR/nginx.conf"
if ! sudo grep -Eq 'location[[:space:]]*=[[:space:]]*/api/v1/media[[:space:]]*\{' "$CONF"; then
    if [ "$(sudo grep -Ec '^[[:space:]]*location / \{' "$CONF")" != 1 ]; then
        echo "Cannot locate a unique location / in $CONF. Add the media location manually." >&2
        exit 1
    fi
    MEDIA=$(cat <<'MEDIA_END'
    location = /api/v1/media {
        client_max_body_size 4096M;
        proxy_request_buffering off;
        proxy_pass http://web:3000;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        client_body_timeout 3600s;
    }
MEDIA_END
)
    BACKUP=$(sudo mktemp "$CONF.bak.XXXXXX")
    sudo cp -p "$CONF" "$BACKUP"
    echo "Adding media uploads to $CONF. Original saved in $BACKUP"
    UPDATED=$(sudo awk 'NR == FNR {media = media $0 ORS; next}
        /^[[:space:]]*location \/ \{/ {print media} {print}' - "$BACKUP" <<< "$MEDIA")
    sudo tee "$CONF" >/dev/null <<< "$UPDATED"
fi
# End media migration

source /opt/stackpilot/system/update-stack.sh
# Compose may reuse the running nginx container with its original bind mount.
sudo docker compose exec -T nginx nginx -s reload
