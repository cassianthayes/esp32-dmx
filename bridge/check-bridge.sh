#!/usr/bin/env bash
# Verifies the installed artnet-bridge service, ESP32 link, and Art-Net input.
# Usage: ./check-bridge.sh [--probe]
set -uo pipefail

UNIT="artnet-bridge.service"
if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi
if ! systemctl is-active --quiet "$UNIT"; then
  echo "[FAIL] $UNIT is not active"
  systemctl --no-pager --lines=10 status "$UNIT" 2>&1 || true
  exit 1
fi
PID="$(systemctl show -p MainPID --value "$UNIT")"
echo "[ OK ] $UNIT active (pid $PID)"
exec python3 - "$PID" "$@" <<'PY'
import os, select, socket, struct, sys, time, tty

pid = int(sys.argv[1])
probe = "--probe" in sys.argv[2:]
fails = 0

if not os.path.isdir(f"/proc/{pid}"):
    print(f"[FAIL] process {pid} not found")
    sys.exit(1)

argv = [a.decode(errors="replace") for a in open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0") if a]
try:
    i = next(k for k, a in enumerate(argv) if a.endswith("artnet_to_enttec.py"))
except StopIteration:
    print("[FAIL] unexpected service command line:", " ".join(argv))
    sys.exit(1)

port = None
universe = 0
j = i + 1
while j < len(argv):
    a = argv[j]
    if a in ("-u", "--universe") and j + 1 < len(argv):
        universe = int(argv[j + 1]); j += 2
    elif a.startswith("--universe="):
        universe = int(a.split("=", 1)[1]); j += 1
    elif a in ("-b", "--bind", "--udp-port", "--baud") and j + 1 < len(argv):
        j += 2
    elif a.startswith("-"):
        j += 1
    else:
        if port is None:
            port = a
        j += 1
if not port:
    port = "/dev/ttyACM0"
print(f"[INFO] serial {port}, Art-Net universe {universe}")


def wchar(p):
    try:
        for line in open(f"/proc/{p}/io"):
            if line.startswith("wchar:"):
                return int(line.split()[1])
    except OSError:
        return None
    return None


def has_port_open(p, dev):
    rp = os.path.realpath(dev)
    try:
        for fd in os.listdir(f"/proc/{p}/fd"):
            try:
                if os.path.realpath(f"/proc/{p}/fd/{fd}") == rp:
                    return True
            except OSError:
                pass
    except OSError:
        pass
    return False


def handshake(dev):
    try:
        fd = os.open(dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError as exc:
        return False, f"cannot open {dev}: {exc}"
    try:
        try:
            tty.setraw(fd)
        except Exception:
            pass
        os.write(fd, bytes([0x7E, 0x0A, 0x00, 0x00, 0xE7]))
        buf = b""
        end = time.time() + 0.6
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.05)
            if not r:
                continue
            try:
                chunk = os.read(fd, 64)
            except BlockingIOError:
                continue
            buf += chunk
            start = buf.find(b"\x7e\x0a\x04\x00")
            if start != -1 and len(buf) >= start + 9:
                break
        start = buf.find(b"\x7e\x0a\x04\x00")
        if start != -1 and len(buf) >= start + 9 and buf[start + 8] == 0xE7:
            return True, buf[start:start + 9].hex()
        return False, f"unexpected reply: {buf.hex() or '(none)'}"
    finally:
        os.close(fd)


if os.path.exists(port):
    print(f"[ OK ] serial device present: {port}")
else:
    print(f"[FAIL] serial device missing: {port}")
    fails += 1

if os.path.exists(port):
    ok, info = handshake(port)
    if ok:
        print(f"[ OK ] ESP32 firmware responds ({info})")
    else:
        print(f"[FAIL] ESP32 handshake failed: {info}")
        fails += 1

before = wchar(pid)
traffic = 0
deadline = time.time() + 3.0
while time.time() < deadline:
    time.sleep(0.2)
    cur = wchar(pid)
    if before is not None and cur is not None and cur - before >= 518:
        traffic = cur - before
        break

if traffic:
    print(f"[ OK ] Art-Net reaching bridge (serial bytes written: {traffic})")
elif probe:
    sub = universe & 0xFF
    net = (universe >> 8) & 0x7F
    pkt = (b"Art-Net\x00" + struct.pack("<H", 0x5000)
           + bytes([0, 14, 0, 0, sub, net]) + struct.pack(">H", 512) + bytes(512))
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.sendto(pkt, ("127.0.0.1", 6454))
    deadline = time.time() + 2.0
    while time.time() < deadline:
        time.sleep(0.2)
        cur = wchar(pid)
        if before is not None and cur is not None and cur - before >= 518:
            traffic = cur - before
            break
    if traffic:
        print(f"[ OK ] Art-Net probe forwarded (serial bytes written: {traffic})")
    else:
        print("[FAIL] Art-Net probe not forwarded (UDP 6454 not reaching bridge)")
        fails += 1
else:
    print("[WARN] no Art-Net traffic in 3 s (QLC+ idle or not reaching this host); rerun with --probe")
    fails += 1

if os.path.exists(port) and has_port_open(pid, port):
    print(f"[ OK ] bridge has {port} open")
else:
    print(f"[FAIL] bridge has not opened {port}")
    fails += 1

if fails:
    print(f"[FAIL] {fails} check(s) failed")
    sys.exit(1)
print("[ OK ] all checks passed")
PY
