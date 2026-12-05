#!/bin/bash
set -eo pipefail
pak_dir="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
source "$pak_dir/scripts/common.sh"
leaf_pm_env
if [ "$#" -eq 0 ]; then
    set -- sync
fi
exec python3 "$pak_dir/scripts/maintenance.py" "$@"
