#!/usr/bin/env bash
# build-rp2350.sh - Durable, reproducible build of RP2350 usbliter8-t8027
# passthrough firmware (.uf2) for Waveshare RP2350-USB-A and other RP2350 boards.
#
# Pins:
#   - Source:    Pauli1Go/usbliter8-t8027 branch `passthrough` commit `973a047`
#   - Pico SDK:  2.2.0 (+ tinyusb)
#   - Toolchain: Arm GNU Toolchain 15.2.rel1 (CRITICAL: GCC 16.2.rel1 breaks
#                RP2350 PIO/USB timing and stalls on solid blue LED!)
#   - Flags:     264 MHz, USBLITER8_PASSTHROUGH=1, REDISCOVER_ATTEMPTS=30,
#                USBLITER8_RUN446_DEMOTE_CHECK=0
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$REPO/config.env" ] && source "$REPO/config.env" || source "$REPO/config.env.example"
# shellcheck disable=SC1091
source "$REPO/scripts/rp2350-board.sh"

while [ $# -gt 0 ]; do
    case "$1" in
        --board) RP2350_BOARD="${2:?--board requires a board name}"; shift 2 ;;
        --board=*)
            RP2350_BOARD="${1#*=}"
            [ -n "$RP2350_BOARD" ] || { echo "Error: --board requires a non-empty board name" >&2; exit 1; }
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--board <rp2350_board>]"
            echo "  Supported boards: waveshare_rp2350_usb_a (default), waveshare_rp2350_usb_c,"
            echo "  waveshare_rp2350_usb_cm, pico2, waveshare_rp2350_zero, pimoroni_tiny2350, or any RP2350 PICO_BOARD."
            exit 0
            ;;
        *) echo "Error: Unknown option: $1 (use --board <name>)" >&2; exit 1 ;;
    esac
done
rp2350_resolve_board "${RP2350_BOARD:-waveshare_rp2350_usb_a}"
if [ "$RP2350_BOARD" != "$RP2350_PICO_BOARD" ]; then
    echo "[*] RP2350 board: $RP2350_BOARD (Pico SDK target: $RP2350_PICO_BOARD)"
else
    echo "[*] RP2350 board: $RP2350_BOARD"
fi

USBLITER8_REPO="${USBLITER8_REPO:-https://github.com/Pauli1Go/usbliter8-t8027.git}"
USBLITER8_BRANCH="${USBLITER8_BRANCH:-passthrough}"
USBLITER8_COMMIT="${USBLITER8_COMMIT:-973a047}"
PICO_SDK_TAG="${PICO_SDK_TAG:-2.2.0}"
ARM_GCC_VER="${ARM_GCC_VER:-15.2.rel1}"

SRC_ROOT="$SCRATCH_DIR/src"
# Extract ARM toolchain on local APFS (ExFAT scratch volumes don't support hardlinks/symlinks in tarballs)
TOOLS_ROOT="${RP2350_TOOLS_ROOT:-$HOME/.cache/macosonipad/tools}"
mkdir -p "$SRC_ROOT" "$TOOLS_ROOT"
SRC="${USBLITER8_SRC:-$SRC_ROOT/usbliter8-t8027}"
OUT="$REPO/out/rp2350"
mkdir -p "$OUT"

# 1. Fetch & pin exact verified usbliter8-t8027 commit
if [ ! -d "$SRC/.git" ]; then
    echo "[*] Cloning usbliter8-t8027 ($USBLITER8_BRANCH @ $USBLITER8_COMMIT) into $SRC..."
    git clone -b "$USBLITER8_BRANCH" "$USBLITER8_REPO" "$SRC"
fi
find "$SRC/.git" -name '._*' -delete 2>/dev/null || true
if [ -n "$USBLITER8_COMMIT" ]; then
    if ! git -C "$SRC" cat-file -e "${USBLITER8_COMMIT}^{commit}" 2>/dev/null; then
        git -C "$SRC" fetch --unshallow origin "$USBLITER8_BRANCH" 2>/dev/null || \
            git -C "$SRC" fetch origin "$USBLITER8_BRANCH"
    fi
    git -C "$SRC" checkout --force --detach "$USBLITER8_COMMIT" >/dev/null 2>&1 || \
        git -C "$SRC" checkout --force "$USBLITER8_COMMIT"
fi
RESOLVED_COMMIT="$(git -C "$SRC" rev-parse --short HEAD)"
echo "[*] usbliter8-t8027 commit: $RESOLVED_COMMIT ($SRC)"

# 1b. Patch CMakeLists.txt, main.c, passthrough.c, & led.c for board portability & fast auto-rearm.
#     Touches ONLY CMake link libs, post-exploit idle/passthrough, and LED transitions (zero impact on PIO USB timing).
git -C "$SRC" checkout -- CMakeLists.txt main.c passthrough.c led.c exploit.c resources/shellcode_t8027.h pio_usb \
    >/dev/null 2>&1 || true
rp2350_add_boards "$SRC"
python3 - "$SRC/CMakeLists.txt" "$SRC/main.c" "$SRC/passthrough.c" "$SRC/led.c" <<'PY'
import sys
from pathlib import Path

cmake_p, main_p, pt_p, led_p = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4])
csrc = cmake_p.read_text()
# Only Waveshare NeoPixel boards include pico/status_led.h; linking pico_status_led unconditionally
# pulls in pico_cyw43_driver on CYW43 RP2350 boards (e.g. pico2_w) where lib/cyw43-driver is absent.
old_libs = """target_link_libraries(usbliter8
    pico_stdlib
    pico_status_led
    hardware_pwm
    pio_usb
)"""
new_libs = """target_link_libraries(usbliter8
    pico_stdlib
    hardware_pwm
    pio_usb
)
if (PICO_BOARD STREQUAL "waveshare_rp2350_usb_a" OR PICO_BOARD STREQUAL "waveshare_rp2350_zero")
    target_link_libraries(usbliter8 pico_status_led)
endif()"""
assert old_libs in csrc, "Could not match target_link_libraries in CMakeLists.txt"
cmake_p.write_text(csrc.replace(old_libs, new_libs, 1))

msrc = main_p.read_text()
psrc = pt_p.read_text()
lsrc = led_p.read_text()

old_idle = """__attribute__((noreturn))
static void idle_forever(void) {
    while (1) {
        sleep_ms(1000);
        uint64_t since = pt_gone_since_us;
        if (since && time_us_64() - since > 420ull * 1000 * 1000) {
            // core1 may be stuck in a host transfer; hand the board to picotool
            reset_usb_boot(0, 0);
        }
    }
}"""
new_idle = """__attribute__((noreturn))
static void idle_forever(void) {
    while (1) {
        sleep_ms(100);
        uint64_t since = pt_gone_since_us;
        if (since && time_us_64() - since > 300ull * 1000) {
            // macOSOniPad: fast auto-rearm back to steady orange once iPad unplugs
            watchdog_reboot(0, SRAM_END, 1);
            while (1) {}
        }
    }
}"""
assert old_idle in msrc, "Could not match idle_forever() in main.c"
msrc = msrc.replace(old_idle, new_idle, 1)

old_status = """static void go_status(void) {
    printf("\\nSTATUS: exploit failed, status device only (log + BOOTSEL)\\n");
    usb_bus_start(status_run, NULL);
    idle_forever();
}"""
new_status = """static void go_status(void) {
    printf("\\nSTATUS: exploit failed, auto-rearming in 1.5s\\n");
    sleep_ms(1500);
    watchdog_reboot(0, SRAM_END, 1);
    while (1) {}
}"""
assert old_status in msrc, "Could not match go_status() in main.c"
msrc = msrc.replace(old_status, new_status, 1)
main_p.write_text(msrc)

old_probe = "#define PROBE_MS        1000"
new_probe = "#define PROBE_MS        250"
assert old_probe in psrc, "Could not match PROBE_MS in passthrough.c"
psrc = psrc.replace(old_probe, new_probe, 1)

old_loop = """        // nothing else notices a phone that left while idle
        if (time_reached(probe_at)) {"""
new_loop = """        // fast disconnect detect when iPad is unplugged from USB-A
        if (!bus->root->connected) {
            phone_lost();
        } else if (time_reached(probe_at)) {"""
assert old_loop in psrc, "Could not match passthrough_run probe check in passthrough.c"
psrc = psrc.replace(old_loop, new_loop, 1)
pt_p.write_text(psrc)

# Hardware watchdog on LED_STATE_RUNNING (blue): runs purely in RP2350 silicon
# (zero CPU/timing overhead on exploit_run) and auto-reboots back to orange in 7.5s
# if the exploit or USB host ever stalls on solid blue LED.
assert '#include "led.h"' in lsrc, "Could not match led.h include in led.c"
lsrc = lsrc.replace('#include "led.h"', '#include "led.h"\n#include "hardware/watchdog.h"', 1)
old_run = """        case LED_STATE_RUNNING: {
            led_set_color(BLUE);
            // blinking here breaks reliability, IDK
            led_set_blinking(0);
            break;
        }

        case LED_STATE_SUCCESS: {
            led_set_color(GREEN);
            led_set_blinking(0);
            break;
        }

        case LED_STATE_ERROR: {
            led_set_color(RED);
            led_set_blinking(0);
            break;
        }"""
new_run = """        case LED_STATE_RUNNING: {
            led_set_color(BLUE);
            // blinking here breaks reliability, IDK
            led_set_blinking(0);
            watchdog_enable(7500, true);
            break;
        }

        case LED_STATE_SUCCESS: {
            watchdog_disable();
            led_set_color(GREEN);
            led_set_blinking(0);
            break;
        }

        case LED_STATE_ERROR: {
            watchdog_disable();
            led_set_color(RED);
            led_set_blinking(0);
            break;
        }"""
assert old_run in lsrc, "Could not match LED_STATE_RUNNING block in led.c"
lsrc = lsrc.replace(old_run, new_run, 1)

old_single = """        case LED_STATE_RUNNING: {
            led_set_breathing(false);
            led_set_blinking(100);
            break;
        }

        case LED_STATE_SUCCESS: {
            led_set_blinking(0);
            led_toggle(ENABLED);
            break;
        }

        case LED_STATE_ERROR: {
            led_set_blinking(0);
            led_toggle(DISABLED);
            break;
        }"""
new_single = """        case LED_STATE_RUNNING: {
            led_set_breathing(false);
            led_set_blinking(100);
            watchdog_enable(7500, true);
            break;
        }

        case LED_STATE_SUCCESS: {
            watchdog_disable();
            led_set_blinking(0);
            led_toggle(ENABLED);
            break;
        }

        case LED_STATE_ERROR: {
            watchdog_disable();
            led_set_blinking(0);
            led_toggle(DISABLED);
            break;
        }"""
assert old_single in lsrc, "Could not match LED_SINGLE_COLOR block in led.c"
lsrc = lsrc.replace(old_single, new_single, 1)

old_none = """#else

void led_init(void) {
}

void led_set_state(int state) {
}

#endif"""
new_none = """#else

void led_init(void) {
}

void led_set_state(int state) {
    switch (state) {
        case LED_STATE_RUNNING:
            watchdog_enable(7500, true);
            break;
        case LED_STATE_SUCCESS:
        case LED_STATE_ERROR:
            watchdog_disable();
            break;
        default:
            break;
    }
}

#endif"""
assert old_none in lsrc, "Could not match no-LED fallback block in led.c"
lsrc = lsrc.replace(old_none, new_none, 1)
led_p.write_text(lsrc)
print("[*] Patched main.c, passthrough.c, & led.c for fast auto-rearm (unplug <0.5s, error 1.5s, stuck blue 7.5s HW watchdog)")
PY

# 1c. A12X: wake the USB-C controller while the ROM starts again, otherwise it hangs and the iPad cannot charge
BOARD="$BOARD" MACOSONIPAD_ACE_WAKE="${MACOSONIPAD_ACE_WAKE:-auto}" \
    "$PYTHON" "$REPO/tools/usbliter8_ace_wake.py" "$SRC"

# 2. Fetch & pin Pico SDK 2.2.0 (+ tinyusb)
PICO_SDK_PATH="${PICO_SDK_PATH:-}"
if [ -z "$PICO_SDK_PATH" ]; then
    for cand in "$SRC_ROOT/pico-sdk" "$HOME/pico-sdk"; do
        if [ -f "$cand/pico_sdk_init.cmake" ]; then
            PICO_SDK_PATH="$cand"
            break
        fi
    done
fi
if [ -z "$PICO_SDK_PATH" ] || [ ! -f "$PICO_SDK_PATH/pico_sdk_init.cmake" ]; then
    PICO_SDK_PATH="$SRC_ROOT/pico-sdk"
    echo "[*] Cloning Pico SDK $PICO_SDK_TAG (+ tinyusb) into $PICO_SDK_PATH..."
    git clone --depth 1 -b "$PICO_SDK_TAG" https://github.com/raspberrypi/pico-sdk.git "$PICO_SDK_PATH"
    git -C "$PICO_SDK_PATH" submodule update --init --depth 1 lib/tinyusb
fi
rp2350_validate_sdk_board "$PICO_SDK_PATH" "$RP2350_PICO_BOARD" >/dev/null

# 3. Locate or auto-download pinned Arm GNU Toolchain 15.2.rel1
TOOLCHAIN="${PICO_TOOLCHAIN_PATH:-}"
if [ -z "$TOOLCHAIN" ]; then
    for cand in \
        "$TOOLS_ROOT/arm-gnu-toolchain-${ARM_GCC_VER}"* \
        /Applications/ArmGNUToolchain/15.2*/arm-none-eabi; do
        if [ -x "$cand/bin/arm-none-eabi-gcc" ]; then
            TOOLCHAIN="$cand"
            break
        fi
    done
fi

if [ -z "$TOOLCHAIN" ]; then
    HOST_ARCH="$(uname -m)"
    case "$HOST_ARCH" in
        arm64)  ARM_ARCH="darwin-arm64" ;;
        x86_64) ARM_ARCH="darwin-x86_64" ;;
        *) echo "Error: Unsupported host architecture: $HOST_ARCH" >&2; exit 1 ;;
    esac
    TARBALL="arm-gnu-toolchain-${ARM_GCC_VER}-${ARM_ARCH}-arm-none-eabi.tar.xz"
    URL="https://developer.arm.com/-/media/Files/downloads/gnu/${ARM_GCC_VER}/binrel/${TARBALL}"
    DEST_DIR="$TOOLS_ROOT/arm-gnu-toolchain-${ARM_GCC_VER}-${ARM_ARCH}-arm-none-eabi"
    if [ ! -x "$DEST_DIR/bin/arm-none-eabi-gcc" ]; then
        echo "[*] Downloading pinned Arm GNU Toolchain ${ARM_GCC_VER} (${ARM_ARCH})..."
        curl -fL --retry 3 "$URL" -o "$TOOLS_ROOT/$TARBALL"
        echo "[*] Extracting $TARBALL into $TOOLS_ROOT..."
        tar -xf "$TOOLS_ROOT/$TARBALL" -C "$TOOLS_ROOT"
        rm -f "$TOOLS_ROOT/$TARBALL"
    fi
    TOOLCHAIN="$DEST_DIR"
fi

if [ ! -x "$TOOLCHAIN/bin/arm-none-eabi-gcc" ]; then
    echo "Error: arm-none-eabi-gcc not found under $TOOLCHAIN/bin" >&2
    exit 1
fi

GCC_VER_STR="$("$TOOLCHAIN/bin/arm-none-eabi-gcc" --version | head -n 1)"
echo "[*] Toolchain: $GCC_VER_STR ($TOOLCHAIN)"
if [[ "$GCC_VER_STR" != *"15.2"* ]] && [ "${ALLOW_UNVERIFIED_GCC:-0}" != "1" ]; then
    echo "Error: Refusing to build with unverified compiler: $GCC_VER_STR" >&2
    echo "       GCC 16.x breaks RP2350 PIO/USB timing (stalls on solid blue LED)." >&2
    echo "       Unset PICO_TOOLCHAIN_PATH to auto-fetch pinned 15.2.rel1, or set ALLOW_UNVERIFIED_GCC=1." >&2
    exit 1
fi

# 4. Build both VDM-layout (default for macvdmtool/Tamarin-C/AutoDFU) and fallback-layout (.uf2)
BUILD="$SCRATCH_DIR/usbliter8_pt264_build"
rm -rf "${BUILD}_vdm" "${BUILD}_fallback"

for pair in "vdm:1" "fallback:0"; do
    tag="${pair%%:*}"
    lay="${pair#*:}"
    bdir="${BUILD}_${tag}"
    rm -rf "$bdir"
    echo "[*] Building usbliter8-t8027 passthrough ($RP2350_BOARD, T8027_RELAY_DFU_LAYOUT=$lay)..."
    cmake -S "$SRC" -B "$bdir" -G Ninja \
        -DPICO_BOARD="$RP2350_PICO_BOARD" \
        -DUSBLITER8_BOARD="$RP2350_USBLITER8_BOARD" \
        -DPICO_SDK_PATH="$PICO_SDK_PATH" \
        -DPICO_TOOLCHAIN_PATH="$TOOLCHAIN" \
        -DUSBLITER8_RP2350_SYS_KHZ=264000 \
        -DUSBLITER8_PASSTHROUGH=1 \
        -DUSBLITER8_RUN446_DEMOTE_CHECK=0 \
        -DREDISCOVER_ATTEMPTS=4 \
        -DT8027_RELAY_DFU_LAYOUT="$lay"
    cmake --build "$bdir" -j8
    cp "$bdir/usbliter8.uf2" "$OUT/usbliter8.${RP2350_BOARD}.pt264.${tag}.uf2"
    rm -rf "$bdir"
done

echo "[OK] Reproducible UF2s built (board=$RP2350_BOARD, commit=$RESOLVED_COMMIT, gcc=$GCC_VER_STR):"
ls -lh "$OUT"/usbliter8."${RP2350_BOARD}".pt264.*.uf2
shasum -a 256 "$OUT"/usbliter8."${RP2350_BOARD}".pt264.*.uf2
