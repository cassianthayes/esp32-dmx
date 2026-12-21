# Bridge Service

| Step | Command |
| --- | --- |
| Copy | `scp bridge/*.py bridge/*.sh sparkle:/tmp/` |
| Install | `ssh -t sparkle 'cd /tmp && ./install-service.sh /dev/ttyACM0 0'` |
| Check | `ssh -t sparkle '/tmp/check-bridge.sh --probe'` |
| Logs | `ssh sparkle 'journalctl -u artnet-bridge -f'` |
| Restart | `ssh sparkle 'sudo systemctl restart artnet-bridge'` |

Service: `artnet-bridge.service` → `/opt/artnet-bridge/artnet_to_enttec.py`
QLC+: Art-Net output → remote IP, universe 0.
