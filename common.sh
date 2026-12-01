#!/usr/bin/env bash
# Configuración común. Los demás scripts hacen 'source' de este archivo.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_INSTALL_DIR="$HOME/IA/MCP/sandbox"

WORKSPACE_HOST="${WORKSPACE_HOST:-/srv/sandbox}"   # carpeta del host montada en /workspace
CONTAINER_NAME="sandbox"
IMAGE_NAME="sandbox-debian"
NETWORK_NAME="sandbox-net"
NETWORK_SUBNET="${NETWORK_SUBNET:-172.30.0.0/24}"  # subred fija (la usa el firewall)
MCP_HOST="127.0.0.1"
MCP_PORT="8095"
SERVICE_NAME="mcp-sandbox"

info() { echo -e "\033[1;34m==>\033[0m $*"; }
warn() { echo -e "\033[1;33m[!]\033[0m $*" >&2; }
die()  { echo -e "\033[1;31m[x]\033[0m $*" >&2; exit 1; }

# Decide si hace falta 'sudo docker' (p. ej. recién añadido al grupo docker)
detect_docker() {
  if command -v docker >/dev/null 2>&1 && ! docker info >/dev/null 2>&1; then
    DOCKER=(sudo docker)
  else
    DOCKER=(docker)
  fi
}
dk() { "${DOCKER[@]}" "$@"; }

detect_docker
