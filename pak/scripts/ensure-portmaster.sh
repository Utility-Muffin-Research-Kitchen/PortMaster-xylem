#!/bin/bash
set -eo pipefail
pak_dir="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
: "${USERDATA_PATH:?Leaf did not set USERDATA_PATH}"
live="$USERDATA_PATH/portmaster/PortMaster"
if [ -z "${1:-}" ] && [ -f "$live/PortMaster.sh" ] && [ -f "$live/mod_Leaf.txt" ] &&
   read -r bundled < "$pak_dir/vendor/.leaf-xylem-stamp" &&
   read -r installed < "$live/.leaf-xylem-stamp"; then
    # A settings update may have installed a different upstream tag, with
    # exactly the same pak version and adaptation hash.
    prefix="${bundled%-*}"
    suffix="${prefix##*-}-${bundled##*-}"
    if [ "$installed" = "$bundled" ] ||
       { [[ "$installed" = *-"$suffix" ]] &&
         [[ "${installed%-$suffix}" =~ ^[0-9]{4}[.-][0-9]{2}[.-][0-9]{2}-[0-9]{4}$ ]]; }; then
        exit 0
    fi
fi
exec python3 "$pak_dir/scripts/maintenance.py" "${1:-seed}"
