#!/usr/bin/env bash
# Desinstala servicio, contenedor, imagen, red y firewall. NO borra /srv/sandbox ni esta carpeta.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
info "Parando el servicio MCP..."
systemctl --user disable --now "$SERVICE_NAME.service" 2>/dev/null
rm -f "$HOME/.config/systemd/user/$SERVICE_NAME.service"
systemctl --user daemon-reload

info "Eliminando contenedor, imagen y red..."
dk rm -f "$CONTAINER_NAME" >/dev/null 2>&1
dk rmi "$IMAGE_NAME" >/dev/null 2>&1
dk network rm "$NETWORK_NAME" >/dev/null 2>&1

info "Eliminando reglas de firewall..."
sudo systemctl disable --now sandbox-firewall.service 2>/dev/null
sudo iptables -D DOCKER-USER -s "$NETWORK_SUBNET" -j SANDBOX-FWD 2>/dev/null
sudo iptables -D INPUT -s "$NETWORK_SUBNET" -j SANDBOX-IN 2>/dev/null
for c in SANDBOX-FWD SANDBOX-IN; do sudo iptables -F $c 2>/dev/null; sudo iptables -X $c 2>/dev/null; done
sudo rm -f /etc/systemd/system/sandbox-firewall.service /usr/local/sbin/sandbox-firewall.sh
sudo systemctl daemon-reload

info "Hecho. Tus archivos siguen en $WORKSPACE_HOST y en $SCRIPT_DIR."
