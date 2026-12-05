#!/bin/bash
set -euo pipefail
source pak/scripts/input-hotplug.sh
fixture=build/input-fixture
sys="$fixture/class/input"
virtual="$fixture/devices/virtual/input"
input="$fixture/private-input"
mkdir -p "$sys" "$virtual" "$input"

add_event() {
    local dirs="$1" name="$2" label="$3"
    mkdir -p "$dirs/$name"
    printf '1:3\n' > "$dirs/$name/dev"
    printf '%s\n' "$label" > "$dirs/name"
    ln -s "../../${dirs#"$fixture"/}/$name" "$sys/$name"
}

add_event "$virtual/input1" event1 "Fake Keyboard"
baseline="$(leaf_pm_hotplug_snapshot "$sys")"
leaf_pm_hotplug_watch "$sys" "$input" "$baseline" &
watcher=$!
finish() {
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true
}
trap finish EXIT
add_event "$fixture/devices/physical/input2" event2 "Fake Keyboard"
add_event "$virtual/input3" event3 "Unrelated Gamepad"
add_event "$virtual/input4" event4 "Fake Keyboard Mouse"
add_event "$virtual/input5" event5 "Fake Absolute Mouse"
for ((i=0; i<30; ++i)); do
    if [ -c "$input/event4" ] && [ -c "$input/event5" ]; then
        break
    fi
    sleep 0.1
done
for event in event1 event2 event3; do
    test ! -e "$input/$event"
done
for event in event4 event5; do
    test -c "$input/$event"
    test "$(stat -c '%a %t:%T' "$input/$event")" = "660 1:3"
done
printf '%s\n' "Private input watcher: bound both new mapper nodes without expanding the gamepad roster."
