#!/bin/bash
# Restores a complete pre-bridge installation saved by install.sh.
set -euo pipefail

readonly LABEL="com.psgrok.DualSenseAudio.helper"
readonly BRIDGE_LABEL="com.psgrok.DualSenseAudio.hidbridge"
readonly SUPPORT_DIR="/Library/Application Support/DualSenseAudio"
readonly BACKUP_ROOT="${SUPPORT_DIR}/backups"
readonly DRIVER="/Library/Audio/Plug-Ins/HAL/DualSenseAudio.driver"
readonly APP="/Applications/DualSense Audio.app"
readonly DAEMON="${SUPPORT_DIR}/ds5audiod"
readonly PLIST="/Library/LaunchDaemons/${LABEL}.plist"
readonly BRIDGE="${SUPPORT_DIR}/ds5_hid_bridge.py"
readonly PYTHON_PACKAGES="${SUPPORT_DIR}/python-packages"
readonly BRIDGE_PLIST="/Library/LaunchDaemons/${BRIDGE_LABEL}.plist"

if [[ ${EUID} -ne 0 ]]; then
    echo "error: must run as root: sudo $0 [backup-directory]" >&2
    exit 1
fi

backup="${1:-}"
if [[ -z "${backup}" ]]; then
    # Prefer the newest backup made before the bridge existed. A backup made
    # while upgrading the bridge is not a valid rollback to the old 0x39 path.
    while IFS= read -r candidate; do
        if [[ ! -e "${candidate}/${BRIDGE_LABEL}.plist" ]]; then
            backup="${candidate}"
            break
        fi
    done < <(find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 -type d -print 2>/dev/null | sort -r)
fi
[[ -n "${backup}" && -x "${backup}/ds5audiod" && -f "${backup}/${LABEL}.plist" && -d "${backup}/DualSenseAudio.driver" ]] || {
    echo "error: incomplete backup: ${backup:-none}" >&2; exit 1;
}

for label in "${LABEL}" "${BRIDGE_LABEL}"; do
    launchctl print "system/${label}" >/dev/null 2>&1 && launchctl bootout "system/${label}" 2>/dev/null || true
done

install -o root -g wheel -m 755 "${backup}/ds5audiod" "${DAEMON}"
install -o root -g wheel -m 644 "${backup}/${LABEL}.plist" "${PLIST}"
rm -f "${BRIDGE}" "${BRIDGE_PLIST}" /tmp/com.psgrok.DualSenseAudio.hid.sock
rm -rf "${PYTHON_PACKAGES}"
rm -rf "${DRIVER}"
ditto "${backup}/DualSenseAudio.driver" "${DRIVER}"
chown -R root:wheel "${DRIVER}"
rm -rf "${APP}"
if [[ -d "${backup}/DualSense Audio.app" ]]; then
    ditto "${backup}/DualSense Audio.app" "${APP}"
    chown -R root:wheel "${APP}"
fi
launchctl enable "system/${LABEL}"
launchctl bootstrap system "${PLIST}"
killall coreaudiod 2>/dev/null || true
echo "Restored ${backup}"
