#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/cache build/payload
rm -rf build/payload/PortMaster
python3 pak/scripts/prepare_payload.py . build/cache/PortMaster.zip build/payload "$1"
cp build/payload/PortMaster/.leaf-xylem-stamp build/payload/
COPYFILE_DISABLE=1 tar -czf build/payload/portmaster-payload.tar.gz -C build/payload PortMaster
