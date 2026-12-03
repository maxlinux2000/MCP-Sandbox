#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# 1. Carpeta de persistencia en el host (propiedad de tu usuario)
info "Preparando $WORKSPACE_HOST..."
sudo mkdir -p "$WORKSPACE_HOST"
sudo chown "$(id -u):$(id -g)" "$WORKSPACE_HOST"

# 2. Eliminar el contenedor previo (antes que la red, para poder borrarla)
dk rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

# 3. Red Docker dedicada con subred fija
if dk network inspect "$NETWORK_NAME" >/dev/null 2>&1; then
  current="$(dk network inspect -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}' "$NETWORK_NAME")"
  if [ "$current" != "$NETWORK_SUBNET" ]; then
    info "Recreando la red '$NETWORK_NAME' ($current -> $NETWORK_SUBNET)..."
    dk network rm "$NETWORK_NAME" >/dev/null || die "No se pudo borrar la red '$NETWORK_NAME'."
    dk network create --subnet "$NETWORK_SUBNET" "$NETWORK_NAME" >/dev/null
  fi
else
  info "Creando la red '$NETWORK_NAME' ($NETWORK_SUBNET)..."
  dk network create --subnet "$NETWORK_SUBNET" "$NETWORK_NAME" >/dev/null \
    || die "No se pudo crear la red. ¿Solapa la subred? Prueba: NETWORK_SUBNET=172.31.0.0/24 bash $0"
fi

# 4. Contenedor: root dentro, pero sin capabilities peligrosas, con límites de recursos
#    y sin acceso a la LAN (ver 4_Setup_Firewall.sh).
info "Lanzando el contenedor '$CONTAINER_NAME'..."
dk run -d --name "$CONTAINER_NAME" \
  --init \
  --restart unless-stopped \
  --network "$NETWORK_NAME" \
  --dns 1.1.1.1 --dns 1.0.0.1 \
  --memory 2g --cpus 2 --pids-limit 512 --shm-size 512m \
  --cap-drop ALL \
  --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add FSETID \
  --cap-add KILL --cap-add SETGID --cap-add SETUID --cap-add SETFCAP \
  --cap-add SYS_CHROOT --cap-add NET_BIND_SERVICE \
  --security-opt no-new-privileges \
  --sysctl 'net.ipv4.ping_group_range=0 2147483647' \
  -v "$WORKSPACE_HOST":/workspace \
  "$IMAGE_NAME" >/dev/null

sleep 1
dk exec "$CONTAINER_NAME" bash -c 'echo "Usuario: $(whoami)"; curl -sS -m 8 -o /dev/null -w "Internet: HTTP %{http_code}\n" https://example.com; ping -c1 -W3 1.1.1.1 >/dev/null && echo "Ping: OK"' \
  || warn "El contenedor arrancó pero no pudo comprobar internet."

