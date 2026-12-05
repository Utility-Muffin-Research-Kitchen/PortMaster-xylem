#!/bin/bash
set -eo pipefail
pak_dir="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
source "$pak_dir/scripts/common.sh"
leaf_pm_env
exec python3 "$pak_dir/scripts/maintenance.py" "${1:-sync}"
