#!/usr/bin/env bash
# Permite internet al sandbox pero bloquea LAN, otras redes privadas y el propio host.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

command -v iptables >/dev/null 2>&1 || sudo apt-get install -y iptables

info "Instalando reglas de firewall para $NETWORK_SUBNET..."
sudo tee /usr/local/sbin/sandbox-firewall.sh >/dev/null < <(sed "s|__SUBNET__|$NETWORK_SUBNET|g" <<'RULES'
#!/bin/bash
# Generado por 4_Setup_Firewall.sh (idempotente)
SUBNET="__SUBNET__"
PRIVATE_NETS="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10"

iptables -L DOCKER-USER -n >/dev/null 2>&1 || { echo "DOCKER-USER no existe (¿docker parado?)" >&2; exit 1; }

# Tráfico que atraviesa el host (contenedor -> LAN / otras redes privadas)
iptables -N SANDBOX-FWD 2>/dev/null || iptables -F SANDBOX-FWD
iptables -A SANDBOX-FWD -d "$SUBNET" -j RETURN
for n in $PRIVATE_NETS; do iptables -A SANDBOX-FWD -d "$n" -j DROP; done
iptables -A SANDBOX-FWD -j RETURN
iptables -C DOCKER-USER -s "$SUBNET" -j SANDBOX-FWD 2>/dev/null || iptables -I DOCKER-USER 1 -s "$SUBNET" -j SANDBOX-FWD

# Conexiones nuevas dirigidas al propio host (servicios locales, SSH, etc.)
iptables -N SANDBOX-IN 2>/dev/null || iptables -F SANDBOX-IN
iptables -A SANDBOX-IN -m conntrack --ctstate NEW -j DROP
iptables -A SANDBOX-IN -j RETURN
iptables -C INPUT -s "$SUBNET" -j SANDBOX-IN 2>/dev/null || iptables -I INPUT 1 -s "$SUBNET" -j SANDBOX-IN
RULES
)
sudo chmod 755 /usr/local/sbin/sandbox-firewall.sh

sudo tee /etc/systemd/system/sandbox-firewall.service >/dev/null <<'UNIT'
[Unit]
Description=Reglas de aislamiento de red para el sandbox Docker
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/sandbox-firewall.sh

[Install]
WantedBy=multi-user.target
UNIT

sudo systemctl daemon-reload
sudo systemctl enable sandbox-firewall.service >/dev/null
sudo systemctl restart sandbox-firewall.service

# --- Verificación ---
check_blocked() {
  local rc=0
  dk exec "$CONTAINER_NAME" curl -s -m 4 -o /dev/null "http://$1:80" || rc=$?
  if [ "$rc" -eq 28 ]; then info "OK: $2 ($1) bloqueado"
  else warn "$2 ($1) parece ALCANZABLE (curl rc=$rc). Revisa las reglas."; fi
}
if dk ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
  gw="$(ip route show default | awk '{print $3; exit}')"
  [ -n "${gw:-}" ] && check_blocked "$gw" "Router/LAN"
  bridge_gw="$(dk network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "$NETWORK_NAME")"
  [ -n "${bridge_gw:-}" ] && check_blocked "$bridge_gw" "Host (gateway Docker)"
  dk exec "$CONTAINER_NAME" curl -s -m 8 -o /dev/null https://example.com \
    && info "OK: internet accesible" || warn "El sandbox no llega a internet."
fi
