# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM debian:trixie-slim AS downloads
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl
RUN set -eu; \
    mkdir /downloads; cd /downloads; \
    case "$TARGETARCH" in \
      amd64) \
        yq_sha=0c4d965ea944b64b8fddaf7f27779ee3034e5693263786506ccd1c120f184e8c; \
        cron_sha=83dd8013fb3cd793a92c011ab0b79ee1af4736972672036ebe221d97d0b84775 ;; \
      arm64) \
        yq_sha=4c2cc022a129be5cc1187959bb4b09bebc7fb543c5837b93001c68f97ce39a5d; \
        cron_sha=421d4ed170c0c1ccbfeff88a93dac1466927e426540249a897e70e1473a57645 ;; \
      *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 "https://github.com/mikefarah/yq/releases/download/v4.52.4/yq_linux_${TARGETARCH}" -o yq; \
    curl -fsSL --retry 3 "https://github.com/aptible/supercronic/releases/download/v0.2.43/supercronic-linux-${TARGETARCH}" -o supercronic; \
    printf '%s  yq\n%s  supercronic\n' "$yq_sha" "$cron_sha" | sha256sum -c -; \
    chmod 0755 yq supercronic

FROM debian:trixie-slim AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates coreutils docker-cli findutils gzip jq mosquitto-clients \
        openssh-client procps rsync tar tzdata util-linux \
    && rm -rf /var/lib/apt/lists/*
COPY --from=downloads /downloads/ /usr/local/bin/
COPY --chmod=0755 scripts/ /app/scripts/
RUN ln -s /app/scripts/backup.sh /usr/local/bin/backup
ENV HOST_ROOT=/host BACKUP_CONFIG=/app/config.yaml BACKUP_STATE_DIR=/app/state BACKUP_RUN_DIR=/app/run
WORKDIR /app
HEALTHCHECK --interval=30s --timeout=5s --start-period=1m CMD ["/app/scripts/healthcheck.sh"]
ENTRYPOINT ["/app/scripts/entrypoint.sh"]

FROM runtime AS test
RUN apt-get update \
    && apt-get install -y --no-install-recommends bats mosquitto openssh-server openssl shellcheck sqlite3 \
    && rm -rf /var/lib/apt/lists/*
COPY tests/ /app/tests/
ENTRYPOINT []
CMD ["bats", "/app/tests/unit", "/app/tests/integration"]

FROM runtime AS final
