#!/bin/bash
if [ -z "${BASH_VERSION:-}" ]; then
    exec /bin/bash "$0" "$@"
fi
set -eo pipefail
pak_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)"
source "$pak_dir/scripts/common.sh"
leaf_pm_env
export LEAF_PM_PAK_DIR="$pak_dir"
export PATH="/usr/gnu/bin:$PATH"
exec "$pak_dir/bin/portmaster-settings" "$@"
