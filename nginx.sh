#!/bin/bash

set -m

RENEW_INTERVAL_SECONDS="${RENEW_INTERVAL_SECONDS:-43200}"

fatal() { echo "nginx.sh FATAL: $1" >&2; exit 1; }

[ -n "${DOMAIN:-}" ]                || fatal "DOMAIN is required (FQDN to serve)."
[ -n "${UPSTREAM:-}" ]              || fatal "UPSTREAM is required (e.g. http://10.0.1.52:8123)."
[ -n "${LE_EMAIL:-}" ]              || fatal "LE_EMAIL is required (Let's Encrypt contact email)."
[ -n "${AWS_ACCESS_KEY_ID:-}" ]     || fatal "AWS_ACCESS_KEY_ID is required for certbot-dns-route53."
[ -n "${AWS_SECRET_ACCESS_KEY:-}" ] || fatal "AWS_SECRET_ACCESS_KEY is required for certbot-dns-route53."
[ -n "${AWS_DEFAULT_REGION:-}" ]    || fatal "AWS_DEFAULT_REGION is required for certbot-dns-route53."

export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION

if [ ! -d "/var/run/sshd" ]; then
  mkdir -p /var/run/sshd
fi

HOSTKEY_DIR=/etc/ssh/host-keys
mkdir -p "${HOSTKEY_DIR}"
chown root:root "${HOSTKEY_DIR}"
chmod 700 "${HOSTKEY_DIR}"
for t in ed25519 rsa; do
  k="${HOSTKEY_DIR}/ssh_host_${t}_key"
  if [ ! -s "${k}" ]; then
    rm -f "${k}" "${k}.pub"
    ssh-keygen -q -t "${t}" -N '' -f "${k}"
  fi
  chown root:root "${k}" "${k}.pub"
  chmod 600 "${k}"
  chmod 644 "${k}.pub"
done

chown root:root /root
chmod 700 /root
mkdir -p /root/.ssh
chown root:root /root/.ssh
chmod 700 /root/.ssh
if [ -n "${AUTHORIZED_KEYS:-}" ]; then
  printf '%s\n' "${AUTHORIZED_KEYS}" > /root/.ssh/authorized_keys
  chmod 600 /root/.ssh/authorized_keys
else
  rm -f /root/.ssh/authorized_keys
  echo "WARNING: AUTHORIZED_KEYS not set; SSH login is disabled." >&2
fi

rm -f /etc/nginx/sites-enabled/default /etc/nginx/sites-available/default 2>/dev/null || true
mkdir -p /etc/nginx/conf.d

cp /etc/nginx/templates/nginx.conf.template /etc/nginx/conf.d/00-upgrade-map.conf

export DOMAIN UPSTREAM
envsubst '${DOMAIN} ${UPSTREAM}' \
  < /etc/nginx/templates/default.conf.template \
  > /etc/nginx/conf.d/default.conf

echo "Rendered /etc/nginx/conf.d/default.conf for DOMAIN=${DOMAIN} UPSTREAM=${UPSTREAM}"

write_http_only_vhost() {
  cat > /etc/nginx/conf.d/default.conf <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    return 302 https://\$host\$request_uri;
}
EOF
  echo "nginx.sh: wrote :80-only fallback vhost (no certificate present)."
}

CERT_LIVE="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"

certbot_args=(certonly --dns-route53 -d "${DOMAIN}"
              --non-interactive --agree-tos -m "${LE_EMAIL}"
              --keep-until-expiring)
if [ "${STAGING:-N}" = "Y" ]; then
  certbot_args+=(--staging)
  echo "nginx.sh: STAGING=Y -> using Let's Encrypt STAGING CA."
fi

if [ ! -f "${CERT_LIVE}" ]; then
  echo "nginx.sh: no certificate for ${DOMAIN} yet — requesting one via DNS-01/Route53..."
  if certbot "${certbot_args[@]}"; then
    echo "nginx.sh: certificate obtained for ${DOMAIN}."
  else
    echo "nginx.sh FATAL: certbot failed and no existing certificate — falling back to :80-only." >&2
    write_http_only_vhost
  fi
else
  echo "nginx.sh: existing certificate found for ${DOMAIN}; (re)validating with certbot (non-fatal)..."
  certbot "${certbot_args[@]}" || \
    echo "nginx.sh: certbot run failed but an existing certificate is present — continuing." >&2
fi

/usr/sbin/sshd

(
  while sleep "${RENEW_INTERVAL_SECONDS}"; do
    certbot renew --dns-route53 --quiet --deploy-hook "nginx -s reload"
  done
) &

exec nginx -g 'daemon off;'
