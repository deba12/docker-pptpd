# Debian's pptpd package is built with --with-libwrap, but the autoconf link check it
# uses to detect libwrap predates C89 prototypes (calls hosts_access() with no args, no
# tcpd.h) and silently fails to compile under GCC 14's default -Werror=implicit-function-
# declaration - so the official trixie binary ends up without TCP Wrappers support even
# though the intent was there. Rebuild it here with that one warning demoted, so
# /etc/hosts.allow / /etc/hosts.deny (service name "pptpd") can gate connections without
# needing iptables/nftables.
FROM debian:13-slim AS pptpd-build

RUN echo "Types: deb-src\nURIs: http://deb.debian.org/debian\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp" \
        > /etc/apt/sources.list.d/debian-src.sources && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
        dpkg-dev build-essential debhelper dh-sequence-ppp libwrap0-dev ppp-dev && \
    cd /tmp && apt-get source pptpd && \
    cd pptpd-*/ && \
    CFLAGS='-Wno-implicit-function-declaration' dpkg-buildpackage -us -uc -b

FROM debian:13-slim

LABEL maintainer="deba12" \
      description="VPN (PPTP) server for Docker"

COPY --from=pptpd-build /tmp/*.deb /tmp/debs/

RUN apt-get update && \
    apt-get install -y --no-install-recommends iptables ppp busybox-syslogd procps libwrap0 && \
    apt-get install -y --no-install-recommends /tmp/debs/pptpd_*.deb /tmp/debs/bcrelay_*.deb && \
    rm -rf /var/lib/apt/lists/* /tmp/debs && \
    sed -i "/^debug/s/^/#/" /etc/pptpd.conf && \
    rm -f /etc/syslog.conf

EXPOSE 1723

ENV SUBNET 172.31.255.0/24
ENV LOCAL_IP 172.31.255.1
ENV REMOTE_IP 172.31.255.100-199

COPY ./ppp /etc/ppp
RUN chmod +x /etc/ppp/ip-up.d/*
COPY ./docker-entrypoint.sh /.

ENTRYPOINT ["/docker-entrypoint.sh"]
CMD ["pptpd_run"]
