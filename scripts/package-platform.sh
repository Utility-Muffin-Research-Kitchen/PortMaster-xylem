#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
platform="$1"
cat_dir="$2"
case "$platform" in
    mlp1|rgdsplus) ;;
    *) exit 2 ;;
esac
package="build/$platform/package/PortMaster.pak"
rm -rf "$package"
mkdir -p "$package"/{bin,locks,vendor,compat/aarch64,compat/v8l}
cp -R pak/. "$package/"
cp -R patches overlays LICENSE LICENSES "$package/"
cp locks/portmaster-gui.lock.json "$package/locks/"
cp build/payload/{portmaster-payload.tar.gz,.leaf-xylem-stamp} "$package/vendor/"
cp "$cat_dir/res/font.ttf" "$package/res/"
cp "$cat_dir/res/font.LICENSE.txt" "$package/LICENSES/Catastrophe-font.txt"
cp "$cat_dir/LICENSE" "$package/LICENSES/Catastrophe.txt"
cp "build/$platform/bin/portmaster-settings" "$package/bin/"
cp build/compat/aarch64/libpwm-guard.so "$package/compat/aarch64/"
cp build/compat/armhf/libpwm-guard.so "$package/compat/v8l/"
# Leaf on xylem installs this pak for <board>-xylem; stock Leaf never lists it.
sed "s/@PLATFORM@/$platform/g" pak/pak.json > "$package/pak.json"
grep -q "\"platform\": \"$platform-xylem\"" "$package/pak.json"
find "$package" -type d -name __pycache__ -prune -exec rm -rf {} +
find "$package" -name .DS_Store -type f -delete
chmod 755 "$package"/*.sh "$package"/scripts/*.sh "$package"/compat/bin/fbset
