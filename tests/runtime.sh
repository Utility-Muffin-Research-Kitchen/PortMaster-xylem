#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/runtime
xylem_image="$1"
armhf_image="$2"
common=(--rm -v "$PWD:/src" -w /src)
preload='/src/build/mlp1/package/PortMaster.pak/compat/$PLATFORM/libpwm-guard.so'

docker run "${common[@]}" --platform linux/arm64 -e "TEST_PRELOAD=$preload" "$xylem_image" bash -ec '
    "$CC" -Wall -Wextra tests/preload.c -o build/runtime/preload64 -ldl
    LD_LIBRARY_PATH="/nonexistent:$SYSROOT/lib:$SYSROOT/usr/lib" \
    LD_PRELOAD="$TEST_PRELOAD" "$SYSROOT/lib/ld-linux-aarch64.so.1" \
        build/runtime/preload64 "/aarch64/"' > build/runtime/arm64.log 2>&1 ||
    { cat build/runtime/arm64.log >&2; exit 1; }
docker run "${common[@]}" --platform linux/arm/v7 -e "TEST_PRELOAD=$preload" "$armhf_image" bash -ec '
    gcc-12 -Wall -Wextra tests/preload.c -o build/runtime/preload32 -ldl
    LD_LIBRARY_PATH=/nonexistent LD_PRELOAD="$TEST_PRELOAD" \
        build/runtime/preload32 "/v8l/"' > build/runtime/armhf.log 2>&1 ||
    { cat build/runtime/armhf.log >&2; exit 1; }
if grep -Ei 'ld\.so|wrong ELF|preload.*ignored' build/runtime/{arm64,armhf}.log; then
    exit 1
fi
grep -h '/compat/.*libpwm-guard.so$' build/runtime/{arm64,armhf}.log
printf '%s\n' "Both loaders selected their own PWM guard without relying on LD_LIBRARY_PATH."

# The private input folder as Jawaka mounts it on xylem: a tmpfs with nodev.
# SYS_ADMIN is for the remount that lets it take nodes, as root has on a unit.
docker run "${common[@]}" --platform linux/arm64 --cap-add MKNOD --cap-add SYS_ADMIN \
    --security-opt apparmor=unconfined --device-cgroup-rule 'c 1:3 rwm' \
    --tmpfs /src/build/input-fixture:mode=0755 \
    --tmpfs /src/build/input-fixture/private-input:rw,nosuid,nodev,mode=0755 \
    "$xylem_image" bash tests/hotplug.sh

geometry="$(CAT_WINDOW_WIDTH=1024 CAT_WINDOW_HEIGHT=768 bash pak/compat/bin/fbset)"
[[ "$geometry" == *'geometry 1024 768 1024 768 32'* ]]
