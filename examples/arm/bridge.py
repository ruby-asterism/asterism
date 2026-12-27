#!/usr/bin/env python3
"""The arm's serial port over TCP, for real.rb. Runs on the arm's computer.

    python3 bridge.py --listen 192.0.2.10 [--port 9000] [--serial /dev/ttyTHS1] [--baud 1000000]

Python 3.6 or newer and pyserial. --listen has no default: whoever reaches
the port can move the arm, there is no password. Give the address of the
network only your own PC is on, or 127.0.0.1 and an SSH tunnel.

One client at a time; another one is closed at once. The arm is told to stop
when the client goes away, when it says nothing for --idle seconds (real.rb
asks many times a second) and when this program ends. Only whole frames
(FE FE length ... FA) go to the arm, so a client cut off in the middle of one
cannot swallow the stop.
"""
import argparse
import select
import signal
import socket
import sys
import time

import serial

STOP = bytes([0xFE, 0xFE, 0x02, 0x29, 0xFA])
LONGEST = 64


def log(text):
    print("%s %s" % (time.strftime("%H:%M:%S"), text))
    sys.stdout.flush()


def whole_frames(buf):
    """Takes the whole frames out of buf (a bytearray) and drops the noise."""
    out = b""
    while len(buf) >= 3:
        size = 3 + buf[2]
        if buf[0] != 0xFE or buf[1] != 0xFE or not 2 <= buf[2] <= LONGEST:
            del buf[0]
        elif len(buf) < size:
            break
        elif buf[size - 1] != 0xFA:
            del buf[0]
        else:
            out += bytes(buf[:size])
            del buf[:size]
    return out


def stop_arm(port, why):
    # The arm drops a frame that comes while it is busy with the one before:
    # the first of these may be lost, the others come after a pause.
    log("stop: %s" % why)
    try:
        for _ in range(3):
            port.write(STOP)
            port.flush()
            time.sleep(0.06)
    except OSError as e:  # serial.SerialException is one
        log("THE STOP DID NOT GO OUT, the serial port failed: %s" % e)
        sys.exit(1)


def serve(client, server, port, idle):
    """Passes bytes both ways until the client is gone; returns why."""
    buf = bytearray()
    heard = time.monotonic()
    while True:
        ready, _, _ = select.select([client, server, port], [], [], 0.1)
        if server in ready:
            other, address = server.accept()
            other.close()
            log("refused %s: one client at a time" % address[0])
        if port in ready:
            data = port.read(port.in_waiting or 1)
            if data:
                client.sendall(data)
        if client in ready:
            data = client.recv(4096)
            if not data:
                return "the client closed the connection"
            heard = time.monotonic()
            buf += data
            frames = whole_frames(buf)
            if frames:
                port.write(frames)
        if time.monotonic() - heard > idle:
            return "nothing from the client for %.1f s" % idle


def main():
    ap = argparse.ArgumentParser(description="The arm's serial port over TCP, for real.rb")
    ap.add_argument("--listen", required=True, metavar="ADDRESS", help="the address to listen on")
    ap.add_argument("--port", type=int, default=9000)
    ap.add_argument("--serial", default="/dev/ttyTHS1", metavar="DEVICE")
    ap.add_argument("--baud", type=int, default=1000000, help="1000000, or 115200 for some versions")
    ap.add_argument("--idle", type=float, default=1.0, help="seconds of silence that count as gone")
    opt = ap.parse_args()

    port = serial.Serial(opt.serial, opt.baud, timeout=0, write_timeout=1)
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((opt.listen, opt.port))
    server.listen(1)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    log("%s at %d baud on %s:%d" % (opt.serial, opt.baud, opt.listen, opt.port))
    try:
        while True:
            client, address = server.accept()
            client.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            client.settimeout(1.0)
            log("client %s" % address[0])
            port.reset_input_buffer()
            why = "the bridge ends"
            try:
                why = serve(client, server, port, opt.idle)
            except (OSError, socket.timeout) as e:
                why = "the connection failed: %s" % e
            finally:
                stop_arm(port, why)
                client.close()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
