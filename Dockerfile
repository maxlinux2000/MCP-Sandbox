FROM debian:12-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# Herramientas de desarrollo y consola. El contenedor corre como root (es desechable):
# la IA puede hacer 'apt-get install', 'pip install', 'npm -g', etc. directamente.
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash coreutils findutils procps less nano mc file tree unzip zip \
    ca-certificates curl wget iputils-ping iproute2 dnsutils \
    git jq xmlstarlet bc shellcheck pandoc ripgrep \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    golang-go nodejs npm \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace

# PID 1 real lo aporta 'docker run --init'; aquí solo se mantiene vivo el contenedor
CMD ["tail", "-f", "/dev/null"]
