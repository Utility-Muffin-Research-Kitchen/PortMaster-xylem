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

# Leaf can invoke the pak entry point through /bin/sh.
if [ -z "${BASH_VERSION:-}" ]; then
    exec /bin/bash "$0" "$@"
fi
set -eo pipefail
set +m
pak_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)"
source "$pak_dir/scripts/common.sh"
source "$pak_dir/scripts/input-hotplug.sh"
leaf_pm_env

if ! port_script="$(python3 "$pak_dir/scripts/maintenance.py" validate-port "${1:-}")"; then
    log "Choose a port script on one of your mounted cards."
    exit 2
fi
shift
bash "$pak_dir/scripts/ensure-portmaster.sh"
ports_dir="${port_script%/*}"
leaf_pm_floor "$ports_dir"
leaf_pm_layout
if [ -z "${SDL_JOYSTICK_DEVICE:-}" ] && [ -n "${JAWAKA_INPUT_VIRTUAL_EVENT:-}" ] &&
   [ -e "$JAWAKA_INPUT_VIRTUAL_EVENT" ]; then
    export SDL_JOYSTICK_DEVICE="$JAWAKA_INPUT_VIRTUAL_EVENT"
fi

port_pid=
watcher_pid=
cleanup() {
    if [ -n "$port_pid" ]; then
        kill -TERM -- "-$port_pid" 2>/dev/null || true
        if kill -0 -- "-$port_pid" 2>/dev/null; then
            sleep 0.2
            kill -KILL -- "-$port_pid" 2>/dev/null || true
        fi
        wait "$port_pid" 2>/dev/null || true
    fi
    if [ -n "$watcher_pid" ]; then
        kill -- "$watcher_pid" 2>/dev/null || true
        wait "$watcher_pid" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

if leaf_pm_private_input; then
    baseline="$(leaf_pm_hotplug_snapshot /sys/class/input)"
    leaf_pm_hotplug_watch /sys/class/input /dev/input "$baseline" &
    watcher_pid=$!
fi

export PATH="$pak_dir/compat/bin:$PATH"
export LEAF_PM_COMPAT_LIBS="$pak_dir/compat/aarch64:$pak_dir/compat/armhf"
export LD_LIBRARY_PATH="$LEAF_PM_COMPAT_LIBS${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LD_PRELOAD="libpwm-guard.so${LD_PRELOAD:+:$LD_PRELOAD}"
export BASH_ENV="$pak_dir/scripts/weston-compat.sh"
export LEAF_PM_DISABLE_SELF_UPDATE=1
cd -- "$ports_dir"
port_log="$(leaf_pm_log_path portmaster-port.log)"
log "Starting PortMaster port: ${port_script##*/}"
( trap '' XFSZ; exec setsid /bin/bash "$port_script" "$@" ) >> "$port_log" 2>&1 &
port_pid=$!
wait "$port_pid"
