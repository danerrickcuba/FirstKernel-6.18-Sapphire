#!/usr/bin/env bash
set -euo pipefail

WS_ROOT="${WS_ROOT:-$PWD}"
export VENDOR="$WS_ROOT/vendor"
SOC="$WS_ROOT/soc"
CREEK_SRC="/tmp/creek-oss"

echo "=== Importing creek drivers from XiaomiCreek/android_kernel_xiaomi_creek (cnb) ==="
rm -rf "$CREEK_SRC"
REPO_URL="https://github.com/XiaomiCreek/android_kernel_xiaomi_creek.git"
git clone --depth=1 --filter=blob:none --no-checkout --branch cnb "$REPO_URL" "$CREEK_SRC"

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
    src/kernel/drivers/usb/typec/tcpc \
    src/kernel/include
  git checkout cnb
)

# 1. Wire fs15xxx & sipa into 6.18-ported vendor/sapphire-audio
AUD_CODECS="$VENDOR/sapphire-audio/asoc/codecs"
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

# 2. Populate vendor/creek-extra + Xiaomi kernel headers
CREEK_EXTRA="$VENDOR/creek-extra"
rm -rf "$CREEK_EXTRA"
mkdir -p "$CREEK_EXTRA/include"

cp -a "$CREEK_SRC/src/kernel/include/"* "$CREEK_EXTRA/include/" 2>/dev/null || true
cp -a "$CREEK_SRC/src/kernel/drivers/input/fingerprints/silead" "$CREEK_EXTRA/"
cp -a "$CREEK_SRC/src/kernel/drivers/input/fingerprints/xiaomi_fp" "$CREEK_EXTRA/"
cp -a "$CREEK_SRC/src/kernel/drivers/leds/leds-subpmic-flash.c" "$CREEK_EXTRA/"
cp -a "$CREEK_SRC/src/kernel/drivers/power/supply/lc_chg" "$CREEK_EXTRA/"
[ -d "$CREEK_SRC/src/kernel/drivers/usb/typec/tcpc" ] && cp -a "$CREEK_SRC/src/kernel/drivers/usb/typec/tcpc" "$CREEK_EXTRA/"
[ -f "$VENDOR/sapphire-extra/lct_tp.c" ] && cp -a "$VENDOR/sapphire-extra/lct_tp"* "$CREEK_EXTRA/"

# 3. Create Linux 6.18 API compatibility header for 5.15 creek drivers
cat << 'COMPAT_EOF' > "$CREEK_EXTRA/creek_618_compat.h"
#ifndef _CREEK_618_COMPAT_H
#define _CREEK_618_COMPAT_H

#include <linux/string.h>
#include <linux/gpio.h>
#include <linux/hrtimer.h>
#include <linux/i2c.h>
#include <linux/platform_device.h>

#ifndef strlcpy
#define strlcpy strscpy
#endif

#ifndef devm_gpio_request
#define devm_gpio_request(dev, gpio, label) devm_gpio_request_one(dev, gpio, GPIOF_DIR_IN, label)
#endif

#define hrtimer_init(timer, clock_id, mode) hrtimer_setup(timer, NULL, clock_id, mode)

#endif /* _CREEK_618_COMPAT_H */
COMPAT_EOF

# 4. Patch 5.15 driver remove/probe signatures for Linux 6.18
python3 - << 'PY_EOF'
import glob, re

for path in glob.glob("/tmp/dummy") + glob.glob("ws/kernel_platform/vendor/creek-extra/**/*.c", recursive=True):
    pass

import os
base = os.environ.get("VENDOR", "vendor") + "/creek-extra"
for root, _, files in os.walk(base):
    for f in files:
        if not f.endswith(".c"):
            continue
        fp = os.path.join(root, f)
        txt = open(fp, errors="ignore").read()
        orig = txt
        # Fix platform_driver / i2c_driver remove returning int -> void in 6.18
        txt = re.sub(
            r'\b(?:static\s+)?int\s+([a-zA-Z0-9_]+_remove)\s*\(\s*struct\s+(platform_device|i2c_client|spi_device)\s*\*\s*([a-zA-Z0-9_]+)\s*\)',
            r'static void \1(struct \2 *\3)',
            txt
        )
        # Fix 2-arg i2c_driver probe -> 1-arg probe in 6.18
        txt = re.sub(
            r'\bstatic\s+int\s+([a-zA-Z0-9_]+_probe)\s*\(\s*struct\s+i2c_client\s*\*\s*([a-zA-Z0-9_]+)\s*,\s*const\s+struct\s+i2c_device_id\s*\*\s*[a-zA-Z0-9_]+\s*\)',
            r'static int \1(struct i2c_client *\2)',
            txt
        )
        if txt != orig:
            open(fp, "w").write(txt)
            print("Patched 6.18 driver signatures in:", fp)
PY_EOF

# 5. Generate Kbuild for creek-extra
cat << 'KB_EOF' > "$CREEK_EXTRA/Kbuild"
# SPDX-License-Identifier: GPL-2.0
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

ccflags-y += -include $(src)/creek_618_compat.h
ccflags-y += -I$(src) -I$(src)/include -I$(src)/lc_chg -I$(src)/lc_chg/charger_class -I$(src)/lc_chg/charger_policy -I$(src)/lc_chg/common -I$(src)/lc_chg/fuelgauge -I$(src)/silead -I$(src)/xiaomi_fp -I$(src)/tcpc/inc
ccflags-y += -I$(SOC)/include -I$(SOC)/include/uapi -I$(WS_ROOT)/qcom-modules/vendor/qcom/opensource/display-drivers/include
ccflags-y += -DCONFIG_TYPEC_SRC_CURR_DFT=1500 -DCONFIG_TYPEC_SNK_CURR_LIMIT=3000 -DCONFIG_USB_POWER_DELIVERY=1 -DCONFIG_TCPC_DBG_PRESTR=\"\" -DCONFIG_MTK_HANDLE_PPS_RDO_LV_CHANGE=1
ccflags-y += -Wno-error -Wno-format -Wno-implicit-fallthrough -Wno-missing-prototypes -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable -Wno-return-type
KB_EOF

rm -rf "$CREEK_SRC"
echo "=== creek drivers imported and 6.18-patched successfully ==="
