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
  - If `SINGLE` is set (any non-empty value): skips IPv4 forwarding and all iptables setup
    entirely, requires `REMOTE_IP` to be a single address (exits 1 if it contains a `-` range),
    enables pptpd's `delegate` option, appends a fixed `${LOCAL_IP}:` address line to
    `/etc/ppp/pptpd-options`, and writes `/etc/ppp/.single_mode` (a marker file, since `SINGLE`
    itself isn't visible to the ip-up.d hook — see below). See "Single-client tunnel mode" below
    for why all three are needed together.
  - Otherwise (default/normal mode): removes the `.single_mode` marker (so a container reusing a
    volume that was previously run in `SINGLE` mode doesn't stay in single-client mode), enables
    IPv4 forwarding (`sysctl net.ipv4.ip_forward=1`; requires `--privileged` or
    `--cap-add=NET_ADMIN` if it fails), and configures iptables (MASQUERADE for the VPN subnet,
    TCPMSS clamping, GRE passthrough — rules added idempotently via a `-C` check before `-A`).
  - Patches `localip`/`remoteip` in `/etc/pptpd.conf` from `LOCAL_IP`/`REMOTE_IP` (both modes) —
    the sed only replaces the *first* matching (possibly commented, e.g. `#localip ...`) line,
    since the stock config ships two commented alternatives for each. In `SINGLE` mode these
    values are actually ignored by pptpd once `delegate` is set (kept only for the printed
    summary / doc purposes) — see "Single-client tunnel mode".
  - Optionally appends a user to `/etc/ppp/chap-secrets` from `USER`/`PASS` env vars (skips if
    the user already exists). In `SINGLE` mode the chap-secrets IP field is set to `REMOTE_IP`
    instead of `*`, which is what actually pins the client's address (see below). Because of the
    skip-if-exists check, switching a container between `SINGLE` and normal mode while reusing
    the same `chap-secrets` volume will **not** update an already-existing user's IP field —
    delete that user's line manually if the mode changes.
  - Prints the effective `/etc/ppp/options.pptp` config.
  - If invoked with `pptpd_run` (the default `CMD`), starts `syslogd` then execs `pptpd --fg`;
    otherwise execs whatever command was passed (allows overriding the container command).
  - Runs under `/bin/sh` (dash on Debian, not busybox ash like on the old Alpine base) — avoid
    bashisms like `[[ ]]` or `echo -e`; use POSIX `[ ]` and `printf` instead.
- `ppp/ip-up.d/99-single-client` — pppd ip-up hook, runs on every ppp interface-up event. No-op
  unless `/etc/ppp/.single_mode` exists; when it does, kills any other running `pppd` process
  (via `pgrep -f`) so a new connection always preempts an existing one instead of being rejected.
  Checks a marker file rather than the `SINGLE` env var because Debian's `/etc/ppp/ip-up`
  *clears the environment* before running `ip-up.d/` scripts (only pppd-provided `PPP_*` /
  `PPPD_PID` vars survive) — an env-var check here is always false and silently never fires.
- `ppp/options.pptp` — pppd options: requires MS-CHAPv2 + MPPE-128, refuses PAP/CHAP/MS-CHAPv1,
  sets DNS servers, `proxyarp`, `nodefaultroute`.

## Runtime configuration (env vars, see entrypoint)

- `USER`, `PASS` — create a VPN user on startup.
- `SUBNET` — used for iptables MASQUERADE/TCPMSS rules (default `172.31.255.0/24` in the
  Dockerfile, though README documents `172.20.10.0/24` — check which is authoritative before
  relying on the default). Not used at all in `SINGLE` mode.
- `LOCAL_IP` — pptpd `localip` (default `172.31.255.1`).
- `REMOTE_IP` — pptpd `remoteip` range (default `172.31.255.100-199`). In `SINGLE` mode this
  must be a single address, not a range.
- `SINGLE` — single-client tunnel mode (any non-empty value enables it). Unset by default.

Users are managed by editing the mounted `/etc/ppp/chap-secrets` file directly; no container
restart is needed for user changes, only for `options.pptp` changes.

## Single-client tunnel mode (`SINGLE`)

Opt-in mode for a simple point-to-point tunnel with exactly one client at a time (no NAT/routing
gateway use case): no iptables rules, no ip_forward, `REMOTE_IP` restricted to one address, and
the old session is killed whenever a new client connects (via `ppp/ip-up.d/99-single-client`) so
reconnects always succeed instead of failing because the pool is full — and, critically, the
client is always assigned the *same* `REMOTE_IP` on every reconnect, never a different address.

Three non-obvious things make that actually work together (verified against a running container
with two real PPTP client connections, using [docker-pptp-client](../docker-pptp-client)):

- `pptpd` rejects a new call outright — at the control-channel level, before pppd/ip-up ever runs
  — if its own `remoteip` pool has no free address. With a plain single-address pool, a
  reconnecting client would always be refused (`pptpctrl: insufficient arguments` in the log)
  instead of preempting the old session, because the kill hook that's supposed to free up the
  slot never gets a chance to run (no pppd process exists yet for the rejected call, so no hook —
  `auth-up`, `ip-pre-up`, `ip-up` — has anything to run in). An earlier attempt worked around this
  by giving pptpd a 2-address pool, but that let the assigned remote IP alternate between
  `REMOTE_IP` and `REMOTE_IP + 1` across reconnects, which defeats the point if something
  downstream expects a stable peer address.
- The actual fix: enabling pptpd's `delegate` option removes pptpd's IP-pool admission check
  entirely, so the new call is always accepted regardless of whether the old session is still up,
  and IP assignment is left to `chap-secrets`'s IP field (4th column) instead — which the
  entrypoint pins to `REMOTE_IP` for the user in `SINGLE` mode, so the client gets that exact
  address every time.
- `delegate` has a side effect beyond removing the remote-side pool: pptpd then stops passing
  *either* address (local or remote) to pppd via its command line at all. Without also fixing the
  local side, the server's end of the tunnel falls back to pppd's own default placeholder address
  instead of `LOCAL_IP`, and IPCP negotiation fails outright (`Could not determine local IP
  address`). The entrypoint works around this by appending a bare `${LOCAL_IP}:` address line to
  `/etc/ppp/pptpd-options` (idempotently, since that file can be part of a mounted volume).
- Separately: Debian's `/etc/ppp/ip-up` clears the environment before running `ip-up.d/` scripts,
  so `99-single-client` cannot see the `SINGLE` env var directly — it must check a marker file
  (`/etc/ppp/.single_mode`) that the entrypoint creates/removes instead.

## Testing changes

There's no test suite. To validate changes, build the image and run it:

```
docker build -t deba12/pptpd .

# normal mode
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e USER=test -e PASS=test --name=pptpd deba12/pptpd
docker logs pptpd

# SINGLE mode
docker run -d --cap-add=NET_ADMIN --device=/dev/ppp --net=host \
  -e SINGLE=1 -e USER=test -e PASS=test -e REMOTE_IP=172.31.255.100 \
  --name=pptpd-tun deba12/pptpd
docker logs pptpd-tun
```

To exercise `SINGLE` mode end-to-end (server + a real dialing client), `docker-compose.test.yml`
builds this repo and `../docker-pptp-client` (must exist as a sibling checkout) and runs both with
host networking:

```
docker-compose -f docker-compose.test.yml up -d --build
docker-compose -f docker-compose.test.yml logs -f pptp-client
docker-compose -f docker-compose.test.yml down
```

(`docker compose`, the v2 plugin, isn't installed everywhere this repo is tested — the Debian
package `docker-compose` (v1, the standalone binary) works the same for this file.) Testing the
actual preemption behavior (start a second client while the first is connected) still requires
running a second `pptp-client` container manually alongside the compose stack, since compose
only runs one instance of each service by default.
