## This project is no longer supported and will be moved to the archive

**Warning**: The PPTP protocol is inherently insecure

[![FOSSA Status](https://app.fossa.io/api/projects/git%2Bgithub.com%2Fdeba12%2Fdocker-pptpd.svg?type=shield)](https://app.fossa.io/projects/git%2Bgithub.com%2Fdeba12%2Fdocker-pptpd?ref=badge_shield)

[Github](https://github.com/deba12/docker-pptpd)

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
* PTP_TUN - single-client tunnel mode (see below). Unset by default.

## Single-client tunnel mode (PTP_TUN)
Setting `PTP_TUN` (to any non-empty value) switches the container into a simple point-to-point
tunnel mode intended for a single always-on client, with no NAT/routing setup involved:

* No iptables rules are configured at all (no MASQUERADE, no TCPMSS clamping, no GRE rules).
* IPv4 forwarding is not touched.
* `REMOTE_IP` must be a single address (not a range) - the container fails to start otherwise.
* When a new client connects, any previously connected client is disconnected immediately, so
  reconnecting always succeeds instead of being rejected because the pool is full.

````
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e PTP_TUN=1 -e USER={your user} -e PASS={your pass} -e REMOTE_IP=172.31.255.100 \
  deba12/pptpd
````

Note this mode does not need `--sysctl net.ipv4.conf.all.forwarding=1` or firewall configuration
for Internet access, since it's a point-to-point tunnel rather than a NAT gateway.

## Troubleshooting
In case of permission denied inside container, you can try to start container with --privileged key.


