#!/bin/sh

set -e

if [ -n "${SINGLE}" ]; then
    echo "SINGLE mode: single-client tunnel, skipping ip_forward and iptables setup"
    case "${REMOTE_IP}" in
        *-*)
            echo "ERROR: SINGLE mode requires REMOTE_IP to be a single address, got '${REMOTE_IP}'" >&2
            exit 1
            ;;
    esac
    # pptpd rejects a new call outright (before pppd/ip-up ever runs) if its remoteip
    # pool has no free address, which would block a reconnecting client from ever
    # preempting the old session via ip-up. Delegating IP assignment to pppd (via
    # chap-secrets, below) removes that pool-based admission check entirely, so the new
    # call is always accepted and gets the *same* pinned REMOTE_IP every time - instead
    # of expanding pptpd's own pool, which would let the assigned IP alternate between
    # addresses across reconnects.
    sed -i "0,/^#*delegate.*/s//delegate/" /etc/pptpd.conf
    # With delegate on, pptpd no longer passes a local:remote address pair to pppd at
    # all (not just the remote/client side) - without this, the server's own end of the
    # tunnel falls back to pppd's default placeholder address instead of LOCAL_IP, and
    # IPCP negotiation fails ("Could not determine local IP address"). Idempotent since
    # /etc/ppp/pptpd-options can be part of a mounted volume.
    sed -i '/^[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}:$/d' /etc/ppp/pptpd-options
    echo "${LOCAL_IP}:" >> /etc/ppp/pptpd-options
    # ip-up.d/99-single-client can't see SINGLE (pppd clears the environment
    # before running ip-up.d scripts) - leave a marker file it checks instead.
    touch /etc/ppp/.single_mode
else
    rm -f /etc/ppp/.single_mode
    # enable IP forwarding
    if [ "$(sysctl -n net.ipv4.ip_forward)" -eq 0 ]; then
        echo "Enabling IPv4 Forwarding"
        # If this fails, ensure the docker container is run with --privileged
        sysctl -w net.ipv4.ip_forward=1 || echo "Failed to enable IPv4 Forwarding"
    fi

    # configure firewall
    echo "Configuring iptables"
    set -x
    iptables -t nat -C POSTROUTING -s ${SUBNET} ! -d ${SUBNET} -j MASQUERADE || {
        iptables -t nat -A POSTROUTING -s ${SUBNET} ! -d ${SUBNET} -j MASQUERADE
    }
    iptables -C FORWARD -s ${SUBNET} -p tcp -m tcp --tcp-flags FIN,SYN,RST,ACK SYN -j TCPMSS --set-mss 1356 || {
        iptables -A FORWARD -s ${SUBNET} -p tcp -m tcp --tcp-flags FIN,SYN,RST,ACK SYN -j TCPMSS --set-mss 1356
    }
    iptables -C INPUT -p gre -j ACCEPT || {
        iptables -A INPUT -p gre -j ACCEPT
    }
    iptables -C OUTPUT -p gre -j ACCEPT || {
        iptables -A OUTPUT -p gre -j ACCEPT
    }
    { set +x ;} 2> /dev/null
fi

# configure pptp IP address ranges
sed -i "0,/^#*localip.*/s//localip ${LOCAL_IP}/" /etc/pptpd.conf
sed -i "0,/^#*remoteip.*/s//remoteip ${REMOTE_IP}/" /etc/pptpd.conf
printf "\nLocal ip:  %s\nRemote ip: %s\n" "${LOCAL_IP}" "${REMOTE_IP}"

# configure pptp user
if [ x"${USER}" != "x" -a x"${PASS}" != "x" ]; then
    if grep -q -E ^${USER} /etc/ppp/chap-secrets; then
        echo "User ${USER} already exist"
    else
        # In SINGLE mode (delegate on), pin the client's IP here instead of "*" so
        # pppd assigns the same REMOTE_IP on every reconnect rather than a rotating one.
        chap_ip="*"
        [ -n "${SINGLE}" ] && chap_ip="${REMOTE_IP}"
        printf "%s \t* \t%s \t\t%s\n" "${USER}" "${PASS}" "${chap_ip}" >> /etc/ppp/chap-secrets
        printf "PPTP user: %s\nPPTP pass: %s\n" "${USER}" "${PASS}"
    fi
fi

# restrict which client IPs may connect at all, via TCP Wrappers (libwrap) - no
# iptables/nftables needed. Re-evaluated on every connection, no restart required.
sed -i '/^pptpd:/d' /etc/hosts.allow /etc/hosts.deny
if [ -n "${ALLOWED_IPS}" ]; then
    allowed_ips=$(echo "${ALLOWED_IPS}" | tr ',' ' ')
    echo "pptpd: ${allowed_ips}" >> /etc/hosts.allow
    echo "pptpd: ALL" >> /etc/hosts.deny
    printf "Allowed client IPs: %s\n" "${allowed_ips}"
fi

printf "\n## PPTPD configuration ##\n"
cat /etc/ppp/options.pptp
printf "#########################\n\n"

if [ "$1" = "pptpd_run" ]; then
    echo "Starting syslogd and pptpd"
    syslogd -n -t -O - & exec "pptpd" "--fg"
else
    exec "$@"
fi
