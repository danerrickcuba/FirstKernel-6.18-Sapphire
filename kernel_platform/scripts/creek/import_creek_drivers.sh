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
    src/kernel/include
  git checkout cnb
)

# 1. Wire fs15xxx & sipa into 6.18-ported vendor/sapphire-audio
AUD_ROOT="$VENDOR/sapphire-audio"
AUD_CODECS="$AUD_ROOT/asoc/codecs"
cp -a "$CREEK_SRC/src/audio-kernel/asoc/codecs/fs15xxx" "$AUD_CODECS/"
cp -a "$CREEK_SRC/src/audio-kernel/asoc/codecs/sipa" "$AUD_CODECS/"
find "$AUD_CODECS/fs15xxx" "$AUD_CODECS/sipa" -name "*.symversions" -delete
sed -i 's/\bcrc32(/sipa_crc32(/g' "$AUD_CODECS/sipa/"*.h "$AUD_CODECS/sipa/"*.c 2>/dev/null || true
sed -i '1i #ifndef GPIOF_DIR_IN\n#define GPIOF_DIR_IN (1 << 0)\n#endif\n#ifndef devm_gpio_request_one\n#define devm_gpio_request_one(dev, gpio, flags, label) gpio_request_one(gpio, flags, label)\n#endif' "$AUD_CODECS/sipa/sipa.c"
sed -i 's/SND_SOC_DAIFMT_CBS_CFS/SND_SOC_DAIFMT_CBC_CFC/g; s/SND_SOC_DAIFMT_MASTER_MASK/SND_SOC_DAIFMT_CLOCK_PROVIDER_MASK/g' "$AUD_CODECS/sipa/"*.c 2>/dev/null || true


# Remove -Werror in codecs Kbuild and add fs15xxx/sipa to top-level audio Kbuild
sed -i 's/-Werror//g' "$AUD_CODECS/Kbuild"
if ! grep -q "asoc/codecs/fs15xxx/" "$AUD_ROOT/Kbuild"; then
  sed -i 's|asoc/codecs/lct_audio_info/|asoc/codecs/lct_audio_info/ asoc/codecs/fs15xxx/ asoc/codecs/sipa/|' "$AUD_ROOT/Kbuild"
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
[ -f "$VENDOR/sapphire-extra/lct_tp.c" ] && cp -a "$VENDOR/sapphire-extra/lct_tp"* "$CREEK_EXTRA/"

# 3. Create Linux 6.18 API compatibility header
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

#ifndef GPIOF_DIR_IN
#define GPIOF_DIR_IN (1 << 0)
#endif
#ifndef devm_gpio_request_one
#define devm_gpio_request_one(dev, gpio, flags, label) gpio_request_one(gpio, flags, label)
#endif
#ifndef devm_gpio_request
#define devm_gpio_request(dev, gpio, label) gpio_request_one(gpio, GPIOF_DIR_IN, label)
#endif

#define hrtimer_init(timer, clock_id, mode) hrtimer_setup(timer, NULL, clock_id, mode)

#endif /* _CREEK_618_COMPAT_H */
COMPAT_EOF

# 4. Patch 5.15 driver remove/probe signatures for Linux 6.18
python3 - << 'PY_EOF'
import os, re
base = os.environ["VENDOR"] + "/creek-extra"
for root, _, files in os.walk(base):
    for f in files:
        if not f.endswith(".c"):
            continue
        fp = os.path.join(root, f)
        txt = open(fp, errors="ignore").read()
        orig = txt
        txt = re.sub(
            r'\b(?:static\s+)?int\s+([a-zA-Z0-9_]+_remove)\s*\(\s*struct\s+(platform_device|i2c_client|spi_device)\s*\*\s*([a-zA-Z0-9_]+)\s*\)',
            r'static void \1(struct \2 *\3)',
            txt
        )
        txt = re.sub(
            r'\b(?:static\s+)?int\s+([a-zA-Z0-9_]+_probe)\s*\(\s*struct\s+i2c_client\s*\*\s*([a-zA-Z0-9_]+)\s*,\s*const\s+struct\s+i2c_device_id\s*\*\s*[a-zA-Z0-9_]+\s*\)',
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

ccflags-y += -include $(src)/creek_618_compat.h
ccflags-y += -I$(src) -I$(src)/include -I$(src)/lc_chg -I$(src)/lc_chg/charger_class -I$(src)/lc_chg/charger_policy -I$(src)/lc_chg/common -I$(src)/lc_chg/fuelgauge -I$(src)/silead -I$(src)/xiaomi_fp
ccflags-y += -I$(SOC)/include -I$(SOC)/include/uapi -I$(WS_ROOT)/qcom-modules/vendor/qcom/opensource/display-drivers/include
ccflags-y += -Wno-error -Wno-format -Wno-implicit-fallthrough -Wno-missing-prototypes -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable -Wno-return-type
KB_EOF

rm -rf "$CREEK_SRC"
echo "=== creek drivers imported and 6.18-patched successfully ==="
