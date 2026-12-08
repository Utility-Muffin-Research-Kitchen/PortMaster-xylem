#!/bin/bash

leaf_pm_private_input() {
    awk '$5 == "/dev/input" && $0 ~ / - tmpfs / {found=1} END {exit !found}' /proc/self/mountinfo
}

# gptokeyb's virtual devices. Jawaka froze the launch's /dev/input; these are
# the only devices a port may add to it. The pad is gptokeyb's Xbox 360 mode
# ("xbox360", gptokeyb2's "-x"): a port that asks for it reads its buttons
# from that pad, and Westonpack's CRUSTY_BLOCK_INPUT lets it open no other.
# Only uinput devices are looked at, so a real Xbox 360 pad never matches.
leaf_pm_hotplug_wanted() {
    case "$1" in
        'Fake Keyboard'|'Fake Keyboard Mouse'|'Fake Absolute Mouse') return 0 ;;
        'Microsoft X-Box 360 pad') return 0 ;;
    esac
    return 1
}

# Let this launch's /dev/input hold device nodes. Jawaka builds the folder
# under /run and binds it over /dev/input, and the bind keeps /run's nodev:
# a node made there with mknod exists but can't be opened (EACCES). Only this
# mount, in the launch's own namespace, loses the flag; its other flags stay.
leaf_pm_hotplug_allow_nodes() {
    local input="$1" id parent dev root point opts rest found=
    while read -r id parent dev root point opts rest; do
        [ "$point" != "$input" ] || found="$opts"
    done < /proc/self/mountinfo
    case ",$found," in
        *,nodev,*) ;;
        *) return 0 ;;
    esac
    found=",$found,"
    found="${found/,nodev,/,dev,}"
    found="${found#,}"
    mount -o "remount,bind,${found%,}" "$input"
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
