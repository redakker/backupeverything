ARG BACKUP_BASE_IMAGE=debian:trixie-slim
FROM ${BACKUP_BASE_IMAGE} AS base

FROM base AS downloads
ARG TARGETARCH
RUN set -eu; \
    if [ -f /etc/rocky-release ]; then \
        dnf -y --setopt=install_weak_deps=False install ca-certificates curl gzip tar; \
    else \
        apt-get update; \
        apt-get install -y --no-install-recommends ca-certificates curl; \
    fi; \
    mkdir /downloads; cd /downloads; \
    case "${TARGETARCH:-$(uname -m)}" in \
      amd64|x86_64) \
        arch=amd64; docker_arch=x86_64; \
        yq_sha=0c4d965ea944b64b8fddaf7f27779ee3034e5693263786506ccd1c120f184e8c; \
        cron_sha=83dd8013fb3cd793a92c011ab0b79ee1af4736972672036ebe221d97d0b84775; \
        docker_sha=6813af07af22b513006ef8c5a06ce9de8e19342274fdd300999ebd11ef5501d9 ;; \
      arm64|aarch64) \
        arch=arm64; docker_arch=aarch64; \
        yq_sha=4c2cc022a129be5cc1187959bb4b09bebc7fb543c5837b93001c68f97ce39a5d; \
        cron_sha=421d4ed170c0c1ccbfeff88a93dac1466927e426540249a897e70e1473a57645; \
        docker_sha=99b00c61e432feedd1c723fb95c9d8b639e7d46948d527346764f467611d205f ;; \
      *) echo "Unsupported architecture: ${TARGETARCH:-$(uname -m)}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 "https://github.com/mikefarah/yq/releases/download/v4.52.4/yq_linux_${arch}" -o yq; \
    curl -fsSL --retry 3 "https://github.com/aptible/supercronic/releases/download/v0.2.43/supercronic-linux-${arch}" -o supercronic; \
    printf '%s  yq\n%s  supercronic\n' "$yq_sha" "$cron_sha" | sha256sum -c -; \
    chmod 0755 yq supercronic; \
    if [ -f /etc/rocky-release ]; then \
        curl -fsSL --retry 3 "https://download.docker.com/linux/static/stable/${docker_arch}/docker-29.10.2.tgz" -o /tmp/docker.tgz; \
        printf '%s  /tmp/docker.tgz\n' "$docker_sha" | sha256sum -c -; \
        tar -xzf /tmp/docker.tgz --strip-components=1 --no-same-owner docker/docker; \
        rm /tmp/docker.tgz; \
    fi

FROM base AS runtime
RUN set -eu; \
    if [ -f /etc/rocky-release ]; then \
        dnf -y --setopt=install_weak_deps=False upgrade; \
        dnf -y --setopt=install_weak_deps=False install epel-release; \
        dnf -y --setopt=install_weak_deps=False install \
            bash ca-certificates coreutils-single diffutils findutils gawk gzip jq mosquitto \
            openssh-clients procps-ng rsync tar tzdata util-linux; \
        dnf clean all; \
        mkdir -p /etc/ssl/certs; \
        ln -s /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/certs/ca-certificates.crt; \
    else \
        apt-get update; \
        apt-get install -y --no-install-recommends \
            bash ca-certificates coreutils docker-cli findutils gzip jq mosquitto-clients \
            openssh-client procps rsync tar tzdata util-linux; \
        rm -rf /var/lib/apt/lists/*; \
    fi; \
    for tool in ssh ssh-keygen ssh-keyscan ssh-copy-id; do command -v "$tool"; done
COPY --from=downloads /downloads/ /usr/local/bin/
COPY scripts/ /app/scripts/
COPY backupeverything-config.sh /usr/local/bin/backup-config
RUN mkdir -m 0700 /data && chmod 0755 /usr/local/bin/backup-config /app/scripts/*.sh && ln -s /app/scripts/backup.sh /usr/local/bin/backup
ENV HOST_ROOT=/host BACKUP_CONFIG=/app/config.yaml BACKUP_STATE_DIR=/app/state BACKUP_RUN_DIR=/app/run
WORKDIR /app
HEALTHCHECK --interval=30s --timeout=5s --start-period=1m CMD ["/app/scripts/healthcheck.sh"]
ENTRYPOINT ["/app/scripts/entrypoint.sh"]

FROM runtime AS test
RUN set -eu; \
    if [ -f /etc/rocky-release ]; then \
        dnf -y --setopt=install_weak_deps=False install bats openssh-server openssl sqlite; \
        dnf clean all; \
    else \
        apt-get update; \
        apt-get install -y --no-install-recommends bats mosquitto openssh-server openssl shellcheck sqlite3; \
        rm -rf /var/lib/apt/lists/*; \
    fi
COPY tests/ /app/tests/
ENTRYPOINT []
CMD ["bats", "/app/tests/unit", "/app/tests/integration"]

FROM runtime AS final
