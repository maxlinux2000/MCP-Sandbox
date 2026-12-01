#!/usr/bin/env bash
# Instalador del sandbox Docker + puente MCP.
# Uso: bash install.sh [--with-token] [--no-firewall]
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SRC_DIR/common.sh"

INSTALL_DIR="$DEFAULT_INSTALL_DIR"      # $HOME/IA/MCP/sandbox
WITH_TOKEN=0
NO_FIREWALL=0
for arg in "$@"; do
  case "$arg" in
    --with-token)  WITH_TOKEN=1 ;;
    --no-firewall) NO_FIREWALL=1 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "Opción desconocida: $arg" ;;
  esac
done
export WITH_TOKEN NO_FIREWALL

[ "$(id -u)" -ne 0 ] || die "No ejecutes este script como root; usa tu usuario normal (pedirá sudo cuando haga falta)."
command -v sudo >/dev/null 2>&1 || die "Se necesita 'sudo'."

FILES=(Dockerfile common.sh 1_Create_image.sh 2_Create_container.sh 3_Install_MCP_Service.sh \
       4_Setup_Firewall.sh mcp_sandbox.py README.md install.sh uninstall.sh)

# ---------- 1. Copiar archivos a la carpeta de instalación ----------
for f in "${FILES[@]}"; do [ -f "$SRC_DIR/$f" ] || die "Falta el archivo '$f' junto a install.sh"; done
info "Instalando en $INSTALL_DIR..."
mkdir -p "$INSTALL_DIR"
if [ "$SRC_DIR" != "$INSTALL_DIR" ]; then
  for f in "${FILES[@]}"; do cp -f "$SRC_DIR/$f" "$INSTALL_DIR/$f"; done
fi
chmod +x "$INSTALL_DIR"/*.sh "$INSTALL_DIR/mcp_sandbox.py"

# ---------- 2. Docker ----------
install_docker() {
  info "Docker no está instalado. Instalándolo desde el repositorio oficial..."
  [ -r /etc/os-release ] || die "No puedo detectar la distribución."
  . /etc/os-release
  local distro codename
  if [ "${ID:-}" = ubuntu ] || [[ "${ID_LIKE:-}" == *ubuntu* ]]; then
    distro=ubuntu; codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
  elif [ "${ID:-}" = debian ] || [[ "${ID_LIKE:-}" == *debian* ]]; then
    distro=debian; codename="${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}"
  else
    die "Distribución no soportada para instalación automática de Docker (${ID:-?}). Instálalo a mano y vuelve a ejecutar."
  fi
  [ -n "$codename" ] || die "No pude determinar el nombre en clave de la distribución."

  sudo apt-get update
  sudo apt-get install -y ca-certificates curl gnupg
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL "https://download.docker.com/linux/$distro/gpg" -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$distro $codename stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

command -v docker >/dev/null 2>&1 || install_docker
sudo systemctl enable --now docker >/dev/null 2>&1 || true

NEED_RELOGIN=0
if ! id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
  info "Añadiendo a $USER al grupo 'docker'..."
  sudo usermod -aG docker "$USER"
  NEED_RELOGIN=1
fi

detect_docker
dk info >/dev/null 2>&1 || die "Docker está instalado pero el daemon no responde. Revisa: sudo systemctl status docker"
info "Docker listo: $(dk --version)"

# ---------- 3. Imagen, contenedor, firewall, servicio ----------
cd "$INSTALL_DIR"
bash ./1_Create_image.sh
bash ./2_Create_container.sh
if [ "$NO_FIREWALL" = "1" ]; then
  warn "Firewall omitido (--no-firewall): el sandbox podrá alcanzar tu LAN."
else
  bash ./4_Setup_Firewall.sh || warn "No se pudo configurar el firewall; revisa el error anterior."
fi
bash ./3_Install_MCP_Service.sh

# ---------- 4. Verificación ----------
info "Esperando a que el servidor MCP responda en $MCP_HOST:$MCP_PORT..."
ready=0
for _ in $(seq 1 20); do
  if (exec 3<>"/dev/tcp/$MCP_HOST/$MCP_PORT") 2>/dev/null; then ready=1; break; fi
  sleep 1
done
[ "$ready" = 1 ] && info "Servidor MCP activo." \
  || warn "El servidor no responde aún. Mira: journalctl --user -u $SERVICE_NAME -n 50"

# ---------- 5. Resumen ----------
echo
echo "=========================================================="
echo " Instalación completada"
echo "=========================================================="
echo " Carpeta:    $INSTALL_DIR"
echo " Workspace:  $WORKSPACE_HOST  (dentro del contenedor: /workspace)"
echo " Page Assist -> Transport: Streamable HTTP"
echo "                URL:       http://$MCP_HOST:$MCP_PORT/mcp"
if [ -f "$INSTALL_DIR/mcp.env" ]; then
  echo "                Header:    Authorization: Bearer $(sed -n 's/^MCP_TOKEN=//p' "$INSTALL_DIR/mcp.env")"
else
  echo "                Auth:      ninguna (usa --with-token para activarla)"
fi
echo " Logs:       journalctl --user -u $SERVICE_NAME -f"
if [ "$NEED_RELOGIN" = 1 ]; then
  echo
  echo " NOTA: se te añadió al grupo 'docker'. Cierra sesión y vuelve a entrar"
  echo "       para usar 'docker' sin sudo (el servicio MCP ya funciona sin ello)."
fi
