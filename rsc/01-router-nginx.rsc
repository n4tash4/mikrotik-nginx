/container/config/set layer-dir=storage/layers tmpdir=storage/tmp

/interface/veth/add name=veth-nginx address=10.0.20.2/24 gateway=10.0.20.1 \
    comment="nginx container"
/interface/bridge/port/add bridge=bridge-containers interface=veth-nginx

/container/envs/add list=nginx key="DOMAIN"             value="ha.example.com"
/container/envs/add list=nginx key="UPSTREAM"           value="http://10.0.1.52:8123"
/container/envs/add list=nginx key="AWS_DEFAULT_REGION" value="us-east-1"
/container/envs/add list=nginx key="AUTHORIZED_KEYS"    value="<your-ssh-public-key>"
/container/envs/add list=nginx key="STAGING"            value="Y"

/container/mounts/add list=nginx src=/storage/container-data/nginx/letsencrypt   dst=/etc/letsencrypt   mode=rw
/container/mounts/add list=nginx src=/storage/container-data/nginx/log           dst=/var/log/nginx     mode=rw
/container/mounts/add list=nginx src=/storage/container-data/nginx/ssh-host-keys dst=/etc/ssh/host-keys mode=rw

/container/add file=storage/nginx-arm64.tar interface=veth-nginx \
    envlists=nginx mountlists=nginx hostname=nginx-router \
    dns=10.0.20.1 root-dir=/storage/containers/nginx \
    cmd=/usr/local/bin/nginx.sh start-on-boot=yes logging=yes stop-time=10s \
    comment="nginx reverse proxy (ha.example.com)"

/ip/firewall/filter/add chain=forward action=accept protocol=tcp \
    dst-address=10.0.20.2 dst-port=80,443 place-before=0 \
    comment="nginx: WAN to container 80,443"
/ip/firewall/nat/add chain=dstnat action=dst-nat in-interface=ether1 \
    protocol=tcp dst-port=80 to-addresses=10.0.20.2 to-ports=80 \
    comment="nginx: WAN 80"
/ip/firewall/nat/add chain=dstnat action=dst-nat in-interface=ether1 \
    protocol=tcp dst-port=443 to-addresses=10.0.20.2 to-ports=443 \
    comment="nginx: WAN 443"

/ip/dns/static/add name="ha.example.com" type=A address=10.0.20.2 \
    comment="nginx: LAN clients"

