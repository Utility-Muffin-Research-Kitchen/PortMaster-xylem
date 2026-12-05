#!/bin/bash
# Westonpack (westonwrap.sh 0.2.7) on Leaf's Weston. launch-port.sh sets
# BASH_ENV to this file, so it runs first in every bash a port starts, and it
# acts only inside a westonwrap.sh it recognises. westonwrap32.sh delegates to
# the same launcher with WP_32BIT=1.
if [[ "${0##*/}" = westonwrap.sh && "${LEAF_DISPLAY_SERVER:-}" = wayland &&
      -n "${WAYLAND_DISPLAY:-}" && -r "$0" ]] &&
   grep -Fq 'eval "export CRUSTY_WLMODE=$rocknix_mode;' "$0" &&
   grep -Eq '^[[:space:]]+rocknix_mode=0[[:space:]]*$' "$0" &&
   grep -Fq 'pkill -9 -f "wp_weston( |$)"' "$0" &&
   grep -Fq 'No command to wrap specified, going into the background' "$0" &&
   grep -Eq '\./wp_weston .* -Swayland-5 --xwayland[[:space:]]*&$' "$0"; then
    case "$WAYLAND_DISPLAY" in
        /*) leaf_wp_host_socket="$WAYLAND_DISPLAY" ;;
        *) leaf_wp_host_socket="${XDG_RUNTIME_DIR%/}/$WAYLAND_DISPLAY" ;;
    esac
    # Background mode leaves the nested Weston running for a later
    # "westonwrap.sh cleanup", which finds it through this file.
    leaf_wp_pidfile="${XDG_RUNTIME_DIR:-/tmp}/leaf-westonpack.pid"
    leaf_wp_compat="$(cd -- "${BASH_SOURCE[0]%/*}/../compat" 2>/dev/null && pwd -P)"
    leaf_weston_pid=
    leaf_weston_wait=0
    leaf_wp_detached=0
    leaf_wp_preload_dir=

    leaf_wp_stop() {
        local pid="$leaf_weston_pid" own=1 tick
        if [[ -z "$pid" && -r "$leaf_wp_pidfile" ]]; then
            own=0
            read -r pid < "$leaf_wp_pidfile" || pid=
            # Only ever a Westonpack compositor, never Leaf's own Weston.
            if ! [[ "$pid" =~ ^[0-9]+$ ]] ||
               ! { tr '\0' ' ' 2>/dev/null < "/proc/$pid/cmdline" ||
                   ps -o command= -p "$pid" 2>/dev/null; } | grep -q 'wp_weston '; then
                pid=
            fi
            rm -f "$leaf_wp_pidfile"
        fi
        if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
            if [[ "$own" = 1 ]]; then
                wait "$pid" 2>/dev/null || true
            else
                for ((tick = 0; tick < 20; ++tick)); do
                    kill -0 "$pid" 2>/dev/null || break
                    sleep 0.1
                done
                kill -KILL "$pid" 2>/dev/null || true
            fi
        fi
        leaf_weston_pid=
    }

    leaf_wp_background() {
        if [[ -n "$leaf_weston_pid" ]] && printf '%s\n' "$leaf_weston_pid" > "$leaf_wp_pidfile"; then
            leaf_wp_detached=1
        fi
    }

    leaf_wp_exit() {
        [[ "$leaf_wp_detached" = 1 ]] || leaf_wp_stop
        [[ -z "$leaf_wp_preload_dir" ]] || rm -rf "$leaf_wp_preload_dir"
    }

    # Westonwrap's own library and preload environment. In 32-bit mode the
    # graphics preloads are for the ARM program only: each goes in a
    # directory per glibc $PLATFORM, and the aarch64 helpers on the way (bash,
    # env) get the PWM guard they already preload instead, so no loader sees
    # the wrong ELF class.
    leaf_wp_env() {
        local preloads="${WRAPPED_PRELOAD:+$WRAPPED_PRELOAD:}${WRAPPED_PRELOAD_MALI:+$WRAPPED_PRELOAD_MALI:}${WRAPPED_PRELOAD_PANFROST:+$WRAPPED_PRELOAD_PANFROST:}"
        local gl="${gllib_preload:-}" entry name list= index=0
        export LD_LIBRARY_PATH="$gllib_path:$WRAPPED_LIBRARY_PATH:$WRAPPED_LIBRARY_PATH_MALI:$WRAPPED_LIBRARY_PATH_PANFROST:$APP_LIBRARY_PATH"
        if [[ "${WP_32BIT:-0}" = 1 && -n "$gl" ]] &&
           leaf_wp_preload_dir="$(mktemp -d "${TMPDIR:-/tmp}/leaf-wp-preload.XXXXXX")" &&
           mkdir "$leaf_wp_preload_dir/v8l" "$leaf_wp_preload_dir/aarch64"; then
            local -a entries
            IFS=: read -r -a entries <<< "$gl"
            for entry in "${entries[@]}"; do
                [[ -n "$entry" ]] || continue
                name="$((index++))-${entry##*/}"
                ln -s "$entry" "$leaf_wp_preload_dir/v8l/$name"
                ln -s "$leaf_wp_compat/aarch64/libpwm-guard.so" "$leaf_wp_preload_dir/aarch64/$name"
                list="$list$leaf_wp_preload_dir/\$PLATFORM/$name:"
            done
            gl="${list%:}"
        fi
        export LD_PRELOAD="$preloads${gl:+$gl:}${LD_PRELOAD:-}"
        LD_PRELOAD="${LD_PRELOAD%:}"
    }

    if [[ "${1:-}" = cleanup ]]; then
        leaf_wp_stop
        exit 0
    fi

    export XKB_CONFIG_ROOT="${XKB_CONFIG_ROOT:-/usr/share/X11/xkb}"
    if [[ "${WP_32BIT:-0}" = 1 ]]; then
        export CRUSTY_LIBEGL32="${CRUSTY_LIBEGL32:-/usr/lib32/libEGL.so.1}"
        export CRUSTY_LIBSDL32="${CRUSTY_LIBSDL32:-/usr/lib32/libSDL2-2.0.so.0}"
        export BOX86_LIBGL="${BOX86_LIBGL:-libGL.so.1}"
    fi
    trap leaf_wp_exit EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT

    # Run the nested Weston and XWayland on a socket of its own, and give the
    # game the host Wayland socket for Crusty's output. Westonwrap's pkill of
    # every wp_weston becomes a stop of this one, and $app_command keeps
    # Westonwrap's eval semantics.
    source <(sed \
        -e 's/^\([[:space:]]*\)rocknix_mode=0[[:space:]]*$/\1rocknix_mode=1/' \
        -e 's/^[[:space:]]*pkill -9 -f "wp_weston( |$)"[[:space:]]*$/    leaf_wp_stop/' \
        -e '/eval "export CRUSTY_WLMODE=/c\
    export CRUSTY_WLMODE=1 CRUSTY_WLDISP="$leaf_wp_host_socket" DISPLAY="$xsock"\
    unset WAYLAND_DISPLAY SDL_VIDEODRIVER\
    leaf_wp_env\
    eval "$app_command"' \
        -e '/^XWAYLAND_LD_LIBRARY_PATH=.* printenv$/d' \
        -e '/\.\/wp_weston .* -Swayland-5 --xwayland[[:space:]]*&$/s/-Swayland-5/-Sleaf-weston-$$/' \
        -e '/\.\/wp_weston .* --xwayland[[:space:]]*&$/a\
leaf_weston_pid=$!' \
        -e '/No command to wrap specified, going into the background/a\
    leaf_wp_background' \
        -e '/^while ! \[\[ -e \$xfile \]\]; do$/a\
    if ! kill -0 "$leaf_weston_pid" 2>/dev/null || (( ++leaf_weston_wait > 150 )); then\
        printf "%s\\n" "Westonpack: XWayland did not start." >&2\
        exit 1\
    fi' \
        "$0")
    exit "$?"
fi
