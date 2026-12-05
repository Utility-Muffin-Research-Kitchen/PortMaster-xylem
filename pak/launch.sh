#!/bin/bash
# LOG-SAFE-1. The session log lives on a FAT card and can go unwritable (a bad
# cluster chain, a full card, or the FAT32 4 GiB per-file ceiling). stdout and
# stderr here are inherited from the launcher and point at that file. Under
# set -e a failed echo would abort this script and the game would never start,
# so probe both once and fall back to /dev/null, then never let a log write
# decide whether a game launches.
leaf_log_probe() {
    # A real byte, not a zero-length write: a 0-byte write can succeed without
    # touching the device and would not detect EIO/EFBIG. The subshell ignores
    # SIGXFSZ: past a file-size rlimit the kernel raises it, and its default
    # action would kill this shell before the write could fail with EFBIG.
    ( trap '' XFSZ; printf '\n' ) 2>/dev/null
}
leaf_log_probe >/dev/null 2>&1 || true
if ! leaf_log_probe; then
    exec >/dev/null
fi
if ! leaf_log_probe >&2; then
    exec 2>/dev/null
fi

log() { ( trap '' XFSZ; printf '%s\n' "$*" ) 2>/dev/null || true; }

if [ -z "${BASH_VERSION:-}" ]; then
    exec /bin/bash "$0" "$@"
fi
set -eo pipefail
pak_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)"
source "$pak_dir/scripts/common.sh"
leaf_pm_env
bash "$pak_dir/scripts/ensure-portmaster.sh"

selected="$(python3 "$pak_dir/scripts/maintenance.py" select)"
source_ids="$(python3 "$pak_dir/scripts/maintenance.py" cards)"
export LEAF_PM_SELECTED_SOURCE_ID="$selected"
export HM_PORTS_READ_SOURCE_IDS="$source_ids"
export HM_PORTS_SOURCE_primary_PATH="$SDCARD_PATH/Roms/PORTS"
if [[ ":$HM_PORTS_READ_SOURCE_IDS:" = *:secondary_sd:* ]]; then
    export HM_PORTS_SOURCE_secondary_sd_PATH="$UMRK_SECONDARY_SDCARD_PATH/Roms/PORTS"
else
    unset HM_PORTS_SOURCE_secondary_sd_PATH
fi
case "$selected" in
    primary) export HM_PORTS_DIR="$HM_PORTS_SOURCE_primary_PATH" ;;
    secondary_sd) export HM_PORTS_DIR="$HM_PORTS_SOURCE_secondary_sd_PATH" ;;
    *) exit 1 ;;
esac
export HM_SCRIPTS_DIR="$HM_PORTS_DIR" HM_TOOLS_DIR=/opt/tools
leaf_pm_floor "$HM_PORTS_DIR"

leaf_pm_layout
source /opt/tools/PortMaster/mod_Leaf.txt
get_controls
export SDL_GAMECONTROLLERCONFIG="$LEAF_GAMEPAD_MAPPING"
export PYSDL2_DLL_PATH=/usr/lib SDL_VIDEODRIVER=wayland
export LEAF_PM_DISABLE_SELF_UPDATE=1 PM_CUR_TTY=/dev/null

gui_log="$(leaf_pm_log_path portmaster-gui.log)"
finish() {
    bash "$pak_dir/scripts/sync-ports.sh" >> "$gui_log" 2>&1 || true
}
trap finish EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
log "Starting PortMaster GUI."
( trap '' XFSZ; bash /opt/tools/PortMaster/PortMaster.sh ) >> "$gui_log" 2>&1
