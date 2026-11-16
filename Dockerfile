ARG RUNTIME_BASE=arm64v8/debian:bookworm-slim
FROM ${RUNTIME_BASE}

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      nginx certbot python3-certbot-dns-route53 openssh-server \
      ca-certificates curl bash openssl gettext-base && \
    rm -rf /var/lib/apt/lists/* && \
    rm -f /etc/ssh/ssh_host_*

RUN mkdir -p /var/run/sshd

COPY sshd_config /etc/ssh/
COPY nginx.conf.template default.conf.template /etc/nginx/templates/
COPY nginx.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/nginx.sh

EXPOSE 22 80 443
CMD ["/usr/local/bin/nginx.sh"]
