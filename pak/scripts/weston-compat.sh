#!/bin/bash
# westonwrap32.sh delegates to this same Westonpack launcher with WP_32BIT=1.
if [[ "${0##*/}" = westonwrap.sh && "${LEAF_DISPLAY_SERVER:-}" = wayland &&
      -n "${WAYLAND_DISPLAY:-}" && -r "$0" ]] &&
   grep -Fq 'eval "export CRUSTY_WLMODE=$rocknix_mode;' "$0" &&
   grep -Eq '^[[:space:]]+rocknix_mode=0[[:space:]]*$' "$0" &&
   grep -Eq '\./wp_weston .* -Swayland-5 --xwayland[[:space:]]*&$' "$0"; then
    if [[ "${1:-}" = cleanup ]]; then
        exit 0
    fi

    case "$WAYLAND_DISPLAY" in
        /*) leaf_wp_host_socket="$WAYLAND_DISPLAY" ;;
        *) leaf_wp_host_socket="${XDG_RUNTIME_DIR%/}/$WAYLAND_DISPLAY" ;;
    esac
    export XKB_CONFIG_ROOT="${XKB_CONFIG_ROOT:-/usr/share/X11/xkb}"
    if [[ "${WP_32BIT:-0}" = 1 ]]; then
        export CRUSTY_LIBEGL32="${CRUSTY_LIBEGL32:-/usr/lib32/libEGL.so.1}"
        export CRUSTY_LIBSDL32="${CRUSTY_LIBSDL32:-/usr/lib32/libSDL2-2.0.so.0}"
        export BOX86_LIBGL="${BOX86_LIBGL:-libGL.so.1}"
    fi

    leaf_wp_run() {
        local libs="$gllib_path:$WRAPPED_LIBRARY_PATH:$WRAPPED_LIBRARY_PATH_MALI:$WRAPPED_LIBRARY_PATH_PANFROST:$APP_LIBRARY_PATH"
        local preloads="${WRAPPED_PRELOAD:+$WRAPPED_PRELOAD:}${WRAPPED_PRELOAD_MALI:+$WRAPPED_PRELOAD_MALI:}${WRAPPED_PRELOAD_PANFROST:+$WRAPPED_PRELOAD_PANFROST:}"
        local program custom_preload=0
        local -a assignments=() elf=()

        while [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
            [[ "$1" != LD_PRELOAD=* ]] || custom_preload=1
            assignments+=("$1")
            shift
        done
        if [[ "${WP_32BIT:-0}" = 1 && "$custom_preload" = 0 &&
              "$gllib_preload" = */libcrusty.so && -x /lib/ld-linux-armhf.so.3 ]] &&
           program="$(command -v "${1:-}")" && [[ -f "$program" ]]; then
            read -r -a elf <<< "$(od -An -v -tu1 -N20 "$program" | tr '\n' ' ')"
            if [[ "${elf[*]:0:6}" = '127 69 76 70 1 1' && "${elf[*]:18:2}" = '40 0' ]]; then
                # Crusty is for the ARM child, not its aarch64 helper processes.
                shift
                env LD_LIBRARY_PATH="$libs" LD_PRELOAD="$preloads$LD_PRELOAD" "${assignments[@]}" \
                    /lib/ld-linux-armhf.so.3 --preload "$gllib_preload" "$program" "$@"
                return "$?"
            fi
        fi
        env LD_LIBRARY_PATH="$libs" LD_PRELOAD="$preloads${gllib_preload:+$gllib_preload:}$LD_PRELOAD" \
            "${assignments[@]}" "$@"
    }

    leaf_weston_pid=
    leaf_weston_wait=0
    leaf_wp_stop() {
        if [[ -n "$leaf_weston_pid" ]]; then
            kill "$leaf_weston_pid" 2>/dev/null || true
            wait "$leaf_weston_pid" 2>/dev/null || true
            leaf_weston_pid=
        fi
    }
    trap leaf_wp_stop EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT

    # Use the host Wayland socket for Crusty's output and the nested X server
    # for the game. Keep argv intact and leave $PLATFORM for glibc to expand.
    source <(sed \
        -e 's/^\([[:space:]]*\)rocknix_mode=0[[:space:]]*$/\1rocknix_mode=1/' \
        -e 's/^[[:space:]]*pkill -9 -f "wp_weston( |$)"[[:space:]]*$/    leaf_wp_stop/' \
        -e '/eval "export CRUSTY_WLMODE=/c\
    export CRUSTY_WLMODE=1 CRUSTY_WLDISP="$leaf_wp_host_socket" DISPLAY="$xsock"\
    unset WAYLAND_DISPLAY SDL_VIDEODRIVER\
    leaf_wp_run "${app_command[@]}"' \
        -e 's/app_command="\${@:5}"/app_command=("${@:5}")/' \
        -e '/^XWAYLAND_LD_LIBRARY_PATH=.* printenv$/d' \
        -e '/\.\/wp_weston .* -Swayland-5 --xwayland[[:space:]]*&$/s/-Swayland-5/-Sleaf-weston-$$/' \
        -e '/\.\/wp_weston .* --xwayland[[:space:]]*&$/a\
leaf_weston_pid=$!' \
        -e '/^while ! \[\[ -e \$xfile \]\]; do$/a\
    if ! kill -0 "$leaf_weston_pid" 2>/dev/null || (( ++leaf_weston_wait > 150 )); then\
        printf "%s\\n" "Westonpack: XWayland did not start." >&2\
        exit 1\
    fi' \
        "$0")
    exit "$?"
fi
