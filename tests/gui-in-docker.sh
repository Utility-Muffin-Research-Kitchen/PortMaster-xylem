#!/bin/bash
# launch.sh in a container: the private mount namespace, TERM reaching the
# GUI's whole process group, and the exit sync of launchers changed meanwhile.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=build/runtime/gui
rm -rf "$fixture"
mkdir -p "$fixture/card/"{Roms/PORTS,.userdata/portmaster,logs}
trap 'rm -rf "$fixture"' EXIT
cat > "$fixture/pm-floor" <<'FLOOR'
#!/bin/bash
[[ "$1" = start && "$2" = /card/Roms/PORTS ]]
FLOOR
chmod +x "$fixture/pm-floor"
# The board file under its old name, as on images built before xylem's rename.
printf 'GG_BOARD=mlp1\n' > "$fixture/board"
printf 'export HOME=/card LANG=C.UTF-8\n' > "$fixture/env"
printf '#!/bin/bash\r\nexit 0\r\n' > "$fixture/card/Roms/PORTS/Old Port.sh"
docker run --rm --network none --platform linux/arm64 --cap-add SYS_ADMIN \
    --security-opt apparmor=unconfined --security-opt seccomp=unconfined \
    -v "$PWD:/src:ro" -w /src \
    -v "$PWD/$fixture/card:/card" \
    -v "$PWD/$fixture/card/Roms/PORTS:/roms/ports" \
    -v "$PWD/$fixture/card/.userdata/portmaster:/opt/tools" \
    -v "$PWD/$fixture/pm-floor:/usr/bin/pm-floor:ro" \
    -v "$PWD/$fixture/board:/etc/gg/board:ro" \
    -v "$PWD/$fixture/env:/usr/share/portmaster-floor/env:ro" \
    -e SDCARD_PATH=/card -e USERDATA_PATH=/card/.userdata -e LOGS_PATH=/card/logs \
    "$1" bash -ec '
        pak=build/mlp1/package/PortMaster.pak
        bash "$pak/scripts/ensure-portmaster.sh" >/dev/null
        # Stand in for the GUI: installs a port, then waits to be stopped.
        cat > /card/.userdata/portmaster/PortMaster/PortMaster.sh <<"GUI"
#!/bin/bash
printf "#!/bin/bash\r\nexit 0\r\n" > "/card/Roms/PORTS/New Port.sh"
sleep 60 &
echo "$$ $! $(readlink /proc/self/ns/mnt)" > /card/gui.info
wait
GUI
        # Old Port predates the GUI by more than the 2 s FAT keeps.
        sleep 3
        /bin/sh "$pak/launch.sh" &
        launcher=$!
        for ((i = 0; i < 100; ++i)); do [ -s /card/gui.info ] && break; sleep 0.1; done
        read -r gui child ns < /card/gui.info
        [ "$ns" != "$(readlink /proc/self/ns/mnt)" ] || { echo "GUI ran in the global mount namespace" >&2; exit 1; }
        start=$SECONDS
        kill -TERM "$launcher"
        status=0
        wait "$launcher" || status=$?
        [ "$status" -eq 143 ] || { echo "launch.sh exited $status" >&2; cat /card/logs/portmaster-gui.log >&2; exit 1; }
        (( SECONDS - start <= 4 )) || { echo "stopping the GUI took too long" >&2; exit 1; }
        for pid in "$gui" "$child"; do
            if [ -e "/proc/$pid/stat" ]; then
                test "$(awk "{print \$3}" "/proc/$pid/stat")" = Z
            fi
        done
        grep -q "1 changed ports" /card/logs/portmaster-gui.log
        cr="$(printf "\r")"
        grep -q "$cr" "/card/Roms/PORTS/Old Port.sh"
        ! grep -q "$cr" "/card/Roms/PORTS/New Port.sh"
    '
printf '%s\n' "GUI launch: private mount namespace, TERM to the GUI's process group, and an exit sync of changed launchers passed."
