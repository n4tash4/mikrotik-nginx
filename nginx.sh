#!/bin/bash
set -m
RENEW_INTERVAL_SECONDS="${RENEW_INTERVAL_SECONDS:-43200}"
fatal() { echo "nginx.sh FATAL: $1" >&2; exit 1; }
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

SITE_NAMES=()
SITE_UPSTREAMS=()
if [ -n "${DOMAIN:-}" ] || [ -n "${UPSTREAM:-}" ]; then
  [ -n "${DOMAIN:-}" ] && [ -n "${UPSTREAM:-}" ] || fatal "DOMAIN and UPSTREAM must be set together."
  SITE_NAMES+=("${DOMAIN}")
  SITE_UPSTREAMS+=("${UPSTREAM}")
fi
IFS=';' read -ra site_entries <<< "${SITES:-}"
for entry in "${site_entries[@]}"; do
  entry="${entry//[[:space:]]/}"
  [ -n "${entry}" ] || continue
  [[ "${entry}" == *=* ]] || fatal "SITES entry '${entry}' must look like domain=upstream[,upstream...]."
  SITE_NAMES+=("${entry%%=*}")
  SITE_UPSTREAMS+=("${entry#*=}")
done
[ "${#SITE_NAMES[@]}" -gt 0 ] || fatal "Set DOMAIN and UPSTREAM, or SITES (domain=upstream[,upstream...];...)."
url_re='^https?://[A-Za-z0-9._:-]+(,https?://[A-Za-z0-9._:-]+)*$'
for i in "${!SITE_NAMES[@]}"; do
  [[ "${SITE_NAMES[$i]}" =~ ^[A-Za-z0-9.-]+$ ]] || fatal "Invalid domain '${SITE_NAMES[$i]}'."
  [[ "${SITE_UPSTREAMS[$i]}" =~ $url_re ]] \
    || fatal "Invalid upstream list '${SITE_UPSTREAMS[$i]}' for ${SITE_NAMES[$i]}."
done

CONF=/etc/nginx/conf.d/default.conf

write_catch_all() {
  cat <<'EOF'
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    return 444;
}
server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    ssl_reject_handshake on;
}
EOF
}

write_redirect() {
  cat <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $1;
    return 302 https://\$host\$request_uri;
}
EOF
}

write_site() {
  local name="$1" upstream_list="$2" scheme target pool sv
  local -a servers
  IFS=',' read -ra servers <<< "${upstream_list}"
  scheme="${servers[0]%%://*}"
  if [ "${#servers[@]}" -eq 1 ]; then
    target="${servers[0]}"
  else
    pool="pool_${name//[.-]/_}"
    echo "upstream ${pool} {"
    echo "    ip_hash;"
    for sv in "${servers[@]}"; do
      echo "    server ${sv#*://};"
    done
    echo "}"
    target="${scheme}://${pool}"
  fi
  write_redirect "${name}"
  cat <<EOF
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name ${name};
    ssl_certificate     /etc/letsencrypt/live/${name}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${name}/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305;
    ssl_prefer_server_ciphers off;
    ssl_session_timeout 1d;
    ssl_session_cache   shared:SSL:10m;
    location / {
        proxy_pass ${target};
        proxy_http_version 1.1;
        proxy_set_header Upgrade    \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_set_header Host              \$host;
        proxy_set_header X-Real-IP         \$remote_addr;
        proxy_set_header X-Forwarded-For   \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
EOF
  if [ "${scheme}" = "https" ]; then
    cat <<'EOF'
        proxy_ssl_verify off;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_read_timeout 3600s;
EOF
  else
    echo "        proxy_read_timeout 90s;"
  fi
  printf '    }\n}\n'
}

certbot_common=(--non-interactive --agree-tos -m "${LE_EMAIL}" --keep-until-expiring)
if [ "${STAGING:-N}" = "Y" ]; then
  certbot_common+=(--staging)
  echo "nginx.sh: STAGING=Y -> using Let's Encrypt STAGING CA."
fi

write_catch_all > "${CONF}"
for i in "${!SITE_NAMES[@]}"; do
  name="${SITE_NAMES[$i]}"
  cert="/etc/letsencrypt/live/${name}/fullchain.pem"
  if [ -f "${cert}" ]; then
    echo "nginx.sh: existing certificate for ${name}; revalidating with certbot (non-fatal)..."
  else
    echo "nginx.sh: no certificate for ${name} yet, requesting one via DNS-01/Route53..."
  fi
  certbot certonly --dns-route53 -d "${name}" "${certbot_common[@]}" \
    || echo "nginx.sh: certbot failed for ${name}." >&2
  live_upstreams=""
  IFS=',' read -ra servers <<< "${SITE_UPSTREAMS[$i]}"
  for sv in "${servers[@]}"; do
    host="${sv#*://}"
    host="${host%%:*}"
    if [[ "${host}" =~ ^[0-9.]+$ ]] || getent hosts "${host}" > /dev/null; then
      live_upstreams="${live_upstreams:+${live_upstreams},}${sv}"
    else
      echo "nginx.sh: upstream ${sv} for ${name} does not resolve; skipping it." >&2
    fi
  done
  if [ -z "${live_upstreams}" ]; then
    echo "nginx.sh: no resolvable upstream for ${name}; not serving it." >&2
    continue
  fi
  if [ -f "${cert}" ]; then
    write_site "${name}" "${live_upstreams}" >> "${CONF}"
  else
    echo "nginx.sh: no certificate for ${name}; serving it on :80 only." >&2
    write_redirect "${name}" >> "${CONF}"
  fi
  echo "nginx.sh: site ${name} -> ${SITE_UPSTREAMS[$i]}"
done
nginx -t || fatal "generated nginx configuration is invalid."

/usr/sbin/sshd
(
  while sleep "${RENEW_INTERVAL_SECONDS}"; do
    certbot renew --dns-route53 --quiet --deploy-hook "nginx -s reload"
  done
) &
exec nginx -g 'daemon off;'
