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
pak_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)" || exit 1
source "$pak_dir/scripts/common.sh" || exit 1
leaf_pm_require_xylem || exit 1

# pm-floor binds /roms/ports and /opt/tools for the GUI. In a mount namespace
# of its own they vanish with it and never hold a card busy for the rest of
# the system. LEAF_PM_NAMESPACE stops a second re-exec.
if [ -z "${LEAF_PM_NAMESPACE:-}" ] && command -v unshare >/dev/null 2>&1 &&
   unshare -m --propagation private true 2>/dev/null; then
    export LEAF_PM_NAMESPACE=private
    exec unshare -m --propagation private /bin/bash "$pak_dir/launch.sh" "$@"
fi
if [ -z "${LEAF_PM_NAMESPACE:-}" ]; then
    log "unshare is unavailable; PortMaster's folder binds stay in the global mount namespace."
fi

set -eo pipefail
leaf_pm_env
leaf_pm_ensure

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
# The exit sync only looks at launchers that changed while the GUI ran.
gui_started="${EPOCHSECONDS:-$(date +%s)}"
gui_pid=
status=0
stop_gui() {
    local tick
    if [ -n "$gui_pid" ] &&
       { kill -TERM -- "-$gui_pid" 2>/dev/null || kill -TERM "$gui_pid" 2>/dev/null; }; then
        for ((tick = 0; tick < 15; ++tick)); do
            kill -0 -- "-$gui_pid" 2>/dev/null || break
            sleep 0.1
        done
        kill -KILL -- "-$gui_pid" 2>/dev/null || true
    fi
    if [ -n "$gui_pid" ]; then
        wait "$gui_pid" 2>/dev/null || true
    fi
}
finish() {
    trap '' HUP INT TERM
    stop_gui
    bash "$pak_dir/scripts/sync-ports.sh" sync --since "$gui_started" >> "$gui_log" 2>&1 || true
}
terminate() {
    status=$1
    # A signal between starting the GUI and saving $! leaves startup to record
    # the pid, so finish() can still stop it.
    if [ -n "$gui_pid" ]; then
        exit "$status"
    fi
}
trap finish EXIT
trap 'terminate 129' HUP
trap 'terminate 130' INT
trap 'terminate 143' TERM
log "Starting PortMaster GUI."
[ "$status" -eq 0 ] || exit "$status"
( trap '' XFSZ; exec setsid bash /opt/tools/PortMaster/PortMaster.sh ) >> "$gui_log" 2>&1 &
gui_pid=$!
[ "$status" -eq 0 ] || exit "$status"
wait "$gui_pid" || status=$?
exit "$status"
