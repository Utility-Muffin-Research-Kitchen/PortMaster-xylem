#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=build/runtime/launch
mkdir -p "$fixture/card/"{Roms/PORTS,.userdata/portmaster,logs}
trap 'rm -rf "$fixture"' EXIT
cat > "$fixture/pm-floor" <<'FLOOR'
#!/bin/bash
[[ "$1" = start && "$2" = /card/Roms/PORTS ]]
FLOOR
chmod +x "$fixture/pm-floor"
# The board file under xylem's name; gui-in-docker.sh uses the old one.
printf 'XYLEM_BOARD=mlp1\n' > "$fixture/board"
cat > "$fixture/env" <<'ENV'
export HOME=/card LANG=C.UTF-8
ENV
cat > "$fixture/card/Roms/PORTS/Sample Port.sh" <<'PORT'
#!/bin/bash
[[ "$PWD" = /card/Roms/PORTS && "$1" = 'arg with spaces' ]] || exit 9
[[ "$LEAF_PM_LAYOUT" = x360 && "$SDL_JOYSTICK_DEVICE" = /card/roster ]] || exit 10
fbset | grep -q 'geometry 1024 768 1024 768 32' || exit 11
# Older ports call get_controls before sourcing mod_Leaf.txt, or never source it,
# then export the mapping: Leaf's one line, not the whole database (E2BIG)
controlfolder=/opt/tools/PortMaster
source "$controlfolder/control.txt" > /dev/null
get_controls
export SDL_GAMECONTROLLERCONFIG="$sdl_controllerconfig"
[[ "$SDL_GAMECONTROLLERCONFIG" = 060088f3464c*',Leaf Gamepad,a:b0,b:b1,x:b3,y:b2,'* ]] || exit 12
/bin/true || exit 13
sleep 30 &
echo "$!" > /card/child
exit 23
PORT
printf 'x360\n' > "$fixture/card/.userdata/portmaster/controller_layout"
docker run --rm --network none --platform linux/arm64 \
    -v "$PWD:/src:ro" -w /src \
    -v "$PWD/$fixture/card:/card" \
    -v "$PWD/$fixture/card/Roms/PORTS:/roms/ports" \
    -v "$PWD/$fixture/card/.userdata/portmaster:/opt/tools" \
    -v "$PWD/$fixture/pm-floor:/usr/bin/pm-floor:ro" \
    -v "$PWD/$fixture/board:/etc/xylem/board:ro" \
    -v "$PWD/$fixture/env:/usr/share/portmaster-floor/env:ro" \
    -e SDCARD_PATH=/card -e USERDATA_PATH=/card/.userdata -e LOGS_PATH=/card/logs \
    -e CAT_WINDOW_WIDTH=1024 -e CAT_WINDOW_HEIGHT=768 -e SDL_JOYSTICK_DEVICE=/card/roster \
    "$1" bash -ec '
        status=0
        /bin/sh build/mlp1/package/PortMaster.pak/launch-port.sh \
            "/card/Roms/PORTS/Sample Port.sh" "arg with spaces" || status=$?
        if [ "$status" -ne 23 ]; then
            cat /card/logs/portmaster-port.log >&2 || true
            echo "Unexpected port status: $status" >&2
            exit 1
        fi
        child="$(cat /card/child)"
        if [ -e "/proc/$child/stat" ]; then
            state="$(awk "{print \$3}" "/proc/$child/stat")"
            test "$state" = Z
        fi
        test -f /opt/tools/PortMaster/.leaf-xylem-stamp
        ! grep -E "ld\.so|cannot be preloaded|wrong ELF" /card/logs/portmaster-port.log
    '
printf '%s\n' "Port execution: /bin/sh routing, first seed, inherited roster, one controller mapping before mod_Leaf.txt, arguments, status, and process-group cleanup passed."
