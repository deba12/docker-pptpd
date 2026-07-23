# Changelog

## Unreleased

### Added

- `docker-compose.test.yml`: integration-test harness that builds and runs this repo alongside
  `../docker-pptp-client` (as a sibling checkout) to exercise `SINGLE` mode end-to-end.

### Fixed

- `SINGLE` mode (renamed from `PTP_TUN`) now actually preempts an existing session on reconnect,
  and always assigns the same `REMOTE_IP`/`LOCAL_IP` pair:
  - `pptpd` was rejecting a reconnecting client outright at the control-channel level whenever its
    `remoteip` pool had no free address, so the "kill the previous session" ip-up hook never got a
    chance to run. Fixed by enabling pptpd's `delegate` option, which removes that pool-based
    admission check entirely.
  - The ip-up hook (`ppp/ip-up.d/99-single-client`) never actually ran in any mode, ever: Debian's
    `/etc/ppp/ip-up` clears the environment before invoking `ip-up.d/` scripts, so its `PTP_TUN`/
    `SINGLE` env var check was always false. Fixed by checking a marker file
    (`/etc/ppp/.single_mode`) that the entrypoint creates/removes instead.
  - With `delegate` on, pptpd stops passing the server's own tunnel address to pppd too, which
    broke IPCP negotiation (`Could not determine local IP address`). Fixed by pinning `LOCAL_IP`
    directly in `/etc/ppp/pptpd-options`.

### Changed

- Renamed the `PTP_TUN` env var to `SINGLE` (single-client tunnel mode).
