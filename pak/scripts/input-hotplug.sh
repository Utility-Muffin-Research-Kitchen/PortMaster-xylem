#!/bin/bash

leaf_pm_private_input() {
    awk '$5 == "/dev/input" && $0 ~ / - tmpfs / {found=1} END {exit !found}' /proc/self/mountinfo
}

# gptokeyb's virtual devices. Jawaka froze the launch's /dev/input; these are
# the only devices a port may add to it.
leaf_pm_hotplug_wanted() {
    case "$1" in
        'Fake Keyboard'|'Fake Keyboard Mouse'|'Fake Absolute Mouse') return 0 ;;
    esac
    return 1
}

# Mirror new gptokeyb devices into the private /dev/input until TERM, remove
# the nodes of devices that go, and remove every node it made on exit. The
# arguments after the two directories are the event directories that existed
# when the roster was frozen; they are never mirrored. Input numbers are not
# reused, so a device is decided once by its event directory, and its name
# is read with a builtin, without a fork.
leaf_pm_hotplug_watch() {
    local virtual="$1" input="$2" watching=1 event node name devnum
    shift 2
    local seen=" $* " mirrored=
    leaf_pm__hotplug_drop() {
        local event
        for event in $mirrored; do
            rm -f -- "$input/${event##*/}" 2>/dev/null || true
        done
        mirrored=
    }
    trap leaf_pm__hotplug_drop EXIT
    trap 'watching=0' HUP INT TERM
    while [ "$watching" = 1 ]; do
        local live=
        for event in $mirrored; do
            if [ -r "$event/dev" ]; then
                live="$live $event"
            else
                rm -f -- "$input/${event##*/}" 2>/dev/null || true
            fi
        done
        mirrored="$live"
        live=
        for event in $seen; do
            [ ! -e "$event" ] || live="$live $event"
        done
        seen="$live "
        for event in "$virtual"/input*/event*; do
            [ -r "$event/dev" ] || continue
            case "$seen" in
                *" $event "*) continue ;;
            esac
            seen="$seen$event "
            node="${event##*/}"
            [[ "$node" =~ ^event[0-9]+$ ]] || continue
            name=
            read -r name 2>/dev/null < "${event%/*}/name" || continue
            leaf_pm_hotplug_wanted "$name" || continue
            [ ! -e "$input/$node" ] && [ ! -L "$input/$node" ] || continue
            IFS= read -r devnum < "$event/dev" || continue
            [[ "$devnum" =~ ^[0-9]+:[0-9]+$ ]] || continue
            if mknod -m 0660 "$input/$node" c "${devnum%:*}" "${devnum#*:}" 2>/dev/null; then
                mirrored="$mirrored $event"
            fi
        done
        [ "$watching" = 1 ] || break
        sleep 0.2
    done
}
