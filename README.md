**Warning**: The PPTP protocol is inherently insecure

# VPN (PPTP) server for Docker

This is a Docker image with VPN (PPTP) server with _chap-secrets_ authentication.

PPTP uses _/etc/ppp/chap-secrets_ file to authenticate VPN users.

Example of _chap-secrets_ file:

````
# Secrets for authentication using PAP
# client    server      secret      acceptable local IP addresses
username    *           password    *
````

## Starting VPN server
### Usage
To start VPN server as a Docker container run:

````
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host -v pptpd:/etc/ppp/ --name=pptpd deba12/pptpd
````

Edit your local _chap-secrets_ file, to add or modify VPN users whenever you need.
When adding new users to _chap-secrets_ file, you don't need to restart Docker container.

You can edit _options.pptp_ file for modify pptpd configuration.
When modifying configuration, you need to restart container.

If you have fails, please try run the Docker container with --privileged

### Simple usage
````
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host -e USER={your user} -e PASS={your pass} deba12/pptpd
````

### Docker Compose
A `docker-compose.yml` is included as a starting point:
````
docker compose up -d
````

## Restricting which clients can connect
To limit which client IPs are allowed to connect, set `ALLOWED_IPS`:
````
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e USER={your user} -e PASS={your pass} \
  -e ALLOWED_IPS="203.0.113.5,198.51.100.0/24" \
  deba12/pptpd
````
Any client whose IP isn't in the list is rejected before authentication is even attempted.

## Internet access
To access from the container to the Internet you need to enable IP forwarding on host system. You can try to get Docker to do this by adding the following command line option
````
--sysctl net.ipv4.conf.all.forwarding=1
````
And don't forget to configure your firewall.

## Connecting to VPN service
You can use any VPN (PPTP) client to connect to the service.
To authenticate use credentials provided in _chap-secrets_ file.

## Environment variables
* USER, PASS - create USER with PASSword
* SUBNET - interface ppp0 inet addr. Default: 172.20.10.0/24
* LOCAL_IP - pptpd local IP address. Default: 172.20.10.1
* REMOTE_IP - pptpd remote IP address ranges. Default: 172.20.10.100-199
* SINGLE - single-client tunnel mode (see below). Unset by default.
* ALLOWED_IPS - comma-separated list of client IPs/CIDRs allowed to connect (e.g.
  `203.0.113.5,198.51.100.0/24`). Unset by default (unrestricted). Enforced via TCP Wrappers
  (libwrap), so no iptables/nftables setup is needed. No container restart is needed to change
  this - just recreate the container with a different value.

## Single-client tunnel mode (SINGLE)
Setting `SINGLE` (to any non-empty value) switches the container into a simple point-to-point
tunnel mode intended for a single always-on client, with no NAT/routing setup involved:

* No iptables rules are configured at all (no MASQUERADE, no TCPMSS clamping, no GRE rules).
* IPv4 forwarding is not touched.
* `REMOTE_IP` must be a single address (not a range) - the container fails to start otherwise.
* When a new client connects, any previously connected client is disconnected immediately, so
  reconnecting always succeeds instead of being rejected because the pool is full.
* The client is always assigned the same `REMOTE_IP` on every (re)connect, and the server always
  uses `LOCAL_IP` - neither address changes across reconnects.
* Note: if you change `USER`'s chap-secrets entry from a prior *non*-`SINGLE` run while reusing
  the same mounted `/etc/ppp` volume, delete that user's existing `chap-secrets` line first - the
  entrypoint only sets the IP-pinning field for newly-created users, not existing ones.

````
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e SINGLE=1 -e USER={your user} -e PASS={your pass} -e REMOTE_IP=172.31.255.100 \
  deba12/pptpd
````

Note this mode does not need `--sysctl net.ipv4.conf.all.forwarding=1` or firewall configuration
for Internet access, since it's a point-to-point tunnel rather than a NAT gateway.

## Troubleshooting
In case of permission denied inside container, you can try to start container with --privileged key.


