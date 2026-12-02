FROM alpine
# extra_ca: optional build secret with a TLS-inspection CA (e.g. Netskope), so apk can reach its HTTPS mirrors.
RUN --mount=type=secret,id=extra_ca \
    if [ -s /run/secrets/extra_ca ]; then cat /run/secrets/extra_ca >> /etc/ssl/certs/ca-certificates.crt; fi; \
    apk add --no-cache socat
ENTRYPOINT ["socat"]
