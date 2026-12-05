#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture="$PWD/build/runtime/weston"
mkdir -p "$fixture"
trap 'rm -rf "$fixture"' EXIT
export BASH_ENV="$PWD/pak/scripts/weston-compat.sh"
export LEAF_DISPLAY_SERVER=wayland XDG_RUNTIME_DIR="$fixture" WAYLAND_DISPLAY=wayland-1
export SDL_VIDEODRIVER=wayland

cat > "$fixture/westonwrap.sh" <<'WRAPPER'
#!/bin/bash
run_user_command() {
    eval "export CRUSTY_WLMODE=$rocknix_mode; $app_command"
}
if false; then
    :
else
    rocknix_mode=0
fi
if [[ "$1" = cleanup ]]; then
    exit 99
fi
if [[ "$WP_32BIT" = 1 ]]; then
    export CRUSTY_LIBEGL="$CRUSTY_LIBEGL32" CRUSTY_LIBSDL="$CRUSTY_LIBSDL32"
fi
xfile="$PWD/xsocket"
xsock=:0
./wp_weston -B headless -Swayland-5 --xwayland &
while ! [[ -e $xfile ]]; do
    sleep 0.1
done
app_command="${@:5}"
run_user_command
WRAPPER
cat > "$fixture/wp_weston" <<'COMPOSITOR'
#!/bin/bash
[[ "$*" = *'-Sleaf-weston-'* && "${START_COMPOSITOR:-1}" = 1 ]] || exit 1
touch xsocket
while :; do sleep 0.1; done
COMPOSITOR
cat > "$fixture/app" <<'APP'
#!/bin/bash
[[ "$CRUSTY_WLMODE" = 1 && "$CRUSTY_WLDISP" = "$PWD/wayland-1" && "$DISPLAY" = :0 ]] || exit 10
[[ ! ${WAYLAND_DISPLAY+x} && ! ${SDL_VIDEODRIVER+x} && -n "$XKB_CONFIG_ROOT" ]] || exit 11
[[ "$SETTING" = 'value with spaces' && "$1" = 'arg with spaces' ]] || exit 12
if [[ "$WP_32BIT" = 1 ]]; then
    [[ "$CRUSTY_LIBEGL" = /usr/lib32/libEGL.so.1 && "$CRUSTY_LIBSDL" = /usr/lib32/libSDL2-2.0.so.0 &&
       "$BOX86_LIBGL" = libGL.so.1 ]] || exit 13
fi
APP
chmod +x "$fixture/wp_weston" "$fixture/app"
cd "$fixture"
for arch in 0 1; do
    WP_32BIT="$arch" bash westonwrap.sh headless noop kiosk crusty 'SETTING=value with spaces' ./app 'arg with spaces'
    rm -f xsocket
done
bash westonwrap.sh cleanup
if START_COMPOSITOR=0 bash westonwrap.sh headless noop kiosk crusty ./app >failure.log 2>&1; then
    exit 1
fi
grep -Fq 'Westonpack: XWayland did not start.' failure.log
