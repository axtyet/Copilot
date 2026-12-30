#!/usr/bin/env bash
# rp2350-board.sh - Shared RP2350 board resolution, SDK validation, and metadata.
# Sourced by source/run.sh, source/scripts/build-rp2350.sh, and source/scripts/build-rp2350-stick.sh.

rp2350_resolve_board() {
    local raw="${1:-${RP2350_BOARD:-waveshare_rp2350_usb_a}}"
    if [[ ! "$raw" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
        echo "Error: Invalid RP2350_BOARD '$raw' (must start with an alphanumeric character; allowed: letters, digits, '_', '-', '.')." >&2
        return 1
    fi

    case "$raw" in
        pico|pico_w|*rp2040*|*RP2040*)
            echo "Error: '$raw' is an RP2040 board; macOSOniPad requires an RP2350 board (e.g. waveshare_rp2350_usb_a, waveshare_rp2350_usb_c, waveshare_rp2350_usb_cm, pico2, waveshare_rp2350_zero, pimoroni_tiny2350)." >&2
            return 1
            ;;
    esac

    RP2350_BOARD="$raw"
    RP2350_PICO_BOARD="$raw"
    RP2350_USBLITER8_BOARD=""
    RP2350_LED_TYPE="none"
    RP2350_PIO_PINS="GP12 (D+) / GP13 (D-)"

    case "$raw" in
        waveshare_rp2350_usb_a)
            RP2350_BOARD_LABEL="Waveshare RP2350-USB-A"
            RP2350_LED_TYPE="rgb"
            ;;
        waveshare_rp2350_usb_c)
            # Electrically identical to RP2350-USB-A (RP2350A, 2 MiB flash, GP12/GP13 PIO-USB, GP16 WS2812)
            RP2350_PICO_BOARD="waveshare_rp2350_usb_a"
            RP2350_BOARD_LABEL="Waveshare RP2350-USB-C"
            RP2350_LED_TYPE="rgb"
            ;;
        waveshare_rp2350_usb_cm)
            # USB-A board with a USB-C plug: D+ and D- are swapped, and the iPad has to lose
            # power once after the exploit (USBLITER8_STICK_REPLUG). No header in the Pico SDK.
            RP2350_PICO_BOARD="waveshare_rp2350_usb_a"
            RP2350_USBLITER8_BOARD="$raw"
            RP2350_BOARD_LABEL="Waveshare RP2350-USB-CM"
            RP2350_LED_TYPE="rgb"
            RP2350_PIO_PINS="GP13 (D+) / GP12 (D-)"
            ;;
        waveshare_rp2350_zero)
            RP2350_BOARD_LABEL="Waveshare RP2350-Zero"
            RP2350_LED_TYPE="rgb"
            ;;
        pico2)
            RP2350_BOARD_LABEL="Raspberry Pi Pico 2"
            RP2350_LED_TYPE="single"
            ;;
        pimoroni_tiny2350)
            RP2350_BOARD_LABEL="Pimoroni Tiny 2350"
            RP2350_LED_TYPE="rgb"
            RP2350_PIO_PINS="GP2 (D+) / GP3 (D-)"
            ;;
        *)
            RP2350_BOARD_LABEL="$raw (RP2350)"
            ;;
    esac
    RP2350_USBLITER8_BOARD="${RP2350_USBLITER8_BOARD:-$RP2350_PICO_BOARD}"
    export RP2350_BOARD RP2350_PICO_BOARD RP2350_USBLITER8_BOARD RP2350_BOARD_LABEL RP2350_LED_TYPE RP2350_PIO_PINS
}

# Teach a clean usbliter8-t8027 source tree the boards it has no definition for.
# USBLITER8_BOARD picks boards/<name>.cmake, PICO_BOARD stays the Pico SDK's name.
rp2350_add_boards() {
    python3 - "$1" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1])

def replace(path, *pairs):
    text = path.read_text()
    for old, new in pairs:
        assert text.count(old) == 1, f"Could not match in {path.name}: {old!r}"
        text = text.replace(old, new)
    path.write_text(text)

replace(src / "CMakeLists.txt", (
    "SET(BOARD_DEFINITION ${CMAKE_SOURCE_DIR}/boards/${PICO_BOARD}.cmake)\n",
    """if (NOT DEFINED USBLITER8_BOARD)
    set(USBLITER8_BOARD ${PICO_BOARD})
endif()
SET(BOARD_DEFINITION ${CMAKE_SOURCE_DIR}/boards/${USBLITER8_BOARD}.cmake)
"""))
replace(src / "pio_usb/src/pio_usb_configuration.h",
    ("#define PIO_USB_TX_DEFAULT 0\n",
     """#ifndef PIO_USB_PINOUT_DEFAULT
#define PIO_USB_PINOUT_DEFAULT PIO_USB_PINOUT_DPDM
#endif

#define PIO_USB_TX_DEFAULT 0
"""),
    ("PIO_USB_DEBUG_PIN_NONE, false, PIO_USB_PINOUT_DPDM ",
     "PIO_USB_DEBUG_PIN_NONE, false, PIO_USB_PINOUT_DEFAULT "))
replace(src / "main.c", ("PIO_USB_DP_PIN_DEFAULT, PIO_USB_DP_PIN_DEFAULT + 1);",
    "PIO_USB_DP_PIN_DEFAULT,\n           PIO_USB_DP_PIN_DEFAULT + (PIO_USB_PINOUT_DEFAULT == PIO_USB_PINOUT_DPDM ? 1 : -1));"))
(src / "boards/waveshare_rp2350_usb_cm.cmake").write_text(
    """# USB-C plug, D+ and D- swapped against the USB-A board: D+ = GP13, D- = GP12
add_compile_definitions(
    BOARD_NAME="Waveshare RP2350 USB-CM"
    PIO_USB_DP_PIN_DEFAULT=13
    PIO_USB_PINOUT_DEFAULT=PIO_USB_PINOUT_DMDP
    LED_NEOPIXEL=1
    LED_RED_GREEN_SWAPPED=1
    USBLITER8_STICK_REPLUG=1
)
""")
PY
}

# Validate that <pico_board> exists in <pico_sdk_path>, targets RP2350 (not RP2040),
# and print its PICO_FLASH_SIZE_BYTES (failing closed if flash size cannot be determined,
# unless RP2350_FLASH_SIZE_BYTES is explicitly set).
rp2350_validate_sdk_board() {
    local sdk_path="$1"
    local pico_board="$2"
    python3 - "$sdk_path" "$pico_board" <<'PY'
import ast, operator, os, re, sys
from pathlib import Path

sdk = Path(sys.argv[1])
board = sys.argv[2]
boards_dir = sdk / "src" / "boards" / "include" / "boards"
header = boards_dir / f"{board}.h"
if not header.is_file():
    sys.stderr.write(
        f"Error: Unknown Pico SDK board '{board}' (not found at {header}).\n"
        "       Common RP2350 boards: waveshare_rp2350_usb_a, waveshare_rp2350_usb_c, waveshare_rp2350_usb_cm, "
        "pico2, waveshare_rp2350_zero, pimoroni_tiny2350\n"
    )
    sys.exit(1)

seen = set()
is_rp2350 = False
flash_bytes = None

def eval_int_expr(expr: str):
    expr = re.sub(r"(?i)\b([0-9]+|0x[0-9a-f]+)[ul]+\b", r"\1", expr.strip())
    ops = {
        ast.Add: operator.add, ast.Sub: operator.sub,
        ast.Mult: operator.mul, ast.Div: operator.floordiv,
        ast.LShift: operator.lshift, ast.RShift: operator.rshift,
    }
    def _eval(node):
        if isinstance(node, ast.Constant) and isinstance(node.value, int) and not isinstance(node.value, bool):
            return node.value
        if isinstance(node, ast.BinOp) and type(node.op) in ops:
            return ops[type(node.op)](_eval(node.left), _eval(node.right))
        raise ValueError("unsupported expr")
    return _eval(ast.parse(expr, mode="eval").body)

def scan(path: Path):
    global is_rp2350, flash_bytes
    if path in seen or not path.is_file():
        return
    seen.add(path)
    text = path.read_text(errors="ignore")
    if re.search(r"\bPICO_RP2350(?:A|B|_A2_SUPPORTED)?\b", text) or re.search(
        r"pico_board_cmake_set\s*\(\s*PICO_PLATFORM\s*,\s*rp2350", text
    ):
        is_rp2350 = True
    if flash_bytes is None:
        m = re.search(r"^\s*#\s*define\s+PICO_FLASH_SIZE_BYTES\s+(.+)$", text, re.M)
        if m:
            raw = re.sub(r"//.*$|/\*.*?\*/", "", m.group(1)).strip()
            try:
                flash_bytes = eval_int_expr(raw)
            except Exception:
                pass
    for inc in re.findall(r'^\s*#\s*include\s+"boards/([^"]+)"', text, re.M):
        scan(boards_dir / inc)

scan(header)
if not is_rp2350:
    sys.stderr.write(
        f"Error: Board '{board}' does not appear to target RP2350 (RP2040 boards are not supported by macOSOniPad).\n"
    )
    sys.exit(1)

env_override = os.environ.get("RP2350_FLASH_SIZE_BYTES", "").strip()
if env_override:
    try:
        flash_bytes = int(env_override, 0)
    except ValueError:
        sys.stderr.write(f"Error: Invalid RP2350_FLASH_SIZE_BYTES='{env_override}'.\n")
        sys.exit(1)

if flash_bytes is None or flash_bytes <= 4096:
    sys.stderr.write(
        f"Error: Could not determine valid PICO_FLASH_SIZE_BYTES for board '{board}' (got {flash_bytes}).\n"
        "       Set RP2350_FLASH_SIZE_BYTES explicitly if using a custom board header.\n"
    )
    sys.exit(1)

print(flash_bytes)
PY
}
