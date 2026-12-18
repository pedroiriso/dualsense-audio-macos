#!/usr/bin/env python3
"""Minimal non-exclusive HID writer for the DualSense audio engine.

The native daemon sends complete, CRC-sealed reports as Unix datagrams.  This
process uses the prebuilt HIDAPI module that was verified to deliver report
0x35 on this Mac.  It performs no encoding, routing, timing, or Core Audio work.
"""
import ctypes
import os
import signal
import socket
import sys
import time

import hid

VID, PID = 0x054C, 0x0CE6
SOCKET_PATH = "/tmp/com.psgrok.DualSenseAudio.hid.sock"
MAX_REPORT = 1024


def gamepad_path():
    devices = hid.enumerate(VID, PID)
    preferred = [d for d in devices if d.get("usage_page") == 1 and d.get("usage") == 5]
    candidates = preferred or devices
    if not candidates:
        raise RuntimeError("DualSense Bluetooth no encontrado")
    return candidates[0]["path"]


def open_device():
    dev = hid.device()
    dev.open_path(gamepad_path())
    try:
        dev.get_feature_report(0x05, 41)
    except OSError as exc:
        print(f"bridge: calibration read warning: {exc}", file=sys.stderr, flush=True)
    return dev


def main():
    # Keep macOS' controller stack attached so buttons, haptics and triggers
    # remain available to other clients.
    module = ctypes.CDLL(hid.__file__)
    module.hid_darwin_set_open_exclusive.argtypes = [ctypes.c_int]
    module.hid_darwin_set_open_exclusive(0)

    dev = open_device()
    try:
        try:
            os.unlink(SOCKET_PATH)
        except FileNotFoundError:
            pass
        server = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        server.bind(SOCKET_PATH)
        os.chmod(SOCKET_PATH, 0o666)
        print(f"bridge: ready at {SOCKET_PATH}", flush=True)

        stopping = False
        def stop(_signum, _frame):
            nonlocal stopping
            stopping = True
            server.close()
        signal.signal(signal.SIGINT, stop)
        signal.signal(signal.SIGTERM, stop)

        count = 0
        while not stopping:
            try:
                report = server.recv(MAX_REPORT)
            except OSError:
                if stopping:
                    break
                raise
            if len(report) < 5 or report[0] not in (0x31, 0x32, 0x35):
                print(f"bridge: rejected malformed report ({len(report)} bytes)", file=sys.stderr, flush=True)
                continue
            written = dev.write(report)
            if written != len(report):
                # Bluetooth can invalidate an otherwise live HID handle. Keep
                # the socket and report stream alive, reopen non-exclusively,
                # then retry the interrupted report once.
                print(f"bridge: HID write returned {written}; reopening", file=sys.stderr, flush=True)
                dev.close()
                attempts = 0
                while True:
                    try:
                        time.sleep(0.25)
                        dev = open_device()
                        break
                    except OSError as exc:
                        attempts += 1
                        if attempts == 1 or attempts % 20 == 0:
                            print(f"bridge: reopen pending ({attempts}): {exc}", file=sys.stderr, flush=True)
                written = dev.write(report)
                if written != len(report):
                    raise RuntimeError(f"HID retry returned {written}, expected {len(report)}")
            count += 1
            if count % 1000 == 0:
                print(f"bridge: {count} reports written", flush=True)
    finally:
        dev.close()
        try:
            os.unlink(SOCKET_PATH)
        except FileNotFoundError:
            pass


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except Exception as exc:
        print(f"bridge: ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
