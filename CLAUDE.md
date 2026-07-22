# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project status

This project is archived / no longer supported (per README.md). The PPTP protocol itself is
inherently insecure. Only make changes if explicitly requested; don't propose new features.

## What this is

A minimal Docker image (`deba12/pptpd`, based on Debian 13 "trixie") that packages `pptpd`
(PPTP VPN server) with `chap-secrets` authentication. There is no application code to
build/lint/test — the repo consists of a Dockerfile, an entrypoint shell script, an ip-up hook,
and a pppd config file.

## Architecture

- `Dockerfile` — installs `iptables`, `ppp`, `pptpd`, `busybox-syslogd` (replaces Debian's default
  rsyslog so `-n` foreground logging works the way the entrypoint expects), and `procps` (for
  `pgrep`/`pkill`) via apt, disables the `debug` line in `/etc/pptpd.conf`, removes the
  `busybox-syslogd` package's default `/etc/syslog.conf` (it routes messages to files under
  `/var/log/`, which silently overrides the entrypoint's `syslogd -O -` stdout flag — without
  deleting it, pptpd/pppd log lines never reach `docker logs`; this file didn't exist on the old
  Alpine base, so the breakage only shows up on Debian), copies `ppp/` to `/etc/ppp` (making
  everything under `ppp/ip-up.d/` executable) and `docker-entrypoint.sh` to `/`, exposes TCP 1723.
- `docker-entrypoint.sh` — runs at container start:
  - If `PTP_TUN` is set (any non-empty value): skips IPv4 forwarding and all iptables setup
    entirely, and requires `REMOTE_IP` to be a single address (exits 1 if it contains a `-`
    range). See "Single-client tunnel mode" below.
  - Otherwise (default/normal mode): enables IPv4 forwarding (`sysctl net.ipv4.ip_forward=1`;
    requires `--privileged` or `--cap-add=NET_ADMIN` if it fails), and configures iptables
    (MASQUERADE for the VPN subnet, TCPMSS clamping, GRE passthrough — rules added idempotently
    via a `-C` check before `-A`).
  - Patches `localip`/`remoteip` in `/etc/pptpd.conf` from the `LOCAL_IP`/`REMOTE_IP` env vars
    (runs in both modes).
  - Optionally appends a user to `/etc/ppp/chap-secrets` from `USER`/`PASS` env vars (skips if
    the user already exists).
  - Prints the effective `/etc/ppp/options.pptp` config.
  - If invoked with `pptpd_run` (the default `CMD`), starts `syslogd` then execs `pptpd --fg`;
    otherwise execs whatever command was passed (allows overriding the container command).
  - Runs under `/bin/sh` (dash on Debian, not busybox ash like on the old Alpine base) — avoid
    bashisms like `[[ ]]` or `echo -e`; use POSIX `[ ]` and `printf` instead.
- `ppp/ip-up.d/99-single-client` — pppd ip-up hook, runs on every ppp interface-up event. No-op
  unless `PTP_TUN` is set; when set, kills any other running `pppd` process (via `pgrep -f`) so a
  new connection always preempts an existing one instead of being rejected.
- `ppp/options.pptp` — pppd options: requires MS-CHAPv2 + MPPE-128, refuses PAP/CHAP/MS-CHAPv1,
  sets DNS servers, `proxyarp`, `nodefaultroute`.

## Runtime configuration (env vars, see entrypoint)

- `USER`, `PASS` — create a VPN user on startup.
- `SUBNET` — used for iptables MASQUERADE/TCPMSS rules (default `172.31.255.0/24` in the
  Dockerfile, though README documents `172.20.10.0/24` — check which is authoritative before
  relying on the default). Not used at all in `PTP_TUN` mode.
- `LOCAL_IP` — pptpd `localip` (default `172.31.255.1`).
- `REMOTE_IP` — pptpd `remoteip` range (default `172.31.255.100-199`). In `PTP_TUN` mode this
  must be a single address, not a range.
- `PTP_TUN` — single-client tunnel mode (any non-empty value enables it). Unset by default.

Users are managed by editing the mounted `/etc/ppp/chap-secrets` file directly; no container
restart is needed for user changes, only for `options.pptp` changes.

## Single-client tunnel mode (`PTP_TUN`)

Opt-in mode for a simple point-to-point tunnel with exactly one client at a time (no NAT/routing
gateway use case): no iptables rules, no ip_forward, `REMOTE_IP` restricted to one address, and
the old session is killed whenever a new client connects (via `ppp/ip-up.d/99-single-client`) so
reconnects always succeed instead of failing because the (one-slot) pool is full. Kicking the old
session on reconnect can only be verified against a running container with two real PPTP client
connections — not automatable in this repo.

## Testing changes

There's no test suite. To validate changes, build the image and run it:

```
docker build -t deba12/pptpd .

# normal mode
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e USER=test -e PASS=test --name=pptpd deba12/pptpd
docker logs pptpd

# PTP_TUN mode
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e PTP_TUN=1 -e USER=test -e PASS=test -e REMOTE_IP=172.31.255.100 \
  --name=pptpd-tun deba12/pptpd
docker logs pptpd-tun
```
