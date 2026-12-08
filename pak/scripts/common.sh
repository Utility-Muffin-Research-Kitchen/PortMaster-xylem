#!/bin/bash

# Messages for the session log. A log that has gone unwritable never decides
# whether PortMaster starts.
leaf_pm_say() { ( trap '' XFSZ; exec 3>&2 2>/dev/null; printf '%s\n' "$*" >&3 ) || true; }

# This pak is for Leaf on xylem only. Stock firmware has its own PortMaster pak,
# and this one must never seed or bind anything there, so every entry point
# calls this before it writes anything. LEAF_PM_TEST_ROOT is for host tests.
# xylem names its board file /etc/xylem/board; images built before the rename
# name it /etc/gg/board.
leaf_pm_require_xylem() {
    local root="${LEAF_PM_TEST_ROOT:-}"
    if { [ -f "$root/etc/xylem/board" ] || [ -f "$root/etc/gg/board" ]; } &&
       [ -x "$root/usr/bin/pm-floor" ] && [ -f "$root/usr/share/portmaster-floor/env" ]; then
        return 0
    fi
    leaf_pm_say "This PortMaster pak runs only on Leaf on xylem, and this system isn't xylem. Nothing was changed. On stock firmware, install PortMaster from Pak Rat."
    return 1
}

leaf_pm_env() {
    if [ -n "${UMRK_ENV_FILE:-}" ] && [ -f "$UMRK_ENV_FILE" ]; then
        source "$UMRK_ENV_FILE"
    elif [ -n "${SDCARD_PATH:-}" ] && [ -n "${PLATFORM:-}" ] &&
         [ -f "$SDCARD_PATH/.system/leaf/platforms/$PLATFORM/launcher/env.sh" ]; then
        source "$SDCARD_PATH/.system/leaf/platforms/$PLATFORM/launcher/env.sh"
    fi
    : "${USERDATA_PATH:?Leaf did not set USERDATA_PATH}"
    : "${SDCARD_PATH:?Leaf did not set SDCARD_PATH}"
    export USERDATA_PATH SDCARD_PATH
}

leaf_pm_floor() {
    local status=0
    if [ ! -x /usr/bin/pm-floor ] || [ ! -f /usr/share/portmaster-floor/env ]; then
        leaf_pm_say "This pak requires the xylem PortMaster system support."
        return 1
    fi
    /usr/bin/pm-floor start "$1" || status=$?
    if [ "$status" -ne 0 ]; then
        leaf_pm_say "pm-floor start failed with status $status for $1."
        return "$status"
    fi
    if ! [ /opt/tools/PortMaster/.leaf-xylem-stamp -ef \
            "$USERDATA_PATH/portmaster/PortMaster/.leaf-xylem-stamp" ] ||
       ! [ /roms/ports -ef "$1" ]; then
        leaf_pm_say "xylem could not mount your PortMaster folders."
        return 1
    fi
    source /usr/share/portmaster-floor/env
}

leaf_pm_layout() {
    LEAF_PM_LAYOUT=nintendo
    if [ -r "$USERDATA_PATH/portmaster/controller_layout" ]; then
        read -r LEAF_PM_LAYOUT < "$USERDATA_PATH/portmaster/controller_layout" || true
    fi
    [ "$LEAF_PM_LAYOUT" = x360 ] || LEAF_PM_LAYOUT=nintendo
    export LEAF_PM_LAYOUT
}

leaf_pm_log_path() {
    local path=/dev/null
    if [ -n "${LOGS_PATH:-}" ] && mkdir -p "$LOGS_PATH" 2>/dev/null &&
       ( trap '' XFSZ; printf '\n' >> "$LOGS_PATH/$1" ) 2>/dev/null; then
        path="$LOGS_PATH/$1"
    fi
    printf '%s\n' "$path"
}

# Seed or upgrade the live PortMaster tree. Its messages go to the pak's own
# log; neither a failed write there nor SIGXFSZ can stop the launch.
leaf_pm_ensure() {
    local log_path status=0
    log_path="$(leaf_pm_log_path portmaster-setup.log)"
    { exec 3>>"$log_path"; } 2>/dev/null || exec 3>/dev/null
    ( trap '' XFSZ; exec bash "$pak_dir/scripts/ensure-portmaster.sh" ) >&3 2>&1 3>&- || status=$?
    exec 3>&-
    if [ "$status" -ne 0 ]; then
        leaf_pm_say "Couldn't set up the PortMaster files (status $status). See portmaster-setup.log."
    fi
    return "$status"
}
