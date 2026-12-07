#!/usr/bin/env bash
# Sobe API + Postgres na GCP (VM + Docker Compose). Auth: gcloud login (sem JSON).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GCLOUD="${GCLOUD:-$HOME/google-cloud-sdk/bin/gcloud}"

if [[ -f "$ROOT/.env" ]]; then
  set -a
  source <( { grep -E '^(DATABASE_URL|PORT|POSTGRES_)=' "$ROOT/.env"; grep -E '^GCP_' "$ROOT/.env"; } | sed 's/^/export /')
  set +a
fi

PROJECT="${GCP_PROJECT_ID:-spotstrat}"
ZONE="${GCP_ZONE:-southamerica-east1-a}"
VM="${GCP_VM:-spotstrat-api}"

if ! "$GCLOUD" auth print-access-token &>/dev/null; then
  echo "Rode: $GCLOUD auth login"
  exit 2
fi
"$GCLOUD" config set project "$PROJECT" --quiet
"$GCLOUD" services enable compute.googleapis.com --quiet

if ! "$GCLOUD" compute instances describe "$VM" --zone="$ZONE" &>/dev/null; then
  echo "Criando VM $VM…"
  "$GCLOUD" compute instances create "$VM" \
    --zone="$ZONE" \
    --machine-type=e2-small \
    --boot-disk-size=50GB \
    --image-family=ubuntu-2204-lts \
    --image-project=ubuntu-os-cloud \
    --tags=spotstrat-api \
    --metadata=startup-script='#!/bin/bash
apt-get update -y
apt-get install -y ca-certificates curl gnupg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
mkdir -p /opt/spotstrat/apis
'
  "$GCLOUD" compute firewall-rules create spotstrat-api-http \
    --allow=tcp:8080 \
    --target-tags=spotstrat-api \
    --description="SpotStrat API" \
    --quiet 2>/dev/null || true
  "$GCLOUD" compute firewall-rules create spotstrat-api-tls \
    --allow=tcp:80,tcp:443 \
    --target-tags=spotstrat-api \
    --description="SpotStrat HTTPS (Caddy)" \
    --quiet 2>/dev/null || true
  sleep 50
fi

IP="$("$GCLOUD" compute instances describe "$VM" --zone="$ZONE" --format='get(networkInterfaces[0].accessConfigs[0].natIP)')"

"$GCLOUD" compute ssh "$VM" --zone="$ZONE" --quiet --command="sudo mkdir -p /opt/spotstrat/apis && sudo chown -R \$(whoami):\$(whoami) /opt/spotstrat"

TAR="$(mktemp /tmp/spotstrat-api.XXXXXX.tgz)"
tar -czf "$TAR" -C "$ROOT" \
  --exclude=node_modules \
  --exclude=run \
  --exclude=cloudflare \
  --exclude=.gcp-sa.json \
  package.json package-lock.json src Dockerfile docker-compose.yml docker-compose.tls.yml deploy .dockerignore
"$GCLOUD" compute scp "$TAR" "$VM":/tmp/api.tgz --zone="$ZONE" --quiet
rm -f "$TAR"

REMOTE_ENV="$(mktemp)"
grep -vE '^GCP_' "$ROOT/.env" | sed 's/^PORT=.*/PORT=8080/' >"$REMOTE_ENV"
grep -q '^PORT=' "$REMOTE_ENV" || echo 'PORT=8080' >>"$REMOTE_ENV"
if grep -q '^NODE_ENV=' "$REMOTE_ENV"; then
  sed -i 's/^NODE_ENV=.*/NODE_ENV=production/' "$REMOTE_ENV"
else
  echo 'NODE_ENV=production' >>"$REMOTE_ENV"
fi
if grep -q '^RETURN_OTP_IN_RESPONSE=' "$REMOTE_ENV"; then
  sed -i 's/^RETURN_OTP_IN_RESPONSE=.*/RETURN_OTP_IN_RESPONSE=false/' "$REMOTE_ENV"
else
  echo 'RETURN_OTP_IN_RESPONSE=false' >>"$REMOTE_ENV"
fi
if grep -q '^COOKIE_SECURE=' "$REMOTE_ENV"; then
  sed -i 's/^COOKIE_SECURE=.*/COOKIE_SECURE=true/' "$REMOTE_ENV"
else
  echo 'COOKIE_SECURE=true' >>"$REMOTE_ENV"
fi
if grep -q '^TRIAL_HOURS=' "$REMOTE_ENV"; then
  sed -i 's/^TRIAL_HOURS=.*/TRIAL_HOURS=0/' "$REMOTE_ENV"
else
  echo 'TRIAL_HOURS=0' >>"$REMOTE_ENV"
fi
if grep -q '^ALLOW_HTTP_GUEST=' "$REMOTE_ENV"; then
  sed -i 's/^ALLOW_HTTP_GUEST=.*/ALLOW_HTTP_GUEST=false/' "$REMOTE_ENV"
else
  echo 'ALLOW_HTTP_GUEST=false' >>"$REMOTE_ENV"
fi
if grep -q '^BACKOFFICE_TOKEN=' "$ROOT/.env"; then
  bo_tok="$(grep '^BACKOFFICE_TOKEN=' "$ROOT/.env")"
  if grep -q '^BACKOFFICE_TOKEN=' "$REMOTE_ENV"; then
    sed -i "s|^BACKOFFICE_TOKEN=.*|$bo_tok|" "$REMOTE_ENV"
  else
    echo "$bo_tok" >>"$REMOTE_ENV"
  fi
elif ! grep -q '^BACKOFFICE_TOKEN=' "$REMOTE_ENV"; then
  echo 'BACKOFFICE_TOKEN=' >>"$REMOTE_ENV"
fi
"$GCLOUD" compute scp "$REMOTE_ENV" "$VM":/opt/spotstrat/apis/.env --zone="$ZONE" --quiet
rm -f "$REMOTE_ENV"

echo "Deploy Docker em $VM ($IP)…"
"$GCLOUD" compute ssh "$VM" --zone="$ZONE" --quiet --command="
  set -e
  export DEBIAN_FRONTEND=noninteractive
  if ! command -v docker >/dev/null; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      sudo fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 || break
      sleep 15
    done
    sudo apt-get update -y
    sudo apt-get install -y docker.io docker-compose-v2 2>/dev/null || sudo apt-get install -y docker.io
    sudo usermod -aG docker \"\$USER\" || true
  fi
  cd /opt/spotstrat/apis
  tar -xzf /tmp/api.tgz
  sudo docker compose -f docker-compose.yml -f docker-compose.tls.yml down 2>/dev/null || true
  sudo docker compose -f docker-compose.yml -f docker-compose.tls.yml build
  sudo docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d
  sleep 12
  curl -fsS http://127.0.0.1:8080/v1/health
"

API_HOST="${GCP_API_HOST:-api.spotstrat.com}"
echo ""
echo "API (interno): http://$IP:8080/v1/health"
echo "API (público): https://$API_HOST/v1/health"
echo "Cloud Vercel: HOME_API_URL=https://$API_HOST"
echo "Front Vercel: VITE_WS_ORIGIN=wss://$API_HOST"