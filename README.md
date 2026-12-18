# DualSense Audio for macOS

Use a PS5 DualSense controller's **built-in speaker and microphone** on a Mac over Bluetooth.

The driver adds two sound devices that show up whenever the controller is connected:

- **DualSense Speaker**: an output device. Pick it in System Settings → Sound, or in any app.
- **DualSense Microphone**: an input device for Voice Memos, voice chat, dictation and other apps.

macOS has no built-in support for the DualSense's speaker or microphone over Bluetooth. This project talks to the
controller's Bluetooth audio protocol directly.

Tested on macOS 26.6 (Apple silicon) with a retail DualSense. Not affiliated with or endorsed by Sony.

## Before you start: the microphone needs Game Mode

macOS normally gives game controllers too little Bluetooth bandwidth for the microphone, so about half of the
audio is lost and speech is unintelligible. The speaker isn't affected.

The mic is clear while macOS **Game Mode** is on. Game Mode turns on by itself while a fullscreen game is in front.
To use the mic outside games, turn Game Mode on with Apple's `gamepolicyctl` tool, which comes with
[Xcode](https://apps.apple.com/app/xcode/id497799835):

```sh
# Force Game Mode on
/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl game-mode set on

# Back to normal (automatic)
/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl game-mode set auto
```

Forced Game Mode applies to the whole Mac: it gives background tasks lower priority and doubles the Bluetooth
sampling rate for controllers and AirPods. Set it back to `auto` when you're done.

## Requirements

- A Mac with Apple silicon, running macOS 26 or later
- A DualSense controller (not DualSense Edge)
- Xcode command line tools, [Homebrew](https://brew.sh), and Homebrew's `opus`, `cmake` and `ninja` packages
- An administrator password, to install the driver

## Install

**1. Pair the controller.** With the controller off, hold the **Create** button and the **PS** button together
until the light bar flashes. Then connect "DualSense Wireless Controller" in System Settings → Bluetooth.

**2. Install the build tools** (skip the parts you already have):

```sh
xcode-select --install
brew install opus cmake ninja
```

**3. Build and install.** Run these in Terminal:

```sh
git clone https://github.com/Unravl/dualsense-audio-macos.git
cd dualsense-audio-macos
cmake -S . -B build -G Ninja
cmake --build build
sudo ./scripts/install.sh
```

Installing restarts Core Audio, which briefly interrupts any sound playing on the Mac. When it finishes,
**DualSense Speaker** and **DualSense Microphone** appear in System Settings → Sound whenever the controller is
connected.

Run `install.sh` with `sudo` from Terminal. If it's started another way, such as an AppleScript administrator
prompt, macOS may block it from reading the build folder when that folder is in a protected location like
`~/Documents`.

## Uninstall

From the cloned folder:

```sh
sudo ./scripts/uninstall.sh
```

This removes the driver and the helper service, and releases the controller. Both scripts are safe to run more
than once.

## Using it

- Select **DualSense Speaker** or **DualSense Microphone** in System Settings → Sound, or in an app's own audio
  settings. The devices disappear when the controller disconnects and come back when it reconnects.
- The speaker plays at the controller's maximum volume plus a small boost. Use the normal macOS volume keys or
  slider to turn it down.
- **While an app is recording from the DualSense Microphone, the controller's buttons don't reach games or other
  apps.** The driver takes the controller exclusively for as long as the mic is recording. Without this, other apps
  misread the microphone data as random button presses, stick movement and touchpad clicks, which can move and
  click your mouse cursor. The controller works normally again as soon as recording stops.

## Limits

- **Speaker:** mono (the controller has one speaker), at low bitrate (about 25 kbps Opus). Every audio packet has
  to fit within the small Bluetooth packets macOS allows for game controllers.
- **Microphone:** clear only while Game Mode is on (see above). Otherwise about half of the audio is lost.
- One controller at a time, Bluetooth only. A USB-connected DualSense already works as a normal USB audio
  device without this driver.

## Experimental 3.5 mm headset work

The compact 78-byte speaker stream is not a headset stream.  Changing its
audio sub-packet byte from `0xD3` to `0xD6` has not produced jack output and is
kept only as a negative control in `tools/dualsense_probe.py`.

Known working headset implementations use a sized `0x16` sub-packet
(`0x96`, length 200), containing a 200-byte stereo Opus frame, normally inside
the declared 334-byte HID report `0x35`.  The control report must also set
`AllowHeadphoneVolume` (`valid_flag0` bit 4), a non-zero headphone volume, and
the `L-R-X` stereo output path.  Bluetooth output CRC is standard reflected
CRC-32 over a synthetic leading byte `0xA2` plus the report except its trailing
four CRC bytes, stored little-endian.

On this Mac, the controller currently appears as Bluetooth type `Gamepad` and
macOS places its ACL link in sniff/power-saving mode.  Measurements from the
reference macOS implementation put that path near 10 KB/s, below the roughly
31 KB/s required by one 334-byte headset frame every 10.667 ms.  A successful
HID write only confirms queueing, not delivery to the controller; long writes
or accepted packets therefore do not establish working audio.

The controller consumes each nominal 480-sample Opus frame over approximately
10.667 ms (an effective 45 kHz DAC clock).  Production playback must resample
48 kHz Core Audio input to 45 kHz before encoding, and pace frames at
`480/45000` seconds.  The probe uses a generated tone and reports HID write
latency; it does not install a driver, use `sudo`, change SIP, or modify macOS
preferences.

Safety and backups for the current experiment:

- Original protocol source: `src/engine/ds5_protocol.c.bak`.
- Probe backup before the calibrated full-report changes:
  the original probe backup (created during the investigation).
- No privileged command or internal Bluetooth preference change has been run.

### Hardware result — 2026-12-18

Verified on the connected regular DualSense (`054C:0CE6`) over Bluetooth on an
Apple-silicon Mac:

- `tools/dualsense_probe.py --mode full --seconds 0.75 --volume 80 --pattern both`
  produced an audible 440 Hz tone correctly in both sides of headphones connected
  to the controller's 3.5 mm jack.
- Lower-volume runs at `8/127` were inaudible; a run at `64/127` was first heard
  on the right side. Sending identical PCM to both Opus channels at `80/127`
  confirmed working stereo output.
- The calibration feature report `0x05` returned 41 bytes before streaming.
- All 71 HID writes were accepted, but individual 334-byte writes commonly
  blocked for roughly 75–150 ms instead of the required 10.667 ms. The short
  tone proves framing, CRC, codec and jack routing; it does not yet prove
  sustainable real-time playback.

### USB loopback measurements — 2026-12-18

The controller headphone output was connected to a GeneralPlus USB audio input
and captured at 48 kHz mono. Silence was detected at `-35 dBFS` with a minimum
duration of 15 ms:

- Python/hidapi report `0x35` (334 B, one Opus frame): one 131 ms dropout in
  roughly 13.5 seconds of active tone; 1,407 writes, 3 late.
- Python/hidapi report `0x39` (547 B, two Opus frames plus haptics): roughly 30
  dropouts of 15–87 ms over the same test; 704 writes, none late.

This makes `0x35` the preferred transport on this Mac even though it sends more
reports. HID write acceptance and sender deadlines do not predict decoded audio
continuity.

The first native C `0x35` port is not installable yet: IOHID accepts every
334-byte report and the encoded frame is non-zero/valid, but USB loopback sees
silence. The equivalent Python/hidapi packet produces audio immediately. Tests
already matched routing bytes, 100 ms routing delay, session counter reset,
calibration read, gamepad usage selection and maximum report size. The remaining
work is to capture or instrument the effective macOS HID write path and explain
that delivery difference. The currently installed daemon remains the earlier
working `0x39` build until this is resolved.

Follow-up isolated the behavior further:

- Python HIDAPI 0.15 produces `0x35` audio both with its default exclusive open
  and with `hid_darwin_set_open_exclusive(0)` (shared access). Buttons therefore
  do not inherently need to be blocked for stable audio.
- Direct IOKit stayed silent with shared or seized opens, a fresh
  `IOHIDDeviceCreate` handle, the correct Gamepad usage, a scheduled run loop,
  matching routing delay and identical report bytes.
- Vendoring the HIDAPI 0.15 macOS backend into the native helper also stayed
  silent, both alongside and without an active persistent `IOHIDManager`.

The remaining comparison is now binary/build-level: determine why the HIDAPI C
code embedded in `hid.cpython-39-darwin.so` behaves differently from the same
0.15 source compiled by this CMake project.

Binary/toolchain comparison completed:

- The working `hid.cpython-39-darwin.so` reports HIDAPI 0.15.0 and was built
  with deployment target macOS 11.0 and SDK 15.5.
- Rebuilding the same 0.15.0 sdist with the current SDK 27.3 produces a Python
  module that enumerates the controller and accepts all `0x35` writes, but USB
  loopback records silence.
- Compiling the vendored C backend with `-mmacosx-version-min=11.0 -O2` still
  records silence; its Mach-O load command shows minOS 11.0 but SDK 27.3.

The SDK used to compile the Darwin HID backend is therefore the remaining
observed discriminator. A short-term prototype can delegate packet writes to
the known-working prebuilt module. The native release should instead compile
that isolated backend against an archived macOS 15.5 SDK, while the rest of the
driver continues to target the current OS. This does not require disabling SIP.

### Temporary `0x35` bridge validation (2026-12-18)

The short-term prototype is implemented in `scripts/ds5_hid_bridge.py`. The
native engine still owns Core Audio, Opus, CRC, routing and 10.669 ms pacing;
the bridge only forwards complete reports through the verified prebuilt HIDAPI
module, opened non-exclusively so normal controller clients remain attached.

During the first bridge test the USB loopback caught a protocol regression:
the native `0x35` builder still used compact header `0xD6`. Report `0x35`
requires the sized type-`0x16` header `0x96`. After correcting it, loopback
recorded the complete six-second tone. One 116 ms hole was detected in that
short run. This is substantially better than the installed `0x39` baseline,
but music must be measured for a longer interval before treating it as stable.

The bridge remains an interim compatibility component, not the intended final
native backend. The verified Apple Silicon/Python 3.9 HIDAPI extension is
packaged under `third_party/hidapi-prebuilt` and installed beside the helper;
the source tree no longer depends on a virtualenv or anything in Downloads.
`scripts/install.sh` installs it as
`com.psgrok.DualSenseAudio.hidbridge`, starts it before the native helper, and
launchd restarts it after a crash or reboot. The bridge itself keeps its socket
alive and reopens HID after a transient controller disconnect.

Every install saves the previous daemon, HAL driver, plists and bridge (when
present) below `/Library/Application Support/DualSenseAudio/backups`. To return
to the last complete pre-bridge installation:

```sh
sudo ./scripts/restore-backup.sh
```

An explicit backup directory may be passed as the first argument. The verified
`0x39` rollback captured during this investigation is
`/Library/Application Support/DualSenseAudio/backups/20261218-152437`.

To remove the Core Audio devices, native helper and HID bridge completely while
preserving the backups:

```sh
sudo ./scripts/uninstall.sh
```

Uninstalling does not revert the Bluetooth “Car Stereo” classification; that is
a separate per-controller preference and is intentionally left untouched.

## How it works

- `ds5audiod` is a small helper service that launchd runs as root. It owns the controller: it opens the
  DualSense's Bluetooth HID connection, encodes speaker audio and decodes the microphone.
- `DualSenseAudio.driver` is a Core Audio plug-in that publishes the two sound devices. It exchanges audio with
  the helper through shared memory, and control messages over XPC.

They're separate because Core Audio runs plug-ins in a sandbox as the `_coreaudiod` user, and macOS doesn't let
that user open HID devices.

Installed files:

| File | What it is |
| --- | --- |
| `/Library/Audio/Plug-Ins/HAL/DualSenseAudio.driver` | Core Audio plug-in |
| `/Library/Application Support/DualSenseAudio/ds5audiod` | Helper service |
| `/Library/LaunchDaemons/com.psgrok.DualSenseAudio.helper.plist` | launchd job for the helper |

## Troubleshooting

Live logs from the helper, the plug-in and the diagnostic tool:

```sh
log stream --predicate 'subsystem == "com.psgrok.DualSenseAudio"'
```

Check that the helper service is running:

```sh
sudo launchctl print system/com.psgrok.DualSenseAudio.helper
```

`build/ds5audio` is a diagnostic tool that talks to the controller directly, without Core Audio or the helper.
Stop any app using the DualSense devices before running `tone`, `play` or `record`.

| Command | What it does |
| --- | --- |
| `ds5audio status` | Connection state and link statistics. `input_reports_per_sec` is about 67 normally and about 133 with Game Mode on. |
| `ds5audio tone [seconds] [hz]` | Plays a test tone on the controller speaker (default 5 s, 440 Hz). |
| `ds5audio play <file.wav>` | Plays a 48 kHz WAV file (16-bit or float, mono or stereo). |
| `ds5audio record <seconds> <out.wav>` | Records the microphone to a WAV file and prints how much audio was lost. |

While an app records from the DualSense Microphone, the helper holds the controller exclusively, so `ds5audio`
can't open it and `status` reports `connected=no`.

## Credits

The DualSense Bluetooth audio protocol was worked out from these open-source projects:

- [PadForge](https://github.com/hifihedgehog/PadForge)
- [DS5Dongle](https://github.com/awalol/DS5Dongle)
- [LinuxAudio4Dualsense5](https://github.com/GeorgLegato/LinuxAudio4Dualsense5)

Audio is encoded and decoded with [Opus](https://opus-codec.org).

## Menu bar app

Build the native Apple Silicon menu bar app without Xcode:

```sh
./scripts/build-app.sh
```

`DualSense Audio.app` uses system-symbol status icons. When it opens it stores
the current default output and selects `DualSense Headphones` as soon as the
controller is available. Disabling audio or choosing **Salir y restaurar
audio** returns to the stored device. The menu also exposes Sound Settings and
a copyable diagnostic summary. It has no Dock icon and performs no HID or audio
encoding itself; the installed helper and bridge remain idle until Core Audio
opens the DualSense output.

## License

[MIT](LICENSE). DualSense and PlayStation are trademarks of Sony Interactive Entertainment.
