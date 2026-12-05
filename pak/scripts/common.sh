#!/bin/bash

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
    if [ ! -x /usr/bin/pm-floor ] || [ ! -f /usr/share/portmaster-floor/env ]; then
        printf '%s\n' "This pak requires the Xylem PortMaster system support." >&2
        return 1
    fi
    /usr/bin/pm-floor start "$1" || return
    if ! [ /opt/tools/PortMaster/.leaf-xylem-stamp -ef \
            "$USERDATA_PATH/portmaster/PortMaster/.leaf-xylem-stamp" ] ||
       ! [ /roms/ports -ef "$1" ]; then
        printf '%s\n' "Xylem could not mount your PortMaster folders." >&2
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
