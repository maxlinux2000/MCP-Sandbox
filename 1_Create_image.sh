#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

info "Construyendo la imagen '$IMAGE_NAME'..."
dk build -t "$IMAGE_NAME" "$SCRIPT_DIR"
