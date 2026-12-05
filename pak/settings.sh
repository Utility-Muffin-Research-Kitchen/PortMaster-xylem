#!/bin/bash
if [ -z "${BASH_VERSION:-}" ]; then
    exec /bin/bash "$0" "$@"
fi
pak_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)" || exit 1
source "$pak_dir/scripts/common.sh" || exit 1
leaf_pm_require_xylem || exit 1
set -eo pipefail
leaf_pm_env
export LEAF_PM_PAK_DIR="$pak_dir"
export PATH="/usr/gnu/bin:$PATH"
exec "$pak_dir/bin/portmaster-settings" "$@"
