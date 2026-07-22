#!/bin/sh

set -e

if [ -n "${PTP_TUN}" ]; then
    echo "PTP_TUN mode: single-client tunnel, skipping ip_forward and iptables setup"
    case "${REMOTE_IP}" in
        *-*)
            echo "ERROR: PTP_TUN mode requires REMOTE_IP to be a single address, got '${REMOTE_IP}'" >&2
            exit 1
            ;;
    esac
else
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
sed -i "s/^localip.*/localip ${LOCAL_IP}/" /etc/pptpd.conf
sed -i "s/^remoteip.*/remoteip ${REMOTE_IP}/" /etc/pptpd.conf
printf "\nLocal ip:  %s\nRemote ip: %s\n" "${LOCAL_IP}" "${REMOTE_IP}"

# configure pptp user
if [ x"${USER}" != "x" -a x"${PASS}" != "x" ]; then
    if grep -q -E ^${USER} /etc/ppp/chap-secrets; then
        echo "User ${USER} already exist"
    else
        printf "%s \t* \t%s \t\t*\n" "${USER}" "${PASS}" >> /etc/ppp/chap-secrets
        printf "PPTP user: %s\nPPTP pass: %s\n" "${USER}" "${PASS}"
    fi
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
