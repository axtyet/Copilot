#!/usr/bin/env bash
# fetch-firmware.sh - Extract required iPadOS and macOS firmware components into
# $SCRATCH_DIR/fw/ for the configured BOARD and RELEASE_PROFILE. Uses local IPSWs
# if present, otherwise pulls only the needed ~90 MB via HTTP range requests.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$REPO/config.env" ] && source "$REPO/config.env" || source "$REPO/config.env.example"

FW="$SCRATCH_DIR/fw"
MB="${MAC_BUILD:?MAC_BUILD unset}"
MV="${MAC_VERSION:-$MB}"

# Resolve board + family firmware metadata dynamically from patcher/boards.py & profiles/releases.json
eval "$("$PYTHON" - "$REPO" "$BOARD" <<'PY'
import shlex, sys
from pathlib import Path

sys.path.insert(0, sys.argv[1])
from patcher.boards import BOARDS, get_board, get_family_release, load_release_profile

spec = get_board(sys.argv[2])
fam = get_family_release(spec)
_pname, profile = load_release_profile()
fam_build = fam["build"]
fam_ver = fam["version"]
fam_url = fam["url"]
fw_subdir = fam["fw_subdir"].format(build=fam_build)
dec_subdir = fam["dec_subdir"].format(build=fam_build)

siblings = [b for b in BOARDS.values() if b.family == spec.family]
iboot_tags = sorted({b.iboot_tag for b in siblings})
dt_tags = sorted({b.dt_tag for b in siblings})

paired_fam = fam.get("kernel_from_family", "")
paired_build = paired_ver = paired_url = paired_fw_subdir = paired_dec_subdir = kernel_fw = ""
if paired_fam:
    # Coprocessor firmware that belongs to the kernelcache (see resolve_paths in patcher/boards.py)
    kernel_fw = " ".join(f for f in (spec.gfx_fw, spec.sio_fw, spec.ave_fw, spec.ane_fw) if f)
    p_cfg = profile["families"][paired_fam]
    paired_build = p_cfg["build"]
    paired_ver = p_cfg["version"]
    paired_url = p_cfg["url"]
    paired_fw_subdir = p_cfg["fw_subdir"].format(build=paired_build)
    paired_dec_subdir = p_cfg["dec_subdir"].format(build=paired_build)

for k, v in [
    ("FAM_NAME", spec.family),
    ("FAM_BUILD", fam_build),
    ("FAM_VER", fam_ver),
    ("FAM_URL", fam_url),
    ("FW_SUBDIR", fw_subdir),
    ("DEC_SUBDIR", dec_subdir),
    ("IBOOT_TAG", spec.iboot_tag),
    ("DEVICE_MODEL_RESOLVED", spec.product),
    ("IBSS_TAGS", " ".join(iboot_tags)),
    ("DT_TAGS", " ".join(dt_tags)),
    ("PAIRED_FAM", paired_fam),
    ("PAIRED_BUILD", paired_build),
    ("PAIRED_VER", paired_ver),
    ("PAIRED_URL", paired_url),
    ("PAIRED_FW_SUBDIR", paired_fw_subdir),
    ("PAIRED_DEC_SUBDIR", paired_dec_subdir),
    ("KERNEL_FW", kernel_fw),
    ("BOARD_ID", spec.board),
]:
    print(f"{k}={shlex.quote(v)}")
PY
)"

if [ -n "$PAIRED_FAM" ]; then
    # Single files out of the remote iPadOS file system need `ipsw extract --ranged` (v3.1.750, November 2026)
    IPSW_HELP="$("$IPSW" extract --help 2>&1 || true)"
    if [[ "$IPSW_HELP" != *"--ranged"* ]]; then
        echo "Error: $IPSW is too old for ${BOARD_ID}: it lacks 'extract --ranged' (needs v3.1.750 or newer)." >&2
        echo "       Update it with: brew upgrade blacktop/tap/ipsw" >&2
        exit 1
    fi
fi

mkdir -p "$FW/$FW_SUBDIR" "$FW/mac_${MB}" "$FW/dec/$DEC_SUBDIR" "$FW/dec/mac_${MB}"

IPAD_PAT="^(BuildManifest\\.plist|Restore\\.plist|kernelcache\\.release\\.[^/]+|Firmware/dfu/iB(SS|EC)\\.[^/]+\\.RELEASE\\.im4p|Firmware/all_flash/DeviceTree\\.[^/]+\\.im4p|Firmware/agx/[^/]+\\.im4p|Firmware/SmartIO[^/]+\\.im4p|Firmware/AOP/[^/]+\\.im4p|Firmware/isp_bni/[^/]+\\.im4p|Firmware/ave/[^/]+\\.im4p|Firmware/ane/[^/]+\\.im4p|Firmware/[^/]*Multitouch[^/]*\\.im4p|Firmware/.*\\.trustcache)\$"
MAC_PAT="^(BuildManifest\\.plist|kernelcache\\.release\\.mac13g|Firmware/all_flash/DeviceTree\\.j293ap\\.im4p|Firmware/.*\\.trustcache)\$"

# Use local IPAD_IPSW if it matches this board's family build; otherwise pull remotely from FAM_URL
LOCAL_FAM_IPSW=""
if [ "$FAM_NAME" = "a12z" ] && [ -f "${IPAD_IPSW:-}" ]; then
    LOCAL_FAM_IPSW="$IPAD_IPSW"
elif [ -n "${IPAD_IPSW:-}" ] && [ -f "$IPAD_IPSW" ] && [[ "$(basename "$IPAD_IPSW")" == *"_${FAM_BUILD}_"* ]]; then
    LOCAL_FAM_IPSW="$IPAD_IPSW"
fi

if [ -n "$LOCAL_FAM_IPSW" ]; then
    echo "[*] Extracting iPadOS ${FAM_VER} (${FAM_BUILD}, ${FAM_NAME}) firmware from local IPSW..."
    "$IPSW" extract --pattern "$IPAD_PAT" -o "$FW/$FW_SUBDIR" "$LOCAL_FAM_IPSW"
else
    USE_URL="$FAM_URL"
    [ "$FAM_NAME" = "a12z" ] && [ -n "${IPAD_IPSW_URL:-}" ] && USE_URL="$IPAD_IPSW_URL"
    echo "[*] Extracting iPadOS ${FAM_VER} (${FAM_BUILD}, ${FAM_NAME}) firmware remotely..."
    "$IPSW" extract --remote --pattern "$IPAD_PAT" -o "$FW/$FW_SUBDIR" "$USE_URL"
fi

if [ -f "${MAC_IPSW:-}" ]; then
    echo "[*] Extracting macOS ${MV} (${MB}) firmware from local IPSW..."
    "$IPSW" extract --pattern "$MAC_PAT" -o "$FW/mac_${MB}" "$MAC_IPSW"
else
    echo "[*] Extracting macOS ${MV} (${MB}) firmware remotely..."
    "$IPSW" extract --remote --pattern "$MAC_PAT" -o "$FW/mac_${MB}" "$MAC_IPSW_URL"
fi

IPAD_DIR="$(find "$FW/$FW_SUBDIR" -maxdepth 1 -mindepth 1 -type d -name "${FAM_BUILD}__*" ! -name '._*' | head -n 1)"
[ -n "$IPAD_DIR" ] || { echo "Error: Could not find extracted ${FAM_BUILD}__* directory under $FW/$FW_SUBDIR" >&2; exit 1; }
DEC_IPAD="$FW/dec/$DEC_SUBDIR"

echo "[*] Decompressing ${FAM_BUILD} (${FAM_NAME}) kernelcache, iBSS, iBEC, DeviceTrees..."
for kc in "$IPAD_DIR"/kernelcache.release.*; do
    [ -f "$kc" ] || continue
    [[ "$(basename "$kc")" == *.decompressed ]] && continue
    "$IPSW" kernel dec "$kc" -o "$DEC_IPAD"
done
for b in $IBSS_TAGS; do
    [ -f "$IPAD_DIR/Firmware/dfu/iBSS.${b}.RELEASE.im4p" ] && \
        "$IPSW" img4 im4p extract "$IPAD_DIR/Firmware/dfu/iBSS.${b}.RELEASE.im4p" -o "$DEC_IPAD/iBSS.${b}.raw"
    [ -f "$IPAD_DIR/Firmware/dfu/iBEC.${b}.RELEASE.im4p" ] && \
        "$IPSW" img4 im4p extract "$IPAD_DIR/Firmware/dfu/iBEC.${b}.RELEASE.im4p" -o "$DEC_IPAD/iBEC.${b}.raw"
done
for dt in $DT_TAGS; do
    [ -f "$IPAD_DIR/Firmware/all_flash/DeviceTree.${dt}.im4p" ] && \
        "$IPSW" img4 im4p extract "$IPAD_DIR/Firmware/all_flash/DeviceTree.${dt}.im4p" -o "$DEC_IPAD/DeviceTree.${dt}.bin"
done

# A family that boots the kernelcache of another one (A12X -> A12Z) also needs the coprocessor firmware
# matching that kernelcache and the trustcaches of that release, because the binaries that
# stage-rootfs.sh transplants come from there.
if [ -n "$PAIRED_FAM" ]; then
    mkdir -p "$FW/$PAIRED_FW_SUBDIR" "$FW/dec/$PAIRED_DEC_SUBDIR"
    paired_ready() {
        local f
        P_DIR="$(find "$FW/$PAIRED_FW_SUBDIR" -maxdepth 1 -mindepth 1 -type d -name "${PAIRED_BUILD}__*" ! -name '._*' | head -n 1)"
        [ -n "$P_DIR" ] || return 1
        ls "$P_DIR"/kernelcache.release.* "$P_DIR"/Firmware/*.trustcache >/dev/null 2>&1 || return 1
        for f in $KERNEL_FW; do
            [ -s "$P_DIR/$f" ] || return 1
        done
    }
    if ! paired_ready; then
        if [ -f "${IPAD_IPSW:-}" ] && [[ "$(basename "$IPAD_IPSW")" == *"_${PAIRED_BUILD}_"* ]]; then
            echo "[*] Extracting paired iPadOS ${PAIRED_VER} (${PAIRED_BUILD}, ${PAIRED_FAM}) firmware for ${BOARD_ID} from local IPSW..."
            "$IPSW" extract --pattern "$IPAD_PAT" -o "$FW/$PAIRED_FW_SUBDIR" "$IPAD_IPSW"
        else
            echo "[*] Extracting paired iPadOS ${PAIRED_VER} (${PAIRED_BUILD}, ${PAIRED_FAM}) firmware for ${BOARD_ID} remotely..."
            "$IPSW" extract --remote --pattern "$IPAD_PAT" -o "$FW/$PAIRED_FW_SUBDIR" "$PAIRED_URL"
        fi
        if ! paired_ready; then
            echo "Error: paired ${PAIRED_BUILD} firmware under $FW/$PAIRED_FW_SUBDIR is incomplete" >&2
            exit 1
        fi
    fi
    for kc in "$P_DIR"/kernelcache.release.*; do
        [ -s "$FW/dec/$PAIRED_DEC_SUBDIR/$(basename "$kc").decompressed" ] || \
            "$IPSW" kernel dec "$kc" -o "$FW/dec/$PAIRED_DEC_SUBDIR"
    done

    # Wi-Fi and Bluetooth firmware, audio tuning and camera setup of this board. The file system of the
    # paired release holds them for its own boards only, so read them out of this family's IPSW
    # (~50 MB of ranges, not the whole image). They land next to Firmware/ in $IPAD_DIR, where
    # stage-rootfs.sh picks them up.
    BOARD_FILES_OK="$IPAD_DIR/.board-files-${BOARD_ID}"
    if [ ! -e "$BOARD_FILES_OK" ]; then
        BD="J${BOARD_ID#j}"  # j320x -> J320x, as the directories are called on iPadOS
        echo "[*] Reading ${BD} files from the iPadOS ${FAM_VER} (${FAM_BUILD}) file system remotely..."
        BOARD_PAT="System/Library/DriverExtensions/com\\.apple\\.DriverKit-AppleBCMWLAN\\.dext/(Firmware|PlatformConfig)"
        BOARD_PAT+="|usr/share/firmware/bluetooth"
        BOARD_PAT+="|(System/)?Library/Audio/Tunings/(IRs/)?${BD}"
        BOARD_PAT+="|System/Library/PrivateFrameworks/CMCapture\\.framework/${BD}"
        BOARD_PAT+="|System/Library/Isp/afpp/${BOARD_ID}"
        "$IPSW" extract --remote --files --ranged -o "$FW/$FW_SUBDIR" --pattern "^/(${BOARD_PAT})/" "$FAM_URL"
        for f in System/Library/DriverExtensions/com.apple.DriverKit-AppleBCMWLAN.dext/Firmware \
            usr/share/firmware/bluetooth "Library/Audio/Tunings/$BD/VAD" \
            "System/Library/PrivateFrameworks/CMCapture.framework/$BD"; do
            [ -d "$IPAD_DIR/$f" ] || { echo "Error: $f is missing in $IPAD_DIR" >&2; exit 1; }
        done
        touch "$BOARD_FILES_OK"
    fi
fi

# Auto-fetch proven 22G100 (iPadOS 18.6.2, iBoot-11881.140.96) iBSS/iBEC (~3 MB partial download)
# Note: cellular boards share their Wi-Fi sibling's iBoot image (e.g. j418 -> j417, j421 -> j420).
DEC_22G100="$FW/dec/ipad_22G100"
mkdir -p "$FW/ipad_22G100" "$DEC_22G100"
if [ ! -s "$DEC_22G100/iBSS.${IBOOT_TAG}.raw" ] || [ ! -s "$DEC_22G100/iBEC.${IBOOT_TAG}.raw" ]; then
    echo "[*] Partial-downloading proven 22G100 (iBoot-11881.140.96) iBSS/iBEC for ${BOARD} (tag=${IBOOT_TAG}, ~3 MB)..."
    "$IPSW" download ipsw --device "${DEVICE_MODEL_RESOLVED:-$DEVICE_MODEL}" --version 18.6.2 \
        --pattern "^Firmware/dfu/iB(SS|EC)\\.${IBOOT_TAG}\\.RELEASE\\.im4p\$" \
        --output "$FW/ipad_22G100" -y
    IM4P_DIR="$(find "$FW/ipad_22G100" -type d -name "dfu" ! -path '*/._*' | head -n 1)"
    [ -n "$IM4P_DIR" ] || { echo "Error: 22G100 dfu directory not found under $FW/ipad_22G100" >&2; exit 1; }
    "$IPSW" img4 im4p extract "$IM4P_DIR/iBSS.${IBOOT_TAG}.RELEASE.im4p" -o "$DEC_22G100/iBSS.${IBOOT_TAG}.raw"
    "$IPSW" img4 im4p extract "$IM4P_DIR/iBEC.${IBOOT_TAG}.RELEASE.im4p" -o "$DEC_22G100/iBEC.${IBOOT_TAG}.raw"
fi

echo "[*] Done. Decompressed artifacts in $DEC_IPAD and $DEC_22G100"
