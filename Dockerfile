FROM debian:13-slim

LABEL maintainer="deba12" \
      description="VPN (PPTP) server for Docker"

RUN apt-get update && \
    apt-get install -y --no-install-recommends iptables ppp pptpd busybox-syslogd procps && \
    rm -rf /var/lib/apt/lists/* && \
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
