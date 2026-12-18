#!/bin/bash
# Installs the DualSense audio driver: the root helper daemon ds5audiod, which owns the controller, and the
# Core Audio HAL plug-in DualSenseAudio.driver, which talks to it. Build first, then run from Terminal:
#   sudo ./scripts/install.sh
set -euo pipefail

readonly LABEL="com.psgrok.DualSenseAudio.helper"
readonly BRIDGE_LABEL="com.psgrok.DualSenseAudio.hidbridge"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly DRIVER_SRC="${repo_root}/build/DualSenseAudio.driver"
readonly APP_SRC="${repo_root}/build/DualSense Audio.app"
readonly DAEMON_SRC="${repo_root}/build/ds5audiod"
readonly PLIST_SRC="${repo_root}/src/daemon/${LABEL}.plist"
readonly BRIDGE_SRC="${repo_root}/scripts/ds5_hid_bridge.py"
readonly BRIDGE_PLIST_SRC="${repo_root}/src/daemon/${BRIDGE_LABEL}.plist"
readonly HID_MODULE_SRC="${repo_root}/third_party/hidapi-prebuilt/macos-arm64-py39/hid.cpython-39-darwin.so"
readonly HAL_DIR="/Library/Audio/Plug-Ins/HAL"
readonly DRIVER="${HAL_DIR}/DualSenseAudio.driver"
readonly APP="/Applications/DualSense Audio.app"
readonly SUPPORT_DIR="/Library/Application Support/DualSenseAudio"
readonly BACKUP_ROOT="${SUPPORT_DIR}/backups"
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
install_user="${SUDO_USER:-$(stat -f %Su /dev/console)}"
[[ -n "${install_user}" && "${install_user}" != root ]] || {
    echo "error: run with sudo from the desktop user that will use the controller" >&2; exit 1;
}
install_group="$(id -gn "${install_user}")"
for file in "${DRIVER_SRC}/Contents/MacOS/DualSenseAudio" "${DAEMON_SRC}" "${APP_SRC}/Contents/MacOS/DualSense Audio"; do
    if [[ ! -x "${file}" ]]; then
        echo "error: ${file} is missing; build first (see README.md)" >&2
        exit 1
    fi
done
for file in "${PLIST_SRC}" "${BRIDGE_SRC}" "${BRIDGE_PLIST_SRC}" "${HID_MODULE_SRC}"; do
    [[ -f "${file}" ]] || { echo "error: ${file} is missing" >&2; exit 1; }
done
[[ -x /Library/Developer/CommandLineTools/usr/bin/python3 ]] || {
    echo "error: Command Line Tools Python 3.9 is missing" >&2; exit 1;
}

# 1. Stop any running daemon.
bootout_daemon "${LABEL}"
bootout_daemon "${BRIDGE_LABEL}"

# 2. Preserve the currently installed version before replacing anything.
if [[ -e "${DAEMON}" || -e "${PLIST}" || -e "${DRIVER}" || -e "${APP}" || -e "${BRIDGE}" || -e "${BRIDGE_PLIST}" || -e "${PYTHON_PACKAGES}" ]]; then
    backup_dir="${BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "${backup_dir}"
    [[ ! -e "${DAEMON}" ]] || install -m 755 "${DAEMON}" "${backup_dir}/ds5audiod"
    [[ ! -e "${PLIST}" ]] || install -m 644 "${PLIST}" "${backup_dir}/${LABEL}.plist"
    [[ ! -e "${BRIDGE}" ]] || install -m 755 "${BRIDGE}" "${backup_dir}/ds5_hid_bridge.py"
    [[ ! -e "${BRIDGE_PLIST}" ]] || install -m 644 "${BRIDGE_PLIST}" "${backup_dir}/${BRIDGE_LABEL}.plist"
    [[ ! -e "${PYTHON_PACKAGES}" ]] || ditto "${PYTHON_PACKAGES}" "${backup_dir}/python-packages"
    [[ ! -e "${DRIVER}" ]] || ditto "${DRIVER}" "${backup_dir}/DualSenseAudio.driver"
    [[ ! -e "${APP}" ]] || ditto "${APP}" "${backup_dir}/DualSense Audio.app"
    echo "Backed up previous installation to ${backup_dir}"
fi

# 3. Daemon binary and launchd job. install(1) unlinks the old binary first, so its code signature is
#    never overwritten in place.
mkdir -p "${SUPPORT_DIR}"
chown root:wheel "${SUPPORT_DIR}"
chmod 755 "${SUPPORT_DIR}"
install -o root -g wheel -m 755 "${DAEMON_SRC}" "${DAEMON}"
install -o root -g wheel -m 755 "${BRIDGE_SRC}" "${BRIDGE}"
mkdir -p "${PYTHON_PACKAGES}"
install -o root -g wheel -m 644 "${HID_MODULE_SRC}" "${PYTHON_PACKAGES}/hid.cpython-39-darwin.so"
install -o root -g wheel -m 644 "${PLIST_SRC}" "${PLIST}"
install -o root -g wheel -m 644 "${BRIDGE_PLIST_SRC}" "${BRIDGE_PLIST}"
/usr/libexec/PlistBuddy -c "Set :UserName ${install_user}" "${BRIDGE_PLIST}"
/usr/libexec/PlistBuddy -c "Set :GroupName ${install_group}" "${BRIDGE_PLIST}"

# 4. Start the bridge first, then the daemon. The daemon also retries attachment
#    once per second, so boot ordering after a restart is not timing-sensitive.
launchctl enable "system/${BRIDGE_LABEL}"
launchctl bootstrap system "${BRIDGE_PLIST}"
launchctl enable "system/${LABEL}"
launchctl bootstrap system "${PLIST}"

# 5. Driver bundle.
mkdir -p "${HAL_DIR}"
rm -rf "${DRIVER}"
ditto "${DRIVER_SRC}" "${DRIVER}"
chown -R root:wheel "${DRIVER}"
find "${DRIVER}" -type d -exec chmod 755 {} +
find "${DRIVER}" -type f -exec chmod 644 {} +
chmod 755 "${DRIVER}/Contents/MacOS/DualSenseAudio"

# 6. Menu bar app. It selects the DualSense while open and restores the
#    previous default output on quit.
rm -rf "${APP}"
ditto "${APP_SRC}" "${APP}"
chown -R root:wheel "${APP}"

# 7. coreaudiod loads the new driver.
restart_coreaudiod
echo "Installed DualSense Audio.app, persistent HID bridge, helper and HAL driver"
