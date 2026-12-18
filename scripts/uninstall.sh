#!/bin/bash
# Removes the HAL plug-in, native helper and HID bridge. Backups are preserved.
#   sudo ./scripts/uninstall.sh
set -euo pipefail

readonly LABEL="com.psgrok.DualSenseAudio.helper"
readonly BRIDGE_LABEL="com.psgrok.DualSenseAudio.hidbridge"
readonly DRIVER="/Library/Audio/Plug-Ins/HAL/DualSenseAudio.driver"
readonly APP="/Applications/DualSense Audio.app"
readonly SUPPORT_DIR="/Library/Application Support/DualSenseAudio"
readonly DAEMON="${SUPPORT_DIR}/ds5audiod"
readonly BRIDGE="${SUPPORT_DIR}/ds5_hid_bridge.py"
readonly PYTHON_PACKAGES="${SUPPORT_DIR}/python-packages"
readonly PLIST="/Library/LaunchDaemons/${LABEL}.plist"
readonly BRIDGE_PLIST="/Library/LaunchDaemons/${BRIDGE_LABEL}.plist"

restart_coreaudiod() {
    if launchctl kickstart -k system/com.apple.audio.coreaudiod 2>/dev/null; then
        return
    fi
    if ! killall coreaudiod 2>/dev/null; then
        echo "warning: could not restart coreaudiod; log out and back in, or reboot" >&2
    fi
}

# Unloads the helper daemon if launchd has it, and waits until it is gone (SIGTERM makes it close the mic
# session and release the controller).
bootout_daemon() {
    local label="${1}"
    launchctl print "system/${label}" >/dev/null 2>&1 || return 0
    launchctl bootout "system/${label}" 2>/dev/null || true
    for _ in {1..150}; do
        launchctl print "system/${label}" >/dev/null 2>&1 || return 0
        sleep 0.2
    done
    echo "error: launchd did not unload ${label}" >&2
    exit 1
}

if [[ ${EUID} -ne 0 ]]; then
    echo "error: must run as root: sudo $0" >&2
    exit 1
fi

# 1. Driver; restarting coreaudiod unloads it, which ends its sessions with the daemon.
rm -rf "${DRIVER}"
rm -rf "${APP}"
restart_coreaudiod

# 2. Native daemon and HID bridge. Stop the native sender first, then its writer.
bootout_daemon "${LABEL}"
bootout_daemon "${BRIDGE_LABEL}"
rm -f "${PLIST}" "${DAEMON}" "${BRIDGE_PLIST}" "${BRIDGE}" /tmp/com.psgrok.DualSenseAudio.hid.sock
rm -rf "${PYTHON_PACKAGES}"
if [[ -d "${SUPPORT_DIR}" ]] && ! rmdir "${SUPPORT_DIR}" 2>/dev/null; then
    echo "note: ${SUPPORT_DIR} contains preserved backups; left in place" >&2
fi
echo "Uninstalled the DualSense audio driver, helper daemon and HID bridge"
