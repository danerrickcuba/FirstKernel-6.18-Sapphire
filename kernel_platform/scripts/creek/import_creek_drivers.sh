#!/usr/bin/env bash
set -euo pipefail

WS_ROOT="${WS_ROOT:-$PWD}"
VENDOR="$WS_ROOT/vendor"
CREEK_SRC="/tmp/creek-oss"

echo "=== Importing creek drivers from XiaomiCreek/android_kernel_xiaomi_creek (cnb) ==="
rm -rf "$CREEK_SRC"
git clone --depth=1 --filter=blob:none --no-checkout --branch cnb \
  "https://github.com/XiaomiCreek/android_kernel_xiaomi_creek.git" "$CREEK_SRC"

(
  cd "$CREEK_SRC"
  git sparse-checkout init --cone
  git sparse-checkout set \
    src/audio-kernel/asoc/codecs/fs15xxx \
    src/audio-kernel/asoc/codecs/sipa \
    src/kernel/drivers/input/fingerprints/silead \
    src/kernel/drivers/input/fingerprints/xiaomi_fp \
    src/kernel/drivers/leds \
    src/kernel/drivers/power/supply/lc_chg \
    src/kernel/drivers/usb/typec/tcpc
  git checkout cnb
)

# 1. Wire fs15xxx & sipa into audio-kernel techpack
AUD_CODECS="$WS_ROOT/qcom-modules/vendor/qcom/opensource/audio-kernel/asoc/codecs"
cp -a "$CREEK_SRC/src/audio-kernel/asoc/codecs/fs15xxx" "$AUD_CODECS/"
cp -a "$CREEK_SRC/src/audio-kernel/asoc/codecs/sipa" "$AUD_CODECS/"
find "$AUD_CODECS/fs15xxx" "$AUD_CODECS/sipa" -name "*.symversions" -delete

if ! grep -q "fs15xxx/" "$AUD_CODECS/Kbuild"; then
  cat << 'AUD_EOF' >> "$AUD_CODECS/Kbuild"

# creek smart PA drivers
CONFIG_SND_SOC_FS15XXX := m
CONFIG_SND_SOC_SIPA := m
obj-m += fs15xxx/
obj-m += sipa/
AUD_EOF
fi

# 2. Populate vendor/creek-extra
CREEK_EXTRA="$VENDOR/creek-extra"
rm -rf "$CREEK_EXTRA"
mkdir -p "$CREEK_EXTRA"

cp -a "$CREEK_SRC/src/kernel/drivers/input/fingerprints/silead" "$CREEK_EXTRA/"
cp -a "$CREEK_SRC/src/kernel/drivers/input/fingerprints/xiaomi_fp" "$CREEK_EXTRA/"
cp -a "$CREEK_SRC/src/kernel/drivers/leds/leds-subpmic-flash.c" "$CREEK_EXTRA/"
cp -a "$CREEK_SRC/src/kernel/drivers/power/supply/lc_chg" "$CREEK_EXTRA/"
[ -d "$CREEK_SRC/src/kernel/drivers/usb/typec/tcpc" ] && cp -a "$CREEK_SRC/src/kernel/drivers/usb/typec/tcpc" "$CREEK_EXTRA/"
[ -f "$VENDOR/sapphire-extra/lct_tp.c" ] && cp -a "$VENDOR/sapphire-extra/lct_tp"* "$CREEK_EXTRA/"

# 3. Generate Kbuild for creek-extra (6.18 out-of-tree module build)
cat << 'KB_EOF' > "$CREEK_EXTRA/Kbuild"
# SPDX-License-Identifier: GPL-2.0
# creek (Redmi 15 4G / POCO M7 4G) out-of-tree drivers for Linux 6.18

CONFIG_LC_CHARGER_MANAGER := m
CONFIG_LC_CHARGER_CLASS := m
CONFIG_LC_CHARGER_IC := m
CONFIG_LC_SUBPMIC_SC6601A := m
CONFIG_LC_SUBPMIC_NU6601 := m
CONFIG_LC_SUBPMIC_SY6976 := m
CONFIG_LC_SUBPMIC_BASE := m
CONFIG_LC_CHARGEPUMP_BQ25960 := m
CONFIG_LC_CHARGEPUMP_SC853X := m
CONFIG_LC_BC12_SOFT := m
CONFIG_LC_FG_BQ28Z610 := m
CONFIG_LC_CHARGER_PARTITION := m
CONFIG_LEDS_SUBPMIC_FLASH := m
CONFIG_FINGERPRINT_SILEAD := m
CONFIG_XIAOMI_FINGERPRINT := m

export CONFIG_LC_CHARGER_MANAGER CONFIG_LC_CHARGER_CLASS CONFIG_LC_CHARGER_IC
export CONFIG_LC_SUBPMIC_SC6601A CONFIG_LC_SUBPMIC_NU6601 CONFIG_LC_SUBPMIC_SY6976
export CONFIG_LC_SUBPMIC_BASE CONFIG_LC_CHARGEPUMP_BQ25960 CONFIG_LC_CHARGEPUMP_SC853X
export CONFIG_LC_BC12_SOFT CONFIG_LC_FG_BQ28Z610 CONFIG_LC_CHARGER_PARTITION

obj-m += lc_chg/
obj-m += leds-subpmic-flash.o
obj-m += silead_fp.o
obj-m += xiaomi_fingerprint.o

silead_fp-y := silead/silead_fp.o silead/silead_fp_qcom.o
xiaomi_fingerprint-y := xiaomi_fp/xiaomi_fingerprint.o

ifneq ($(wildcard $(src)/lct_tp.c),)
obj-m += lct_tp.o
endif

ifneq ($(wildcard $(src)/tcpc/Makefile),)
CONFIG_TCPC_CLASS := m
CONFIG_TCPC_SC660X := m
CONFIG_TCPC_NU6601 := m
CONFIG_TCPC_BA41A := m
CONFIG_RT_PD_MANAGER := m
export CONFIG_TCPC_CLASS CONFIG_TCPC_SC660X CONFIG_TCPC_NU6601 CONFIG_TCPC_BA41A CONFIG_RT_PD_MANAGER
obj-m += tcpc/
endif

ccflags-y += -I$(src) -I$(src)/lc_chg -I$(src)/lc_chg/charger_class -I$(src)/lc_chg/charger_policy -I$(src)/lc_chg/common -I$(src)/lc_chg/fuelgauge -I$(src)/silead -I$(src)/xiaomi_fp
ccflags-y += -I$(SOC)/include -I$(SOC)/include/uapi
ccflags-y += -Wno-error -Wno-format -Wno-implicit-fallthrough -Wno-missing-prototypes -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable
KB_EOF

rm -rf "$CREEK_SRC"
echo "=== creek drivers imported successfully ==="
