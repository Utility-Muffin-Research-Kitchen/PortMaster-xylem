#!/bin/bash

leaf_pm_private_input() {
    awk '$5 == "/dev/input" && $0 ~ / - tmpfs / {found=1} END {exit !found}' /proc/self/mountinfo
}

leaf_pm_hotplug_snapshot() {
    local entry
    for entry in "$1"/event*/dev; do
        [ -f "$entry" ] || continue
        readlink -f -- "${entry%/dev}"
    done
}

leaf_pm_hotplug_once() {
    local sys="$1" input="$2" baseline="$3" entry node sysdir name major minor
    for entry in "$sys"/event*/dev; do
        [ -f "$entry" ] || continue
        node="${entry%/dev}"
        node="${node##*/}"
        [[ "$node" =~ ^event[0-9]+$ ]] || continue
        sysdir="$(readlink -f -- "${entry%/dev}")" || continue
        [[ "$sysdir" = */devices/virtual/input/* ]] || continue
        [[ $'\n'"$baseline"$'\n' = *$'\n'"$sysdir"$'\n'* ]] && continue
        read -r name 2>/dev/null < "$sysdir/device/name" ||
            read -r name 2>/dev/null < "${sysdir%/*}/name" || continue
        case "$name" in
            'Fake Keyboard'|'Fake Keyboard Mouse'|'Fake Absolute Mouse') ;;
            *) continue ;;
        esac
        IFS=: read -r major minor < "$entry" || continue
        [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]] || continue
        if [ ! -e "$input/$node" ] && [ ! -L "$input/$node" ] &&
           mknod -m 0660 "$input/$node" c "$major" "$minor" 2>/dev/null; then
            touch -- "$input" || true
        fi
    done
    return 0
}

leaf_pm_hotplug_watch() {
    while :; do
        leaf_pm_hotplug_once "$@"
        sleep 0.1
    done
}
