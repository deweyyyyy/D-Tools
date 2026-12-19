#!/bin/bash
# One-time setup of https://d-tools.deweysworld.app (runs on Dewey's Mac with his wrangler login).
set -uo pipefail
cd "$(dirname "$0")"
[ -s "$HOME/.nvm/nvm.sh" ] && . "$HOME/.nvm/nvm.sh" >/dev/null 2>&1 && nvm use --silent default >/dev/null 2>&1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
W="npx --yes wrangler@4"

echo "▸ wrangler $($W --version 2>/dev/null | tail -1)"
echo "▸ account:"; $W whoami 2>&1 | grep -Ei "email|account|not authenticated|logged" | head -5
echo "▸ R2 bucket:"; $W r2 bucket create dtools-releases 2>&1 | tail -2
echo "▸ deploy:"; $W deploy 2>&1 | grep -Ev "^\s*$" | tail -12

TOKFILE="$HOME/.config/dtools/publish-token"
mkdir -p "$(dirname "$TOKFILE")"
[ -s "$TOKFILE" ] || /usr/bin/openssl rand -hex 24 > "$TOKFILE"
chmod 600 "$TOKFILE"
echo "▸ secret:"; $W secret put PUBLISH_TOKEN < "$TOKFILE" 2>&1 | tail -2

echo "▸ waiting for https://d-tools.deweysworld.app …"
for i in $(seq 1 30); do
  code=$(curl -s -o /dev/null -w "%{http_code}" https://d-tools.deweysworld.app/latest.json)
  [ "$code" = "404" ] || [ "$code" = "200" ] && break
  sleep 4
done
echo "  latest.json → HTTP $code"
curl -s -X PUT -H "Authorization: Bearer $(cat "$TOKFILE")" --data-binary @../Resources/AppIcon.png \
  https://d-tools.deweysworld.app/publish/icon.png; echo
echo "SETUP DONE"
