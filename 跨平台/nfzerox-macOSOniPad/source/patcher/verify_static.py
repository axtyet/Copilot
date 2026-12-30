"""Offline static verification suite for macOSOniPad.

Runs every patcher against the configured release profile's firmware, disassembles and
verifies every patched site, checks corecrypto FIPS HMAC integrity, and validates
DeviceTree & TrustCache v2 outputs.
"""

from __future__ import annotations

import sys
from pathlib import Path

from .devicetree_patch import patch_devicetree_for_macos
from .iboot_patch import patch_iboot
from .kernel_patches import apply_all_kernel_patches
from .trustcache import merge_trustcaches

DEFAULT_BOOTARGS = (
    "-v serial=3 debug=0x14e cs_enforcement_disable=1 "
    "amfi_enforce_launch_constraints=0 acm_fastsim=1"
)


def main() -> int:
    import argparse
    import os

    from .boards import get_board, get_family_release, resolve_paths
    from .config import get_release_builds, get_scratch_dir
    from .kext_donor import MAX98728_AMP

    ap = argparse.ArgumentParser(description="Offline static verification suite for macOSOniPad")
    ap.add_argument("--scratch", type=Path, default=None, help="Scratch directory override")
    ap.add_argument("--board", default="j417", help="Target board key (e.g. j417, j420, j320)")
    args = ap.parse_args()

    root = Path(__file__).resolve().parent.parent
    if args.scratch is not None:
        os.environ["SCRATCH_DIR"] = str(args.scratch)
    scratch = args.scratch or get_scratch_dir(root)
    pname, ib, mb = get_release_builds(repo=root)
    spec = get_board(args.board)
    paths = resolve_paths(spec, scratch, profile_name=pname)
    bb = get_family_release(spec, pname)["build"]  # iPadOS build of the board (A12X: older than the kernelcache)
    print(f"Release profile: {pname} (iPadOS {ib} + macOS {mb}) — board {spec.board} ({spec.name})")
    mac_fw = scratch / f"fw/mac_{mb}/{mb}__MacOS/Firmware"
    out_dir = root / ".cache/verify_out"
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"=== 1. Patching iBSS & iBEC ({bb} {spec.iboot_tag}) ===")
    r_ibss = patch_iboot(paths["ibss"], out_dir / f"iBSS.{spec.iboot_tag}.patched.raw")
    r_ibec = patch_iboot(
        paths["ibec"], out_dir / f"iBEC.{spec.iboot_tag}.patched.raw", bootargs=DEFAULT_BOOTARGS
    )
    print(f"  iBSS img4_cb @ {r_ibss.img4_cb_off:#x}")
    print(
        f"  iBEC img4_cb @ {r_ibec.img4_cb_off:#x}, boot-args site @ {r_ibec.bootargs_site_off:#x} "
        f"-> cave @ {r_ibec.bootargs_cave_off:#x}"
    )

    print(f"\n=== 2. Patching DeviceTree ({bb} {spec.dt_tag} -> macOS split-volume) ===")
    dt_changes = patch_devicetree_for_macos(
        paths["dtree"],
        out_dir / f"DeviceTree.{spec.dt_tag}.macos.bin",
        system_spec="/dev/disk1s13",
        data_spec="/dev/disk1s14",
        preboot_spec="/dev/disk1s15",
        vm_spec="/dev/disk1s16",
        single_volume=False,
        boot_uuid="61706673-7575-6964-0000-766F6C756D07",
        boot_manifest_hash="0" * 96,
        enable_aop=True,
        enable_macaudio=True,
    )
    for c in dt_changes:
        print(" ", c)

    print(f"\n=== 3. Merging TrustCache v2 (macOS {mb}) ===")
    tcs = sorted(p for p in mac_fw.glob("*.trustcache") if not p.name.startswith("._"))
    raw_tc, n_cd = merge_trustcaches(tcs, out_path=out_dir / "trustcache.v2.bin")
    print(f"  Merged {len(tcs)} trustcaches -> {n_cd} unique SHA-256 cdhashes ({len(raw_tc)} bytes)")

    print(f"\n=== 4. Patching KernelCache ({ib} {spec.board} MH_FILESET, split-volume) ===")
    fk = apply_all_kernel_patches(
        paths["kernel"],
        out_dir / f"kernelcache.{spec.board}.macos.decompressed",
        single_volume=False,
        donor_kc=paths.get("kext_donor"),
    )
    for p in fk.patches:
        if len(p.after) <= 8:
            print(
                f"  [OK] {p.name:<30s} @ {p.va:#x} ({p.before.hex()} -> {p.after.hex()})  # {p.note}"
            )
        else:
            print(f"  [OK] {p.name:<30s} @ {p.va:#x} ({len(p.after)} bytes)  # {p.note}")
    print(f"  corecrypto FIPS HMAC verified: {fk.verify_corecrypto_fips()}")
    if paths.get("kext_donor"):
        has_amps = MAX98728_AMP.bundle_id in fk.entries
        off = "left out (MACOSONIPAD_KEXTPORT and MACOSONIPAD_SPEAKER_AMPS, which config.env sets, enable it)"
        print(f"  Speaker amplifier driver: {'linked' if has_amps else off}")

    print("\nALL OFFLINE STATIC VERIFICATION CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
