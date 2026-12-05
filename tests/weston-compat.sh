#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture="$PWD/build/runtime/weston"
rm -rf "$fixture"
mkdir -p "$fixture/lib_armhf" "$fixture/run"
trap 'pkill -f "$fixture/wp_weston" 2>/dev/null || true; rm -rf "$fixture"' EXIT
export BASH_ENV="$PWD/pak/scripts/weston-compat.sh"
export LEAF_DISPLAY_SERVER=wayland XDG_RUNTIME_DIR="$fixture/run" WAYLAND_DISPLAY=wayland-1
export SDL_VIDEODRIVER=wayland TMPDIR="$fixture"
export LD_PRELOAD=/pak/compat/'$PLATFORM'/libpwm-guard.so

# The lines of Westonwrap 0.2.7.1 that the hook rewrites, in upstream's shape.
cat > "$fixture/westonwrap.sh" <<'WRAPPER'
#!/bin/bash
cleanup() {
    echo "Cleaning up"
    pkill -9 -f "wp_weston( |$)"
}
cleanup_and_exit() {
    cleanup
    cd $game_dir
    exit 0
}
run_user_command(){
    export waydisp_crusty=$waydisp
    eval "export CRUSTY_WLMODE=$rocknix_mode; export CRUSTY_WLDISP=$waydisp_crusty; export WAYLAND_DISPLAY=$waydisp; export DISPLAY=$xsock; export LD_LIBRARY_PATH=$gllib_path:$APP_LIBRARY_PATH; export LD_PRELOAD=$gllib_preload:$LD_PRELOAD; $app_command"
    export app_exit_code=$?
    echo "$app_exit_code" > "$game_dir/exit-code"
}
export game_dir=$PWD
if false; then
    :
else
    rocknix_mode=0
fi
if [ "$1" = "cleanup" ]; then
    cleanup_and_exit
fi
if [ "$WP_32BIT" -eq 1 ]; then
    export CRUSTY_LIBEGL="$CRUSTY_LIBEGL32" CRUSTY_LIBSDL="$CRUSTY_LIBSDL32"
    app_arch=armhf
else
    app_arch=aarch64
fi
weston_dir="$(cd -- "$(dirname "$0")" && pwd -P)"
gllib_path="$weston_dir/lib_$app_arch/"
gllib_preload="$gllib_path/libcrusty.so"
APP_LIBRARY_PATH="$weston_dir/lib_$app_arch"
if pgrep -f "wp_weston" > /dev/null; then
    cleanup
fi
cd "$weston_dir"
xfile="$weston_dir/xsocket"
xsock=":0"
XWAYLAND_LD_LIBRARY_PATH=$gllib_xwayland LD_PRELOAD=$weston_preload printenv
XWAYLAND_LD_LIBRARY_PATH=$gllib_xwayland LD_PRELOAD=$weston_preload ./wp_weston -c weston.ini -B headless -i0  -Swayland-5 --xwayland &
while ! [[ -e $xfile ]]; do
    sleep 0.1
done
cd $game_dir
if [ -z "$(printf "%s" "${@:5}")" ]
then
    echo "No command to wrap specified, going into the background...."
    exit 0
fi
export app_command="${@:5}"
run_user_command
cleanup_and_exit
WRAPPER
cat > "$fixture/wp_weston" <<'COMPOSITOR'
#!/bin/bash
[[ "$*" = *'-Sleaf-weston-'* && "${START_COMPOSITOR:-1}" = 1 ]] || exit 1
touch xsocket
while :; do sleep 0.1; done
COMPOSITOR
cat > "$fixture/app" <<'APP'
#!/bin/bash
[[ "$CRUSTY_WLMODE" = 1 && "$CRUSTY_WLDISP" = "$XDG_RUNTIME_DIR/wayland-1" && "$DISPLAY" = :0 ]] || exit 10
[[ ! ${WAYLAND_DISPLAY+x} && ! ${SDL_VIDEODRIVER+x} && -n "$XKB_CONFIG_ROOT" ]] || exit 11
# eval semantics: quotes group words and $GAME expands in the wrapper.
[[ "$SETTING" = 'value with spaces' && "$1" = 'arg with spaces' && "$2" = "$PWD/data" ]] || exit 12
[[ "$LD_LIBRARY_PATH" = *"/lib_$ARCH"* ]] || exit 13
if [[ "$WP_32BIT" = 1 ]]; then
    [[ "$CRUSTY_LIBEGL" = /usr/lib32/libEGL.so.1 && "$CRUSTY_LIBSDL" = /usr/lib32/libSDL2-2.0.so.0 &&
       "$BOX86_LIBGL" = libGL.so.1 ]] || exit 14
    # The 32-bit Crusty only for the ARM program, through glibc's $PLATFORM.
    first="${LD_PRELOAD%%:*}"
    [[ "$first" = */'$PLATFORM'/0-libcrusty.so ]] || exit 15
    [[ "$(readlink "${first/'$PLATFORM'/v8l}")" = */lib_armhf//libcrusty.so ]] || exit 16
    [[ "$(readlink "${first/'$PLATFORM'/aarch64}")" = */compat/aarch64/libpwm-guard.so ]] || exit 17
else
    [[ "$LD_PRELOAD" = */lib_aarch64//libcrusty.so:/pak/compat/'$PLATFORM'/libpwm-guard.so ]] || exit 18
fi
exit 0
APP
chmod +x "$fixture/wp_weston" "$fixture/app"
cd "$fixture"
mkdir -p lib_aarch64
export GAME="$fixture"
for arch in 0 1; do
    name=aarch64
    [[ "$arch" = 0 ]] || name=armhf
    rm -f exit-code
    WP_32BIT="$arch" ARCH="$name" bash westonwrap.sh headless noop kiosk crusty \
        "SETTING='value with spaces'" ./app "'arg with spaces'" '$GAME/data'
    [[ "$(cat exit-code)" = 0 ]] || { echo "app failed with $(cat exit-code) (WP_32BIT=$arch)" >&2; exit 1; }
    rm -f xsocket
    ! pgrep -f "$fixture/wp_weston" >/dev/null || { echo "nested Weston left running" >&2; exit 1; }
    [[ -z "$(ls -A "$fixture" | grep '^leaf-wp-preload')" ]] || { echo "preload directory left behind" >&2; exit 1; }
done

# Background mode keeps the nested Weston until "westonwrap.sh cleanup".
WP_32BIT=0 bash westonwrap.sh headless noop kiosk crusty
pid="$(cat run/leaf-westonpack.pid)"
kill -0 "$pid"
rm -f xsocket
WP_32BIT=0 bash westonwrap.sh cleanup
for ((i = 0; i < 30; ++i)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
done
! kill -0 "$pid" 2>/dev/null || { echo "cleanup left the nested Weston running" >&2; exit 1; }
[[ ! -e run/leaf-westonpack.pid ]]
WP_32BIT=0 bash westonwrap.sh cleanup

if START_COMPOSITOR=0 WP_32BIT=0 bash westonwrap.sh headless noop kiosk crusty ./app >failure.log 2>&1; then
    exit 1
fi
grep -Fq 'Westonpack: XWayland did not start.' failure.log
printf '%s\n' "Westonpack: eval arguments, 32-bit preload by \$PLATFORM, background mode and cleanup passed."
