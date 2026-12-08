#!/bin/bash
set -euo pipefail
source pak/scripts/input-hotplug.sh
fixture=build/input-fixture
virtual="$fixture/devices/virtual/input"
physical="$fixture/devices/platform/input"
input="$fixture/private-input"
mkdir -p "$virtual" "$physical" "$input"

add_event() {
    local dir="$1" event="$2" label="$3"
    mkdir -p "$dir/$event"
    printf '1:3\n' > "$dir/$event/dev"
    printf '%s\n' "$label" > "$dir/name"
}

wait_for() {
    local i
    for ((i = 0; i < 30; ++i)); do
        if eval "$1"; then
            return 0
        fi
        sleep 0.1
    done
    echo "Timed out waiting for: $1" >&2
    return 1
}

# The folder Jawaka binds over /dev/input comes from /run, which is nodev: a
# node made in it exists but can't be opened. runtime.sh mounts this one the
# same way; from here on it has to take nodes that open.
grep -q " $PWD/$input [^ ]*nodev" /proc/self/mountinfo
leaf_pm_hotplug_allow_nodes "$PWD/$input"
if grep -q " $PWD/$input [^ ]*nodev" /proc/self/mountinfo; then
    echo "The private input folder still refuses device nodes." >&2
    exit 1
fi
grep -q " $PWD/$input [^ ]*nosuid" /proc/self/mountinfo
# A second call has nothing to change.
leaf_pm_hotplug_allow_nodes "$PWD/$input"

add_event "$virtual/input1" event1 "Fake Keyboard"
leaf_pm_hotplug_watch "$virtual" "$input" "$virtual"/input*/event* &
watcher=$!
finish() {
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true
}
trap finish EXIT
add_event "$physical/input2" event2 "Fake Keyboard"
add_event "$virtual/input3" event3 "Unrelated Gamepad"
add_event "$virtual/input4" event4 "Fake Keyboard Mouse"
add_event "$virtual/input5" event5 "Fake Absolute Mouse"
# gptokeyb's Xbox 360 mode. The same name on a real pad is not a virtual
# device, and stays out.
add_event "$virtual/input7" event7 "Microsoft X-Box 360 pad"
add_event "$physical/input8" event8 "Microsoft X-Box 360 pad"
wait_for '[ -c "$input/event4" ] && [ -c "$input/event5" ] && [ -c "$input/event7" ]'
for event in event1 event2 event3 event8; do
    test ! -e "$input/$event"
done
for event in event4 event5 event7; do
    test "$(stat -c '%a %t:%T' "$input/$event")" = "660 1:3"
    # A port has to be able to open what it sees (the fixture's nodes are
    # /dev/null's).
    : < "$input/$event"
done

# A device that goes takes its node with it, and a reused minor under a new
# input number is decided again by name.
rm -rf "$virtual/input4"
wait_for '[ ! -e "$input/event4" ]'
add_event "$virtual/input6" event4 "Unrelated Gamepad"
sleep 0.5
test ! -e "$input/event4"

# Stopping the watcher removes every node it made.
kill -TERM "$watcher"
wait "$watcher" || true
test ! -e "$input/event5"
test ! -e "$input/event7"
test -z "$(ls -A "$input")"
printf '%s\n' "Private input watcher: made the folder take device nodes, mirrored only new gptokeyb devices as nodes that open, dropped removed ones, and cleaned up on exit."
