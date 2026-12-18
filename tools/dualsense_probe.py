#!/usr/bin/env python3
"""DualSense Bluetooth jack probe (experimental; not a Core Audio driver).
Usage on macOS:
  python dualsense_probe.py --list
  python dualsense_probe.py --mode compact
  python dualsense_probe.py --mode full
  python dualsense_probe.py --self-test
Requires Python 3, hidapi (pip package), libopus (brew install opus).
Disconnect USB and pair a regular DualSense with macOS first.
Keep headphones off your ears initially. Low test level, 3 seconds by default.
Protocol references (not tested on our Mac):
  https://github.com/Unravl/dualsense-audio-macos/blob/main/src/engine/ds5_protocol.c
  https://github.com/forgerpl/dualsense-neo/blob/main/SPEC.md
  https://github.com/awalol/dualsense-bt-haptics/blob/HEAD/Tools/HeadsetPlayMusic/HeadsetPlayMusic/Program.cs
Compact headset packet (0xD6) is retained only as a negative-control experiment;
there is no known implementation in which it drives the jack.
Full headset packet (0x96 = sized sub-packet 0x16) follows the documented framing.
No mic capture, driver installation, privileges, or system configuration changes.
"""
import argparse
import ctypes as C
import ctypes.util
import math
import os
import struct
import sys
import time
import zlib

VID, PID = 0x054C, 0x0CE6
RATE = 48000
PERIOD = 512 / RATE

def seal(packet):
    struct.pack_into('<I', packet, len(packet)-4,
                     zlib.crc32(b'\xa2' + packet[:-4]))
    return bytes(packet)

def header(report_id, size, seq):
    p = bytearray(size)
    p[0:2] = bytes((report_id, (seq & 15) << 4))
    return p

def config(seq, volume):
    p = header(0x31, 78, seq)
    p[2] = 0x10
    p[3] = 0xB0  # allow headphone volume, speaker volume and audio routing
    p[4] = 0x82  # audio_control2 + power-save control are valid
    p[7] = volume
    p[8] = 0     # internal speaker off
    p[10] = 0    # L-R-X output path
    p[12] = 0x10 # mute the microphone; this probe never captures it
    p[40] = 0    # no speaker preamp boost
    return seal(p)

def full(seq, counter, frame):
    assert len(frame) == 200
    p = header(0x35, 334, seq)
    p[2:13] = bytes((0x91, 7, 0xFE, 0, 0, 0, 0, 0xFF,
                      counter & 255, 0x96, 200))
    p[13:213] = frame
    return seal(p)

def combo(seq, counter, a, b, haptics):
    """Report 0x39: two haptic blocks plus two headset Opus frames."""
    assert len(a) == len(b) == 200 and len(haptics) == 128
    p = header(0x39, 547, seq)
    p[2:12] = bytes((0x91, 6, 0x7E, 48, 48, 48, 48,
                     counter & 255, 0xD2, 64))
    p[12:140] = haptics
    p[140:142] = bytes((0xD6, 200))
    p[142:342], p[342:542] = a, b
    return seal(p)

def compact(seq, counter, a, b):
    assert len(a) == len(b) == 31
    p = header(0x31, 78, seq)
    p[2:12] = bytes((0x91, 6, 0x7E, 48, 48, 48, 48,
                      counter & 255, 0xD6, 31))
    p[12:43], p[43:74] = a, b
    return seal(p)

class Opus:
    def __init__(self, nbytes):
        candidates = [os.getenv('OPUS_LIB'), '/opt/homebrew/opt/opus/lib/libopus.dylib',
                      '/usr/local/opt/opus/lib/libopus.dylib', ctypes.util.find_library('opus')]
        for path in filter(None, candidates):
            try:
                self.lib = C.CDLL(path)
                break
            except OSError:
                pass
        else:
            raise RuntimeError('libopus no encontrada: brew install opus')
        l = self.lib
        l.opus_encoder_create.argtypes = [C.c_int32, C.c_int, C.c_int, C.POINTER(C.c_int)]
        l.opus_encoder_create.restype = C.c_void_p
        # macOS ARM64: fixed arguments of variadic C functions must be declared.
        l.opus_encoder_ctl.argtypes = [C.c_void_p, C.c_int]
        l.opus_encoder_ctl.restype = C.c_int
        l.opus_encode_float.argtypes = [C.c_void_p, C.POINTER(C.c_float), C.c_int,
                                        C.POINTER(C.c_ubyte), C.c_int32]
        l.opus_encode_float.restype = C.c_int32
        l.opus_encoder_destroy.argtypes = [C.c_void_p]
        l.opus_encoder_destroy.restype = None
        err = C.c_int()
        self.enc = l.opus_encoder_create(RATE, 2, 2049, C.byref(err))
        if not self.enc or err.value:
            raise RuntimeError(f'opus_encoder_create: {err.value}')
        self.nbytes = nbytes
        try:
            for request, value in [(4002, nbytes*800), (4006, 0), (4040, 5003)]:
                ret = l.opus_encoder_ctl(self.enc, request, C.c_int(value))
                if ret != 0:
                    raise RuntimeError(f'Opus ctl {request}: {ret}')
        except BaseException:
            self.close()
            raise

    def encode(self, samples):
        pcm = (C.c_float * 960)(*samples)
        out = (C.c_ubyte * self.nbytes)()
        n = self.lib.opus_encode_float(self.enc, pcm, 480, out, self.nbytes)
        if n != self.nbytes:
            raise RuntimeError(f'Opus produjo {n} bytes; se esperaban {self.nbytes}')
        return bytes(out)

    def close(self):
        if self.enc:
            self.lib.opus_encoder_destroy(self.enc)
            self.enc = None

def pcm(frame, total, pattern='alternate'):
    # 480 samples span the measured 10.667 ms playback interval.
    # Alternate left/right every 0.5 s, with soft attack/release.
    data = []
    for i in range(480):
        t = (frame + i/480) * PERIOD
        edge = max(0., min(1., t/.04, (total-t)/.04))
        slot = int(t*2)
        local = t - slot*.5
        envelope = edge * max(0., min(1., local/.02, (.5-local)/.02))
        v = .04 * envelope * math.sin(2*math.pi*440*t)
        if pattern == 'both':
            data.extend((v, v))
        else:
            data.extend((v if slot%2 == 0 else 0., v if slot%2 else 0.))
    return data

def haptic_pcm(frame, amplitude):
    """Two 32-sample stereo s8 blocks (64 frames total) at 3 kHz."""
    out = bytearray()
    start = frame * 32
    for i in range(64):
        v = round(amplitude * math.sin(2 * math.pi * 70 * (start + i) / 3000))
        out.extend((v & 255, v & 255))
    return bytes(out)

def check_crc(p):
    assert struct.unpack_from('<I', p, len(p)-4)[0] == zlib.crc32(b'\xa2'+p[:-4])

def self_test():
    p = config(0, 12)
    assert len(p) == 78 and p[7] == 12 and p[3] & 16 and p[10] == 0
    check_crc(p)
    for n in (31, 200):
        enc = Opus(n)
        try:
            a = enc.encode(pcm(0, 3))
            b = enc.encode(pcm(1, 3))
            p = compact(17, 2, a, b) if n == 31 else full(17, 1, a)
            assert p[1] == 0x10
            assert len(p) == (78 if n == 31 else 334)
            assert (p[10:12] == b'\xd6\x1f' if n == 31 else p[11:13] == b'\x96\xc8')
            check_crc(p)
        finally:
            enc.close()
    enc = Opus(200)
    try:
        a = enc.encode(pcm(0, 3, 'both'))
        b = enc.encode(pcm(1, 3, 'both'))
        p = combo(1, 2, a, b, haptic_pcm(0, 18))
        assert len(p) == 547 and p[10:12] == b'\xd2\x40'
        assert p[140:142] == b'\xd6\xc8'
        check_crc(p)
    finally:
        enc.close()
    print('OK: libopus, tamaños de frames, cabeceras y CRC. Sin prueba física.')

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--list', action='store_true')
    ap.add_argument('--self-test', action='store_true')
    ap.add_argument('--mode', choices=['compact','full','combo'], default='compact')
    ap.add_argument('--index', type=int, help='índice de la lista, si hay varios HID')
    ap.add_argument('--seconds', type=float, default=3)
    ap.add_argument('--volume', type=int, default=12, help='volumen físico, 1 a 127')
    ap.add_argument('--pattern', choices=['alternate','both'], default='alternate',
                    help='tono alternado L/R o simultáneo en ambos canales')
    ap.add_argument('--haptics', type=int, default=18,
                    help='amplitud háptica s8 para modo combo, 0 a 40')
    args = ap.parse_args()
    if args.self_test:
        self_test()
        return
    if sys.platform != 'darwin':
        raise RuntimeError('Prueba HID destinada a macOS; use --self-test aquí.')
    import hid
    devices = hid.enumerate(VID, PID)
    # Bus type 1=USB, 2=Bluetooth (HIDAPI); older versions may omit it.
    devices = [d for d in devices if d.get('bus_type', 0) in (0, 2, None)]
    for i,d in enumerate(devices):
        print(f"{i}: {d.get('product_string')} bus={d.get('bus_type','?')} usage={d.get('usage_page')}/{d.get('usage')}")
    if args.list:
        return
    if not devices:
        raise RuntimeError('No hay DualSense Bluetooth visible. Emparejalo y desconectá USB.')
    if not 0.5 <= args.seconds <= 15 or not 1 <= args.volume <= 127 or not 0 <= args.haptics <= 40:
        ap.error('Usá 0.5–15 segundos, volumen físico 1–127 y hápticos 0–40.')
    if args.index is None:
        preferred = [i for i,d in enumerate(devices) if d.get('usage_page') == 1 and d.get('usage') == 5]
        if len(preferred) == 1:
            idx = preferred[0]
        elif len(devices) == 1:
            idx = 0
        else:
            raise RuntimeError('Hay varias interfaces. Elegí --index N (gamepad: usage 1/5).')
    else:
        idx = args.index
    if not 0 <= idx < len(devices):
        ap.error('Índice inválido.')
    enc = Opus(31 if args.mode == 'compact' else 200)
    dev = hid.device()
    opened = False
    seq, counter, sent, late = 0, 0, 0, 0
    per_report = 2 if args.mode in ('compact', 'combo') else 1
    def write(p):
        n = dev.write(p)
        if n != len(p):
            raise RuntimeError(f'HID write devolvió {n}, esperado {len(p)} (report 0x{p[0]:02X})')
    try:
        dev.open_path(devices[idx]['path'])
        opened = True
        # Reading calibration switches a Bluetooth DualSense from its short
        # compatibility reports to the full report set.  It is read-only.
        try:
            calibration = dev.get_feature_report(0x05, 41)
            print(f'Reporte de calibración 0x05 leído: {len(calibration)} bytes.')
        except Exception as e:
            print(f'Aviso: no pude leer calibración 0x05 ({e}).', file=sys.stderr)
        print('Conectá el jack; auriculares fuera de los oídos al iniciar. Desconectá todo cable USB.')
        print(f'Modo {args.mode}, volumen físico {args.volume}/127, patrón {args.pattern}. Enviando tono...')
        write(config(seq, args.volume)); seq += 1
        time.sleep(.10)
        start = time.monotonic()
        frames = math.ceil(args.seconds / (PERIOD*per_report))*per_report
        for f in range(0, frames, per_report):
            a = enc.encode(pcm(f,args.seconds,args.pattern))
            if args.mode == 'compact':
                b = enc.encode(pcm(f+1,args.seconds,args.pattern))
                counter += 2
                p = compact(seq,counter,a,b)
            elif args.mode == 'combo':
                b = enc.encode(pcm(f+1,args.seconds,args.pattern))
                counter += 2
                p = combo(seq,counter,a,b,haptic_pcm(f,args.haptics))
            else:
                p = full(seq,counter,a)
                counter += 1
            target = start + f*PERIOD
            delay = target - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            elif delay < -.005:
                late += 1
                start -= delay  # don't burst writes to catch up
            before_write = time.monotonic()
            write(p)
            blocked = time.monotonic() - before_write
            if blocked > .020:
                print(f'Aviso: escritura HID tardó {blocked*1000:.1f} ms; enlace Bluetooth limitado.')
            seq += 1
            sent += 1
        time.sleep(.10)
        print(f'Escrituras aceptadas: {sent}; tardías: {late}. Esto NO confirma que llegó audio al jack.')
    finally:
        if opened:
            try:
                write(config(seq,0))
            except Exception as e:
                print(f'No pude silenciar: {e}; apagá el mando si hace falta.',file=sys.stderr)
            dev.close()
        enc.close()
    print('¿Escuchaste tono alternado izquierda/derecha, mono, cortes, o silencio?')

if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        print('\nCancelado.')
        sys.exit(130)
    except Exception as exc:
        print(f'ERROR: {exc}',file=sys.stderr)
        sys.exit(1)
