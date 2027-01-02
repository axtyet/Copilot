#!/usr/bin/env bash
# boot-sep-exp.sh - Experimental tethered DFU boot WITH per-boot TSS-signed SEP firmware.
#
# Usage:
#   scripts/boot-sep-exp.sh [bootset-name] [--mode rsep|sepi] [--from-ibec]
#
# Safety properties:
#   - Tethered DFU boot ONLY; NEVER modifies NVMe Preboot or existing bootsets.
#   - Default mode is `rsep` (RestoreSEP), keeping `/arm-io/sep/iop-sep-nub/xART` pruned
#     and `/chosen/protected-data-access = 0` so native iPadOS xART is NOT touched.
#   - Fetches a fresh per-boot Apple TSS IM4M matching the live iBEC ApNonce/SepNonce
#     and cleans up temporary ticket/IMG4 files automatically on exit.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$REPO/config.env" ] && source "$REPO/config.env" || source "$REPO/config.env.example"

if [ ! -x "${PYTHON:-}" ] || [ "$PYTHON" = "python3" ]; then
    if [ -x "$REPO/.venv/bin/python" ]; then
        PYTHON="$REPO/.venv/bin/python"
    fi
fi

SET="${1:-sep-rsep-${BOARD}}"
shift || true
SEP_MODE="${MACOSONIPAD_SEP_MODE:-rsep}"
FROM_IBEC=0
while [ $# -gt 0 ]; do
    case "$1" in
        --mode) SEP_MODE="${2:?--mode requires rsep or sepi}"; shift 2 ;;
        --from-ibec) FROM_IBEC=1; shift ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
if [ "$SEP_MODE" != "rsep" ] && [ "$SEP_MODE" != "sepi" ]; then
    echo "Error: invalid --mode '$SEP_MODE' (expected rsep or sepi)" >&2
    exit 2
fi

BD="$REPO/out/boot/$SET"
IB="${IPAD_BUILD:?IPAD_BUILD unset}"
IPAD_FW="$(find "$SCRATCH_DIR/fw/ipad_${IB}" -maxdepth 1 -mindepth 1 -type d -name "${IB}__*" ! -name '._*' | head -n 1)"
SEP_SRC="${SEP_IM4P:-$IPAD_FW/Firmware/all_flash/sep-firmware.${BOARD}.RELEASE.im4p}"
IPAD_MANIFEST="${IPAD_MANIFEST:-$IPAD_FW/BuildManifest.plist}"
SEND_IBSS="${SEND_IBSS:-$REPO/tools/send_ibss.py}"

[ -f "$BD/iBSS.patched.raw" ] || { echo "Missing $BD/iBSS.patched.raw" >&2; exit 1; }
[ -f "$BD/iBEC.img4" ] || { echo "Missing $BD/iBEC.img4" >&2; exit 1; }
DT_IMG4="${DT_IMG4:-$BD/devicetree.img4}"
[ -f "$DT_IMG4" ] || { echo "Missing devicetree IMG4 at $DT_IMG4" >&2; exit 1; }
[ -f "$BD/trustcache.img4" ] || { echo "Missing $BD/trustcache.img4" >&2; exit 1; }
[ -f "$BD/kernelcache.img4" ] || { echo "Missing $BD/kernelcache.img4" >&2; exit 1; }
[ -f "$SEP_SRC" ] || { echo "Missing SEP IM4P at $SEP_SRC" >&2; exit 1; }
[ -f "$IPAD_MANIFEST" ] || { echo "Missing BuildManifest.plist at $IPAD_MANIFEST" >&2; exit 1; }

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sep-exp.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

wait_mode() {
    local want="$1" secs="$2" i=0 m=""
    while [ "$i" -lt "$secs" ]; do
        m="$("$IRECOVERY" -q 2>/dev/null | sed -n 's/^MODE: *//p' | head -1 || true)"
        [ "$m" = "$want" ] && return 0
        sleep 1; i=$((i + 1))
    done
    echo "Error: timed out waiting for mode $want (last: ${m:-none})" >&2
    return 1
}

if [ "$FROM_IBEC" -eq 1 ]; then
    echo "[1-2/7] --from-ibec: verifying live iBEC Recovery mode..."
    wait_mode Recovery 15
else
    echo "[1/7] Uploading patched iBSS to pwned DFU..."
    if [ "${MACOSONIPAD_AUTO_SERIAL:-1}" = "1" ] && [ -n "${MACVDMTOOL:-}" ] && [ -x "$MACVDMTOOL" ]; then
        if [ "$(id -u)" -eq 0 ]; then
            "$MACVDMTOOL" serial || true
        else
            sudo -n "$MACVDMTOOL" serial 2>/dev/null || sudo "$MACVDMTOOL" serial || true
        fi
    fi
    "$PYTHON" "$SEND_IBSS" "$BD/iBSS.patched.raw" --pwned-timeout 120
    wait_mode Recovery 45

    echo "[2/7] Uploading patched iBEC and jumping via 'go'..."
    "$IRECOVERY" -f "$BD/iBEC.img4"
    "$IRECOVERY" -c go
    sleep 4
    wait_mode Recovery 60
fi

echo "[3/7] Fetching live per-boot TSS IM4M matching current iBEC ApNonce/SepNonce..."
LIVE_IM4M="$TMP_DIR/live.im4m"
"$PYTHON" "$REPO/tools/fetch_tss_ticket.py" \
    --board "$BOARD" \
    --manifest "$IPAD_MANIFEST" \
    --out "$LIVE_IM4M"

echo "[4/7] Preparing verified ${SEP_MODE} IM4P and wrapping with live IM4M..."
SEP_IM4P_TMP="$TMP_DIR/sep-${SEP_MODE}.im4p"
SEP_IMG4="$TMP_DIR/sep-${SEP_MODE}.img4"
"$PYTHON" - "$SEP_SRC" "$SEP_IM4P_TMP" "$IPAD_MANIFEST" "$BOARD" "$SEP_MODE" <<'PY'
import hashlib, plistlib, sys
from pathlib import Path

src, dst, manifest_path, board, mode = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4], sys.argv[5]
data = bytearray(src.read_bytes())
if data[0x0b:0x0f] == b"sepi" and mode == "rsep":
    data[0x0b:0x0f] = b"rsep"
elif data[0x0d:0x11] == b"sepi" and mode == "rsep":
    data[0x0d:0x11] = b"rsep"
elif mode == "rsep":
    raise ValueError(f"Unexpected IM4P header tag bytes: {bytes(data[:24])!r}")
out = bytes(data)
digest = hashlib.sha384(out).digest()
bm = plistlib.loads(manifest_path.read_bytes())
key = "RestoreSEP" if mode == "rsep" else "SEP"
want = None
for bi in bm.get("BuildIdentities", []):
    info = bi.get("Info", {})
    if info.get("DeviceClass", "").lower() == f"{board.lower()}ap":
        want = bi.get("Manifest", {}).get(key, {}).get("Digest")
        break
if want is None or digest != want:
    raise RuntimeError(f"{key} SHA-384 mismatch: got {digest.hex()[:16]}... want {want.hex()[:16] if want else None}...")
dst.write_bytes(out)
print(f"[OK] Prepared {mode} IM4P ({len(out):,} bytes, SHA-384 matches BuildManifest {key})")
PY

"$IPSW" img4 create --im4p "$SEP_IM4P_TMP" --im4m "$LIVE_IM4M" --output "$SEP_IMG4"

echo "[5/7] Uploading DeviceTree ($DT_IMG4), TrustCache, and coprocessor firmwares..."
"$IRECOVERY" -f "$DT_IMG4"
"$IRECOVERY" -c devicetree
"$IRECOVERY" -f "$BD/trustcache.img4"
"$IRECOVERY" -c firmware

if [ -f "$BD/BOARD.txt" ]; then
    GFX_IM4P="$(sed -n '2p' "$BD/BOARD.txt")"
    SIO_IM4P="$(sed -n '3p' "$BD/BOARD.txt")"
    AOP_IM4P="$(sed -n '4p' "$BD/BOARD.txt")"
    ISP_IM4P="$(sed -n '5p' "$BD/BOARD.txt")"
    AVE_IM4P="$(sed -n '6p' "$BD/BOARD.txt")"
    ANE_IM4P="$(sed -n '7p' "$BD/BOARD.txt")"
    for pair in "gfx:$GFX_IM4P" "sio:$SIO_IM4P" "aop:$AOP_IM4P" "isp:$ISP_IM4P" "ave:$AVE_IM4P" "ane:$ANE_IM4P"; do
        name="${pair%%:*}"
        fw="${pair#*:}"
        if [ -n "$fw" ] && [ -f "$fw" ]; then
            echo "  [*] Loading $name firmware..."
            "$IPSW" img4 create --im4p "$fw" --im4m "$LIVE_IM4M" --output "$TMP_DIR/${name}.img4"
            "$IRECOVERY" -f "$TMP_DIR/${name}.img4"
            "$IRECOVERY" -c firmware
            sleep 1
        fi
    done
fi

echo "[6/7] Uploading live-signed SEP (${SEP_MODE}) firmware..."
"$IRECOVERY" -f "$SEP_IMG4"
if [ "$SEP_MODE" = "rsep" ]; then
    "$IRECOVERY" -c rsepfirmware
else
    "$IRECOVERY" -c firmware
fi
sleep 1

echo "[7/7] Uploading kernelcache.img4 last and executing bootx..."
"$IRECOVERY" -f "$BD/kernelcache.img4"
"$IRECOVERY" -c bootx
