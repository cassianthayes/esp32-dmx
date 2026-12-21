#!/usr/bin/env bash
# Installs and starts the Art-Net -> Enttec bridge as a systemd service.
# Usage: ./install-service.sh [serial-port] [artnet-universe]
set -euo pipefail

PORT="${1:-/dev/ttyACM0}"
UNIVERSE="${2:-0}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="/opt/artnet-bridge"
UNIT="/etc/systemd/system/artnet-bridge.service"
PYTHON="$(command -v python3)"
SUDO=""
if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; fi

$SUDO install -d "$DEST"
$SUDO install -m 0644 "$HERE/artnet_to_enttec.py" "$DEST/artnet_to_enttec.py"

$SUDO tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=Art-Net to Enttec DMX USB bridge
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$PYTHON $DEST/artnet_to_enttec.py $PORT -u $UNIVERSE
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

$SUDO systemctl daemon-reload
$SUDO systemctl enable artnet-bridge.service
$SUDO systemctl restart artnet-bridge.service
$SUDO systemctl --no-pager --lines=5 status artnet-bridge.service
