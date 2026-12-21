#!/usr/bin/env python3
"""Art-Net -> Enttec DMX USB Pro bridge for the ESP32-C3 DMX node."""

import argparse
import glob
import select
import socket
import sys
import time

try:
    import serial
    from serial.tools import list_ports
    SerialException = serial.SerialException
except ImportError:
    serial = None
    list_ports = None

    class SerialException(Exception):
        pass

ARTNET_PORT = 6454
ARTNET_ID = b"Art-Net\x00"
OP_DMX = 0x5000
DMX_CHANNELS = 512


class PosixSerial:
    """Dependency-free serial writer for POSIX (used when pyserial is absent)."""

    def __init__(self, port: str):
        import os
        import tty

        self.os = os
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        try:
            tty.setraw(self.fd)
        except Exception:
            pass

    def write(self, data: bytes) -> int:
        view = memoryview(data)
        total = len(data)
        while view:
            _, w, _ = select.select([], [self.fd], [], 1.0)
            if not w:
                raise TimeoutError("serial write timeout")
            n = self.os.write(self.fd, view)
            view = view[n:]
        return total

    def close(self) -> None:
        self.os.close(self.fd)


def build_enttec_frame(channels: bytes) -> bytes:
    payload = b"\x00" + channels[:DMX_CHANNELS].ljust(DMX_CHANNELS, b"\x00")
    return b"\x7e\x06" + len(payload).to_bytes(2, "little") + payload + b"\xe7"


def parse_artnet(packet: bytes):
    if len(packet) < 18 or packet[:8] != ARTNET_ID:
        return None
    if int.from_bytes(packet[8:10], "little") != OP_DMX:
        return None
    universe = ((packet[15] & 0x7F) << 8) | packet[14]
    length = (packet[16] << 8) | packet[17]
    if length < 1 or len(packet) < 18 + length:
        return None
    return universe, packet[18:18 + length]


def open_serial(port: str, baud: int):
    if serial is not None:
        return serial.Serial(port, baudrate=baud, timeout=0, write_timeout=1)
    return PosixSerial(port)


def main() -> int:
    ap = argparse.ArgumentParser(description="Art-Net to Enttec DMX USB Pro bridge")
    ap.add_argument("port", nargs="?", help="serial port (e.g. /dev/ttyACM0 or COM5)")
    ap.add_argument("-u", "--universe", type=int, default=0,
                    help="Art-Net port address to forward (default 0)")
    ap.add_argument("-b", "--bind", default="0.0.0.0",
                    help="local address to listen on (default 0.0.0.0)")
    ap.add_argument("--udp-port", type=int, default=ARTNET_PORT)
    ap.add_argument("--baud", type=int, default=115200,
                    help="serial baud (ignored by USB CDC; default 115200)")
    ap.add_argument("-l", "--list", action="store_true", help="list serial ports and exit")
    ap.add_argument("-v", "--verbose", action="store_true", help="log received Art-Net packets")
    args = ap.parse_args()

    if args.list:
        if list_ports is not None:
            for p in sorted(list_ports.comports(), key=lambda p: p.device):
                print(f"{p.device}\t{p.description}")
        else:
            for p in sorted(glob.glob("/dev/ttyACM*") + glob.glob("/dev/ttyUSB*")):
                print(f"{p}\tserial")
        return 0
    if not args.port:
        ap.error("serial port required (or use --list)")
    if not 0 <= args.universe <= 32767:
        ap.error("universe must be 0..32767")

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if hasattr(socket, "SO_REUSEPORT"):
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        except OSError:
            pass
    sock.bind((args.bind, args.udp_port))

    ser = None
    last_err = 0.0
    print(f"Art-Net :{args.udp_port} universe {args.universe} -> {args.port}",
          file=sys.stderr, flush=True)
    while True:
        packet, _ = sock.recvfrom(2048)
        parsed = parse_artnet(packet)
        if parsed is None:
            continue
        universe, channels = parsed
        if args.verbose:
            print(f"ArtDmx universe={universe} len={len(channels)} nonzero={sum(1 for c in channels if c)}", file=sys.stderr, flush=True)
        if universe != args.universe:
            continue
        frame = build_enttec_frame(channels)
        if ser is None:
            try:
                ser = open_serial(args.port, args.baud)
                last_err = 0.0
            except (SerialException, OSError) as exc:
                now = time.monotonic()
                if now - last_err > 5.0:
                    print(f"serial open failed: {exc}", file=sys.stderr, flush=True)
                    last_err = now
                continue
        try:
            ser.write(frame)
        except (SerialException, OSError) as exc:
            print(f"serial write failed: {exc}", file=sys.stderr, flush=True)
            try:
                ser.close()
            except Exception:
                pass
            ser = None


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(0)
