FROM alpine:3.21

RUN apk add --no-cache \
    wireguard-tools \
    iproute2 \
    iptables \
    bash \
    curl \
    tcpdump

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
