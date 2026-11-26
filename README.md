# mikrotik-nginx

nginx and certbot in a [RouterOS container](https://help.mikrotik.com/docs/display/ROS/Container).
The container terminates TLS for one or more domains and proxies each to an HTTP or HTTPS backend, such as Home Assistant or a Proxmox cluster.
certbot gets the certificate from Let's Encrypt with the DNS-01 challenge through Route 53, so issuing a certificate needs no inbound port.

The examples use `ha.example.com`, a container on `10.0.20.2`, and a backend on `http://10.0.1.52:8123`.
Replace them with your own values.

## Requirements

- RouterOS 7.6 or later with the `container` package, and container mode enabled (`/system/device-mode`).
- An ext4 disk mounted at `/storage`. See [Pin the disk to `/storage`](#pin-the-disk-to-storage).
- A Route 53 hosted zone for the domain, and an IAM user with the policy in [IAM policy](#iam-policy).
- To build: Docker with Buildx, and `skopeo`.

## Build

```sh
./build.sh
```

`build.sh` builds with `docker buildx build --no-cache` and writes `nginx-arm64.tar`.
The image is arm64 only. nginx and certbot come from the Debian bookworm archive.

## Paths on the router

| Path | Purpose |
|---|---|
| `/storage/nginx-arm64.tar` | Image file. |
| `/storage/containers/nginx` | Container root-dir. RouterOS deletes it when you remove the container. |
| `/storage/container-data/nginx/letsencrypt` | Mounted at `/etc/letsencrypt`. Certificates and the ACME account. |
| `/storage/container-data/nginx/log` | Mounted at `/var/log/nginx`. |
| `/storage/container-data/nginx/ssh-host-keys` | Mounted at `/etc/ssh/host-keys`. SSH host keys. |

All persistent data is under `/storage/container-data/nginx/`, so a redeploy keeps the certificate and the SSH host keys.

## Environment variables

| Variable | Required | Default | Description |
|---|---|---|---|
| `DOMAIN` | One of `DOMAIN`+`UPSTREAM` or `SITES` | | First domain to serve and certify, for example `ha.example.com`. |
| `UPSTREAM` | With `DOMAIN` | | Backend URL for `DOMAIN`, for example `http://10.0.1.52:8123`. |
| `SITES` | One of `DOMAIN`+`UPSTREAM` or `SITES` | | More sites: `domain=upstream[,upstream...]`, separated by `;`. Example: `pve.example.com=https://node1.example.com:8006,https://node2.example.com:8006`. See [Multiple sites](#multiple-sites). |
| `LE_EMAIL` | Yes | | Let's Encrypt account email. Keep it in `rsc/secrets.local.rsc`. |
| `AWS_ACCESS_KEY_ID` | Yes | | IAM key for `certbot-dns-route53`. Keep it in `rsc/secrets.local.rsc`. |
| `AWS_SECRET_ACCESS_KEY` | Yes | | IAM secret. Keep it in `rsc/secrets.local.rsc`. |
| `AWS_DEFAULT_REGION` | Yes | | For example `us-east-1`. |
| `AUTHORIZED_KEYS` | No | | OpenSSH public keys for `root`, one per line. If you leave it unset, nobody can log in over SSH. |
| `STAGING` | No | `N` | `Y` uses the Let's Encrypt staging CA. |
| `RENEW_INTERVAL_SECONDS` | No | `43200` | Time between `certbot renew` runs. |

If a required variable is missing, `nginx.sh` writes the reason to the container log and exits.

## Ports

| Port | Use |
|---|---|
| 80/tcp | Redirects to HTTPS. |
| 443/tcp | TLS, proxied to `UPSTREAM`. |
| 22/tcp | SSH, public key only. |

## Deploy

1. Upload the image:

	```sh
	scp -O nginx-arm64.tar admin@<router>:storage/nginx-arm64.tar
	```

2. Copy `rsc/secrets.local.rsc.example` to `rsc/secrets.local.rsc` and fill in the AWS credentials and `LE_EMAIL`.
	Git ignores `rsc/secrets.local.rsc`. Never commit it.
3. In `rsc/01-router-nginx.rsc`, set `DOMAIN`, `UPSTREAM`, `AUTHORIZED_KEYS`, and the addresses for your network.
	The script assumes a bridge named `bridge-containers` and a WAN interface named `ether1`. Change those names if yours differ.
4. Upload both scripts and import them in this order:

	```sh
	scp -O rsc/secrets.local.rsc rsc/01-router-nginx.rsc admin@<router>:
	ssh admin@<router> '/import file-name=secrets.local.rsc; /import file-name=01-router-nginx.rsc'
	ssh admin@<router> '/file remove secrets.local.rsc'
	```

	Use `/import`. If you paste the script over SSH, RouterOS runs each line on its own and the `\` line continuations break.
5. The script sets `STAGING=Y`, so the first certificate comes from the Let's Encrypt staging CA. Start the container: `/container/start [find where hostname="nginx-router"]`.
6. When the staging certificate works, switch to a production certificate:
	1. Stop the container.
	2. Delete the contents of `/storage/container-data/nginx/letsencrypt`. Otherwise `certbot --keep-until-expiring` keeps the staging certificate.
	3. Remove the `STAGING` entry from the `nginx` env list.
	4. Remove the container and add it again with the same settings. Env lists take effect only when you add the container.
	5. Start the container.

`01-router-nginx.rsc` creates the veth, the env and mount lists, the container, a forward accept, `dstnat` rules for ports 80 and 443 on `ether1`, and a static DNS entry for `DOMAIN`.

## Verify

1. Read the container log. `/log print where message~"nginx.sh"` shows `certificate obtained for <DOMAIN>` after the first issue.
2. Request the site: `curl -I https://ha.example.com`. A response from the backend means TLS and the proxy work. With a staging certificate, add `-k`.
3. Request `http://ha.example.com`. nginx answers `302` with a `Location` header that points to HTTPS.

If certbot fails and no certificate exists, `nginx.sh` writes an HTTP-only virtual host that redirects port 80 to HTTPS, and nginx starts without TLS.
If a certificate exists and certbot fails at start, `nginx.sh` logs the failure and continues with the existing certificate.

## Upgrade

If other containers on the router use the same Debian base, stop all of them before you add the new image.
When a container that shares a layer is running, extraction fails with `Text file busy` and the new container goes to the error state.

1. Upload the new `nginx-arm64.tar`.
2. Stop every container: `/container/stop [find]`.
3. Remove the nginx container.
4. Add it again with the same settings. Wait until its status is `stopped`, which means extraction is done.
5. Start all containers.

Changes to the env list or mount list take effect only when you add the container.

The data mounts are not part of the container, so the certificate and the SSH host keys survive.

## SSH

`sshd` accepts public keys only: `PasswordAuthentication no` and `PermitRootLogin prohibit-password`.
At start, `nginx.sh` writes `AUTHORIZED_KEYS` to `/root/.ssh/authorized_keys`.
It creates the host keys in `/etc/ssh/host-keys` if they are missing, so a redeploy keeps the same host key.

```sh
ssh root@10.0.20.2
```

Or use the router CLI:

```
/container/shell [find where hostname="nginx-router"]
```

## Remove

1. Stop and remove the container: `/container/stop [find where hostname="nginx-router"]`, then `/container/remove [find where hostname="nginx-router"]`.
2. Remove the `dstnat` rules, the forward accept, and the static DNS entry whose comments start with `nginx:`.
3. Remove the bridge port and the veth: `/interface/bridge/port/remove [find where interface=veth-nginx]`, then `/interface/veth/remove veth-nginx`.
4. Remove the `nginx` env list and mount list entries.
5. To delete the certificate and the SSH host keys, delete `/storage/container-data/nginx`. Keep it if you plan to redeploy.

## Certificate renewal

`nginx.sh` runs `certbot renew` every `RENEW_INTERVAL_SECONDS`.
After a renewal, the deploy hook runs `nginx -s reload`, so no connection is dropped.

## IAM policy

`certbot-dns-route53` finds the hosted zone with `ListHostedZones` and polls `GetChange` until the TXT record is in sync.
AWS accepts those two actions only on `"Resource": "*"`. Without either, issuing fails with `AccessDenied`.

```json
{
	"Version": "2012-10-17",
	"Statement": [
		{
			"Effect": "Allow",
			"Action": [
				"route53:GetHostedZone",
				"route53:ChangeResourceRecordSets",
				"route53:ListResourceRecordSets"
			],
			"Resource": "arn:aws:route53:::hostedzone/<HOSTED_ZONE_ID>"
		},
		{
			"Effect": "Allow",
			"Action": [
				"route53:ListHostedZones",
				"route53:GetChange"
			],
			"Resource": "*"
		}
	]
}
```

## DNS

External clients need an A record for `DOMAIN` that points at the router's public address.
LAN clients can't use that record unless you add hairpin NAT. Add a static entry on the router instead:

```
/ip/dns/static/add name="ha.example.com" type=A address=10.0.20.2
```

The certificate still validates, because the client sends `ha.example.com` as the TLS server name.

## Pin the disk to `/storage`

RouterOS names a disk by its slot, such as `usb1-part1`, in the order it finds the disks.
After a reboot, the same disk can come back as `usb2-part1`, and every path that used the slot name breaks.
Set a fixed mount point on the partition instead:

```
/disk/set [find where fs-uuid="<fs-uuid>"] mount-point-template=storage
```

Find the `fs-uuid` with `/disk/print detail`.
Stop all containers before you change it, because the change remounts the partition.

## Troubleshooting

`could not create root directory ..., filesystem not mounted?`
: The disk is not mounted at `/storage`. Run `/disk/print` and check which entry has `mount-point=storage`.

`root dir not writable ..., filesystem not mounted?`
: The disk is mounted but read-only. Stop all containers, then remount the disk or reboot.

`download/extract error: ... Text file busy`
: Another running container uses the same layer. Stop all containers, then add the container again.

`Permission denied (publickey)` with the right key
: Check `AUTHORIZED_KEYS` in the env list. `nginx.sh` writes the file only at start, and env lists take effect only when you add the container. After you change the variable, remove the container and add it again.

## Multiple sites
`DOMAIN`/`UPSTREAM` and `SITES` add up. Each domain gets its own certificate and its own `server` block.
- Several upstreams for one domain become an nginx `upstream` pool with `ip_hash`, so a client sticks to one backend.
- An `https://` upstream is not verified (`proxy_ssl_verify off`), because a pool of several backends has no single certificate name to check, and many backends, such as a default Proxmox install, use self-signed certificates. The proxy also turns off buffering and the body size limit, and allows 1 hour reads for consoles and uploads.
- At start, the script skips any upstream host name that does not resolve, and skips a site with no resolvable upstream. nginx resolves names only at start, so restart the container after a backend address changes.
- Requests for any other host name get no response on port 80, and the TLS handshake is rejected on port 443. This matters when the DNS zone has a wildcard record that points at the router.
- Each domain needs its own split-DNS entry and Route 53 A record (or a wildcard record).
