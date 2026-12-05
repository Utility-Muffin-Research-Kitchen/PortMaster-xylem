#!/bin/bash
# BASH_ENV is scoped to the port process group. A direct shell invocation of
# Westonpack (including the 32-bit shim) reaches this before the wrapper runs.
if [[ "${0##*/}" = westonwrap.sh && "${LEAF_DISPLAY_SERVER:-}" = wayland &&
      -n "${WAYLAND_DISPLAY:-}" && -r "$0" ]]; then
    _leaf_wp_hash="$(sha256sum -- "$0")"
    if [[ "${_leaf_wp_hash%% *}" = b1f879c4099c8aa8513ed04e2cd26ef53f457745a17310304ae414733626a2bc ]]; then
        # This cleanup belongs to the port's process group, not other sessions.
        if [[ "${1:-}" = cleanup ]]; then
            exit 0
        fi
        _leaf_game=("${@:5}")
        _leaf_env=()
        while [[ "${_leaf_game[0]:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
            if [[ "${_leaf_game[0]}" != LD_PRELOAD=* ]]; then
                _leaf_env+=("${_leaf_game[0]}")
            fi
            _leaf_game=("${_leaf_game[@]:1}")
        done
        if [[ "${_leaf_game[0]##*/}" = godot* && -x "${_leaf_game[0]}" ]]; then
            exec /usr/bin/env "${_leaf_env[@]}" SDL_VIDEODRIVER=wayland \
                CRUSTY_WLMODE=1 CRUSTY_WLDISP="$WAYLAND_DISPLAY" "${_leaf_game[@]}"
        fi
        # Westonpack 0.2.7.1 overwrites CRUSTY_WLMODE. Select its Mali Wayland
        # branch in memory; keep $0 and arguments so its mounts still work.
        source <(sed \
            -e 's/^    rocknix_mode=0$/    rocknix_mode=1/' \
            -e 's/^    pkill -9 -f "wp_weston( |$)"$/    if [ -n "${leaf_weston_pid:-}" ]; then kill "$leaf_weston_pid" 2>\/dev\/null || true; fi/' \
            -e '/CRUSTY_SHOW_CURSOR=0 .*wp_weston .*--xwayland &$/a\
leaf_weston_pid=$!' \
            -e 's|export LD_LIBRARY_PATH=\$gllib_path|export LD_LIBRARY_PATH=$LEAF_PM_COMPAT_LIBS:$gllib_path|' \
            "$0")
        exit "$?"
    fi
    unset _leaf_wp_hash
fi
