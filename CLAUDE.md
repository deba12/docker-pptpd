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

- `Dockerfile` — multi-stage. The `pptpd-build` stage rebuilds Debian's `pptpd` source package
  from `apt-get source` with TCP Wrappers (libwrap) support actually working — see "Restricting
  who can connect (libwrap)" below for why that's needed. The final stage installs `iptables`,
  `ppp`, `busybox-syslogd` (replaces Debian's default rsyslog so `-n` foreground logging works the
  way the entrypoint expects), `procps` (for `pgrep`/`pkill`), and `libwrap0` via apt, then
  installs the custom-built `pptpd`/`bcrelay` `.deb`s copied in from the build stage instead of
  `apt install pptpd`. It disables the `debug` line in `/etc/pptpd.conf`, removes the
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
  - Manages `pptpd:` lines in `/etc/hosts.allow`/`/etc/hosts.deny` (libwrap/TCP Wrappers) from the
    `ALLOWED_IPS` env var — see "Restricting who can connect (libwrap)" below. Idempotent: any
    existing `pptpd:` lines are stripped first, then re-added only if `ALLOWED_IPS` is set, so
    unsetting it on a reused container correctly removes the restriction again.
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
- `ALLOWED_IPS` — comma-separated list of IPs/CIDRs allowed to connect (e.g.
  `203.0.113.5,198.51.100.0/24`); unset (default) means unrestricted. See "Restricting who can
  connect (libwrap)".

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

## Restricting who can connect (libwrap)

pptpd has no IP allow/deny option of its own in `pptpd.conf` — Debian's binary package *is*
built with `--with-libwrap` (TCP Wrappers) intent (`debian/rules` passes the flag), but on
trixie the autoconf link check `configure.ac` uses to detect libwrap predates C89 prototypes
(it calls `hosts_access()` with no arguments and no `tcpd.h` include — the comment in
`configure.ac` even calls it a "black magic check"). GCC 14's default
`-Werror=implicit-function-declaration` turns that into a hard compile error during the
`configure` test itself, so the check silently reports "no" and the official `apt install pptpd`
binary ends up with no libwrap support at all (verified via `ldd` — no `libwrap.so.0`), even
though `/etc/hosts.allow`/`/etc/hosts.deny` config for it (service name `pptpd`) would otherwise
work.

The fix, done in the Dockerfile's `pptpd-build` stage, is only a compiler flag —
`CFLAGS='-Wno-implicit-function-declaration' dpkg-buildpackage ...` — no source patch needed;
this demotes that one check back to a warning so the autoconf test compiles, links, and correctly
sets `HAVE_LIBWRAP`, and the resulting package genuinely respects `/etc/hosts.allow` /
`/etc/hosts.deny` (`pptpd: <ip-or-CIDR>` / `pptpd: ALL`).

The entrypoint writes these rules from the `ALLOWED_IPS` env var (comma-separated IPs/CIDRs) —
see "Runtime configuration" above — rather than requiring manual edits to `/etc/hosts.allow` /
`/etc/hosts.deny`, though editing those files directly (e.g. via a mounted volume) still works
too, since libwrap re-reads both fresh on every incoming connection regardless of how they got
there — no container restart needed either way.

Verified end-to-end (real client via `docker-compose.test.yml`, plus an `LD_PRELOAD` hook around
`hosts_access()` to confirm the actual runtime decision): with `pptpd: ALL` in `hosts.deny`, the
control connection is silently dropped before pptpd even forks its per-call child (no `pptpd
[client-ip]` process appears, nothing reaches `pppd`) — i.e. this happens at the TCP/PPTP control
layer, before any authentication attempt, so it's a real access-control boundary and not just an
auth gate.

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
