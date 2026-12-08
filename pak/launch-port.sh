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
pak_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)" || exit 1
source "$pak_dir/scripts/common.sh" || exit 1
leaf_pm_require_xylem || exit 1
set -eo pipefail
set +m
source "$pak_dir/scripts/input-hotplug.sh"
leaf_pm_env

if ! port_script="$(python3 "$pak_dir/scripts/maintenance.py" validate-port "${1:-}")"; then
    log "Choose a port script on one of your mounted cards."
    exit 2
fi
shift
leaf_pm_ensure
ports_dir="${port_script%/*}"
leaf_pm_floor "$ports_dir"
mkdir -p -m 1777 /tmp/.X11-unix /tmp/.ICE-unix
leaf_pm_layout
if [ -z "${SDL_JOYSTICK_DEVICE:-}" ] && [ -n "${JAWAKA_INPUT_VIRTUAL_EVENT:-}" ] &&
   [ -e "$JAWAKA_INPUT_VIRTUAL_EVENT" ]; then
    export SDL_JOYSTICK_DEVICE="$JAWAKA_INPUT_VIRTUAL_EVENT"
fi

port_pid=
watcher_pid=
status=0
cleanup() {
    trap '' HUP INT TERM
    if [ -n "$watcher_pid" ]; then
        kill -TERM "$watcher_pid" 2>/dev/null || true
        wait "$watcher_pid" 2>/dev/null || true
    fi
    # The port's shell may have exited and left children in its group. Give
    # them time to save before the KILL.
    local tick
    if [ -n "$port_pid" ] &&
       { kill -TERM -- "-$port_pid" 2>/dev/null || kill -TERM "$port_pid" 2>/dev/null; }; then
        for ((tick = 0; tick < 15; ++tick)); do
            kill -0 -- "-$port_pid" 2>/dev/null || break
            sleep 0.1
        done
        kill -KILL -- "-$port_pid" 2>/dev/null || true
    fi
    if [ -n "$port_pid" ]; then
        wait "$port_pid" 2>/dev/null || true
    fi
}
terminate() {
    status=$1
    # A signal between starting the port and saving $! leaves startup to
    # record the pid, so cleanup can still reach it.
    if [ -n "$port_pid" ]; then
        exit "$status"
    fi
}
trap cleanup EXIT
trap 'terminate 129' HUP
trap 'terminate 130' INT
trap 'terminate 143' TERM

if leaf_pm_private_input; then
    leaf_pm_hotplug_allow_nodes /dev/input 2>/dev/null ||
        log "Couldn't allow device nodes in this launch's /dev/input; a port won't see gptokeyb's keyboard or pad."
    leaf_pm_hotplug_watch /sys/devices/virtual/input /dev/input \
        /sys/devices/virtual/input/input*/event* >/dev/null 2>&1 &
    watcher_pid=$!
fi
[ "$status" -eq 0 ] || exit "$status"

export PATH="$pak_dir/compat/bin:$PATH"
# The loader, not Bash, expands $PLATFORM for each native or armhf child.
export LD_PRELOAD="$pak_dir/compat/\$PLATFORM/libpwm-guard.so${LD_PRELOAD:+:$LD_PRELOAD}"
export BASH_ENV="$pak_dir/scripts/weston-compat.sh"
export LEAF_PM_DISABLE_SELF_UPDATE=1
cd -- "$ports_dir"
port_log="$(leaf_pm_log_path portmaster-port.log)"
log "Starting PortMaster port: ${port_script##*/}"
( trap '' XFSZ; exec setsid /bin/bash "$port_script" "$@" ) >> "$port_log" 2>&1 &
port_pid=$!
[ "$status" -eq 0 ] || exit "$status"
wait "$port_pid" || status=$?
exit "$status"
