#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[ -f "$SCRIPT_DIR/mcp_sandbox.py" ] || die "No encuentro mcp_sandbox.py en $SCRIPT_DIR"
chmod +x "$SCRIPT_DIR/mcp_sandbox.py"
VENV="$SCRIPT_DIR/venv"

# 1. Entorno virtual con la dependencia 'mcp' (Debian 12 no permite pip global)
command -v python3 >/dev/null 2>&1 || sudo apt-get install -y python3
if [ ! -x "$VENV/bin/python" ]; then
  info "Creando entorno virtual en $VENV..."
  if ! python3 -m venv "$VENV" 2>/dev/null; then
    sudo apt-get update && sudo apt-get install -y python3-venv python3-pip
    rm -rf "$VENV"
    python3 -m venv "$VENV"
  fi
fi
info "Instalando/actualizando la librería MCP..."
"$VENV/bin/pip" install --quiet --upgrade "mcp>=1.10,<2"

# 2. Token opcional (Authorization: Bearer ...)
ENV_FILE="$SCRIPT_DIR/mcp.env"
if [ "${WITH_TOKEN:-0}" = "1" ] && [ ! -f "$ENV_FILE" ]; then
  info "Generando token de autenticación..."
  ( umask 077
    echo "MCP_TOKEN=$("$VENV/bin/python" -c 'import secrets; print(secrets.token_hex(32))')" > "$ENV_FILE" )
fi

# 3. Lanzador: usa 'sg docker' si la sesión aún no tiene el grupo docker activo
cat > "$SCRIPT_DIR/start_mcp.sh" <<'LAUNCHER'
#!/usr/bin/env bash
cd "$(dirname "$(readlink -f "$0")")" || exit 1
PY="$PWD/venv/bin/python"
SCRIPT="$PWD/mcp_sandbox.py"
if [ -w /var/run/docker.sock ]; then
  exec "$PY" "$SCRIPT"
else
  exec sg docker -c "exec '$PY' '$SCRIPT'"
fi
LAUNCHER
chmod +x "$SCRIPT_DIR/start_mcp.sh"

# 4. Servicio systemd de usuario
info "Instalando el servicio systemd de usuario..."
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/$SERVICE_NAME.service" <<UNIT
[Unit]
Description=MCP Docker Sandbox (Streamable HTTP)
After=network.target

[Service]
ExecStart=$SCRIPT_DIR/start_mcp.sh
EnvironmentFile=-$ENV_FILE
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
UNIT

systemctl --user daemon-reload
systemctl --user enable "$SERVICE_NAME.service"
systemctl --user restart "$SERVICE_NAME.service"

# 5. Que arranque al encender el equipo aunque no inicies sesión
sudo loginctl enable-linger "$USER" || warn "No se pudo activar linger."

info "Servicio instalado: systemctl --user status $SERVICE_NAME.service"
