SHELL := /bin/bash
VERSION := 0.1.1
PLATFORM ?= mlp1
# Catastrophe on its xylem branch. A clean clone fetches exactly this commit,
# and fetches again when the pin changes.
CATASTROPHE_REF := 24ea547c6e96475d23ec3b67b42f68b604fce22a
CAT_FETCHED := $(CURDIR)/build/deps/Catastrophe
CATASTROPHE_DIR ?= $(CAT_FETCHED)
CATASTROPHE_DIR := $(abspath $(CATASTROPHE_DIR))
ifeq ($(CATASTROPHE_DIR),$(CAT_FETCHED))
CAT_READY := $(CAT_FETCHED)/.leaf-ref-$(CATASTROPHE_REF)
else
CAT_READY := $(CATASTROPHE_DIR)/include/catastrophe.h
endif
# The xylem toolchain image by digest (xylem-toolchain README); tags move.
XYLEM_IMAGE ?= ghcr.io/utility-muffin-research-kitchen/xylem-toolchain@sha256:7d4e3f6114ce568d9af89eea6e5531546e014ca890013632eee77beabb5fd53f
ARMHF_IMAGE ?= portmaster-xylem-armhf:bookworm
LEAF_DIR ?= ../Leaf
SDL_DEPS := sdl2 SDL2_ttf SDL2_image
C_FLAGS := -std=gnu11 -O2 -Wall -Wextra -Wno-unused-parameter
PLATFORM_mlp1 := MLP1
PLATFORM_rgdsplus := RGDSPLUS
XT := docker run --rm --platform linux/arm64 -v "$(CURDIR):/src" -w /src "$(XYLEM_IMAGE)"
AT := docker run --rm --platform linux/arm/v7 -v "$(CURDIR):/src" -w /src "$(ARMHF_IMAGE)"
PAYLOAD := build/payload/portmaster-payload.tar.gz
PATCH_FILES := $(wildcard patches/portmaster-gui/*.patch) $(wildcard overlays/*txt overlays/pylibs/harbourmaster/*.py)
PACKAGE_FILES := $(filter-out %/__pycache__,$(wildcard pak/* pak/scripts/* pak/compat/bin/* pak/res/*)) $(wildcard LICENSES/*) LICENSE

.PHONY: all native package-platform dist-pakrat test check-versions check-leaf test-runtime clean

all: native
native: build/native/bin/portmaster-settings

ifeq ($(CATASTROPHE_DIR),$(CAT_FETCHED))
$(CAT_READY):
	rm -rf "$(CAT_FETCHED)"
	@mkdir -p "$(CAT_FETCHED)"
	git -C "$(CAT_FETCHED)" init --quiet
	git -C "$(CAT_FETCHED)" fetch --quiet --depth=1 https://github.com/Utility-Muffin-Research-Kitchen/Catastrophe.git $(CATASTROPHE_REF)
	git -C "$(CAT_FETCHED)" checkout --quiet --detach FETCH_HEAD
	@touch "$@"
else
$(CAT_READY):
	@echo "Catastrophe was not found at $(CATASTROPHE_DIR)" >&2; exit 1
endif

build/native/bin/portmaster-settings: src/settings.c $(CAT_READY) Makefile
	@mkdir -p "$(@D)"
	$(CC) $(C_FLAGS) -I"$(CATASTROPHE_DIR)/include" -I"$(CATASTROPHE_DIR)/include/cjson" \
		$$(pkg-config --cflags $(SDL_DEPS)) -o "$@" "$<" "$(CATASTROPHE_DIR)/include/cjson/cJSON.c" \
		$$(pkg-config --libs $(SDL_DEPS)) -lm -pthread $(if $(filter Darwin,$(shell uname -s)),-lobjc)

build/mlp1/bin/portmaster-settings build/rgdsplus/bin/portmaster-settings: build/%/bin/portmaster-settings: src/settings.c $(CAT_READY) Makefile
	@mkdir -p "$(@D)"
	docker run --rm --platform linux/arm64 -v "$(CURDIR):/src" \
		-v "$(CATASTROPHE_DIR):/catastrophe:ro" -w /src "$(XYLEM_IMAGE)" \
		bash -ec '"$$CC" $(C_FLAGS) -DPLATFORM_$(PLATFORM_$*) -I/catastrophe/include -I/catastrophe/include/cjson \
		$$(pkg-config --cflags $(SDL_DEPS)) -o "$@" "$<" /catastrophe/include/cjson/cJSON.c \
		$$(pkg-config --libs $(SDL_DEPS)) -lm -pthread; "$$STRIP" "$@"'

$(PAYLOAD): locks/portmaster-gui.lock.json $(PATCH_FILES) scripts/fetch-and-patch-portmaster.sh pak/scripts/prepare_payload.py Makefile
	bash scripts/fetch-and-patch-portmaster.sh "$(VERSION)"

build/compat/aarch64/libpwm-guard.so: compat/pwm-guard.c Makefile
	@mkdir -p "$(@D)"
	$(XT) bash -ec '"$$CC" $(C_FLAGS) -shared -fPIC -Wl,-soname,libpwm-guard.so -o "$@" "$<" -ldl; "$$STRIP" "$@"'

build/compat/.armhf-toolchain: compat/Dockerfile.armhf
	@mkdir -p "$(@D)"
	docker build --quiet --platform linux/arm/v7 -t "$(ARMHF_IMAGE)" -f "$<" compat
	@touch "$@"

build/compat/armhf/libpwm-guard.so: compat/pwm-guard.c build/compat/.armhf-toolchain Makefile
	@mkdir -p "$(@D)"
	$(AT) sh -ec 'gcc-12 $(C_FLAGS) -shared -fPIC -Wl,-soname,libpwm-guard.so -o "$@" "$<" -ldl; strip "$@"'

build/mlp1/package/.assembled build/rgdsplus/package/.assembled: build/%/package/.assembled: build/%/bin/portmaster-settings $(PAYLOAD) $(PACKAGE_FILES) $(PATCH_FILES) build/compat/aarch64/libpwm-guard.so build/compat/armhf/libpwm-guard.so scripts/package-platform.sh Makefile
	bash scripts/package-platform.sh "$*" "$(CATASTROPHE_DIR)"
	@touch "$@"

ifeq ($(filter $(PLATFORM),mlp1 rgdsplus),)
package-platform:
	@echo "Choose PLATFORM=mlp1 or PLATFORM=rgdsplus." >&2; exit 1
else
package-platform: build/$(PLATFORM)/package/.assembled
	@echo "build/$(PLATFORM)/package/PortMaster.pak"
endif

dist/PortMaster.mlp1-xylem.pak.zip dist/PortMaster.rgdsplus-xylem.pak.zip: dist/PortMaster.%-xylem.pak.zip: build/%/package/.assembled
	@mkdir -p dist
	@rm -f "$@"
	cd build/$*/package && zip -Xqr "../../../$@" PortMaster.pak

dist-pakrat: dist/PortMaster.mlp1-xylem.pak.zip dist/PortMaster.rgdsplus-xylem.pak.zip
	@shasum -a 256 $^

check-versions:
	@python3 -c 'import json, sys; \
	pak = json.load(open("pak/pak.json"))["pak_version"]; \
	store = {p["version"] for p in json.load(open("pakrat.json"))["leaf"]["packages"]}; \
	ok = pak == "$(VERSION)" and store == {"$(VERSION)"}; \
	print("Versions agree: $(VERSION)" if ok else \
	      f"Versions disagree: Makefile $(VERSION), pak/pak.json {pak}, pakrat.json {sorted(store)}"); \
	sys.exit(not ok)'

check-leaf:
	@if [ ! -f "$(LEAF_DIR)/scripts/validate-logsafe-wrappers.py" ] || \
	    [ ! -f "$(LEAF_DIR)/scripts/validate-input-roster-policy.py" ]; then \
		echo "Leaf's validators were not found in $(LEAF_DIR)/scripts. Set LEAF_DIR to a Leaf checkout, for example: make test LEAF_DIR=/path/to/Leaf" >&2; \
		exit 1; fi

test: check-versions check-leaf native $(PAYLOAD)
	python3 -B tests/fixtures.py
	bash tests/weston-compat.sh
	python3 "$(LEAF_DIR)/scripts/validate-logsafe-wrappers.py" pak
	python3 "$(LEAF_DIR)/scripts/validate-input-roster-policy.py" pak

test-runtime: build/mlp1/package/.assembled
	bash tests/runtime.sh "$(XYLEM_IMAGE)" "$(ARMHF_IMAGE)"
	bash tests/launch-in-docker.sh "$(XYLEM_IMAGE)"
	bash tests/gui-in-docker.sh "$(XYLEM_IMAGE)"

clean:
	rm -rf build dist
