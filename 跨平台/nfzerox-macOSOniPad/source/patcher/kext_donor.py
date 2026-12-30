"""Driver of an older iPadOS kernelcache -> PreparedKext for kextport.

The A12X iPads boot the kernelcache of the A12Z ones, because iPadOS 27 dropped them. It lacks the
driver of their MAX98728 speaker amplifiers. The kernelcache of their own last iPadOS (26.7) has it, but
linked at fixed addresses and without symbols. `prepare_donor_kext` undoes the linking, so that
`kextport.port_kexts` can place and bind the driver like an unlinked kext of the KDK:

  - The segments start at 0 (__TEXT, __TEXT_EXEC, __DATA, __DATA_CONST, 16 KB aligned), and every
    `adrp` + `add`/`ldr` pair is re-encoded for the new distances.
  - Calls and GOT slots that leave the kext refer to symbol names again. The kernelcache does not hold
    those names, so DonorKext lists them, for exactly the driver that `fingerprint` identifies.
  - The base class of the driver, AppleEmbeddedAudio, has one more virtual method in iPadOS 27. The
    vtables of the driver get that slot, their inherited slots take the methods of the target
    kernelcache, and calls of the methods behind it use the new offsets.

The driver would panic in a kernel that does not fit, so prepare_donor_kext raises LookupError if the base
class has another size, if a method that the driver calls is not where it was, or if an import is missing.
"""

from __future__ import annotations

import hashlib
import plistlib
import struct
from bisect import bisect_left, bisect_right
from dataclasses import dataclass

from .kextport import (
    ADRP_ALIGN,
    LC_SEGMENT_64,
    PreparedKext,
    _align_up,
    _encode_adrp,
    _rewrite_adrp_and_vcalls,
)
from .macho_fileset import LC_DYLD_CHAINED_FIXUPS, FilesetKernel, Segment
from .symmap import decode_pac_ptr, read_vt

SEGMENTS = ("__TEXT", "__TEXT_EXEC", "__DATA", "__DATA_CONST")

# (target, auth, key, addr_div, div); the target is an address in the kext, a symbol name, or None for a
# method that a vtable inherits from outside of the kext
Pointer = tuple["int | str | None", int, int, int, int]


@dataclass(frozen=True)
class DonorKext:
    name: str
    bundle_id: str
    fingerprint: str
    auth_got: tuple[str, ...]  # imported functions in slot order
    got: tuple[str, ...]  # imported data in slot order
    vtables: tuple[str, ...]  # for each vtable, by address: the one it extends outside of the kext
    base_class: tuple[str, str]  # kext and name of the class that the driver's classes add fields to
    vcalls: int  # calls of virtual methods in its code, which _rewrite_adrp_and_vcalls has to find all


# The linker sorts the GOT by symbol name. The names follow from what the code does with each slot, and the
# functions behind them were compared with the ones of the same name in the target kernelcache.
MAX98728_AMP = DonorKext(
    name="AppleMAX98728Amp",
    bundle_id="com.apple.driver.AppleMAX98728Amp",
    fingerprint="6783355b612755fad9327e4b9b92f687778d6b0ab281decb4b04a27470d6e1e5",
    auth_got=(
        "_IOFreeData",
        "_IOLog",
        "_IOMallocData",
        "_IOMallocTypeImpl",
        "_IOMallocTypeVarImpl",
        "_IOSleep",
        "_OSObject_typed_operator_delete",
        "_OSObject_typed_operator_new",
        "_PE_parse_boot_argn",
        "__ZN11OSMetaClassC2EPKcPKS_j",
        "__ZN11OSMetaClassD2Ev",
        "__ZN15OSMetaClassBase12safeMetaCastEPKS_PK11OSMetaClass",
        "__ZN18AppleEmbeddedAudioC2EPK11OSMetaClass",
        "__ZN18AppleEmbeddedAudioD2Ev",
        "__ZN22IOInterruptEventSource20interruptEventSourceEP8OSObjectPFvS1_PS_iEP9IOServicei",
        "__ZN23AppleSpeakerCalibration12readRawBytesEPvii",
        "__ZN23AppleSpeakerCalibration14getNumRawBytesEv",
        "__ZN23AppleSpeakerCalibration4initEP6OSData",
        "__ZN24AppleEmbeddedAudioDevice34createControlDataSourceSelectorMapEPKjj",
        "__ZN6OSData9withBytesEPKvj",
        "__ZN7OSArray12withCapacityEj",
        "__ZN8OSNumber10withNumberEyj",
        "__ZNK11OSMetaClass19instanceConstructedEv",
        "__ZNK18AppleEmbeddedAudio14getPropertyIntEPKcPj",
        "__ZNK18AppleEmbeddedAudio18getPropertyVoidPtrEPKcPPKvj",
        "___stack_chk_fail",
        "__os_log_internal",
        "_bzero",
        "_kernel_debug",
    ),
    got=(
        "__ZN17AppleARMIICDevice9metaClassE",
        "__ZN18AppleEmbeddedAudio10gMetaClassE",
        "__ZN6OSData9metaClassE",
        "__ZN9IOService9metaClassE",
        "__ZTV18AppleEmbeddedAudio",
        "___stack_chk_guard",
        "__os_log_default",
        "_kdebug_enable",
    ),
    vtables=(
        "__ZTV18AppleEmbeddedAudio",  # AppleMAX98728Amp
        "__ZTV11OSMetaClass",
        "__ZTV18AppleEmbeddedAudio",  # AppleMAXMultiAmp, its superclass
        "__ZTV11OSMetaClass",
    ),
    base_class=("com.apple.driver.AppleEmbeddedAudio", "AppleEmbeddedAudio"),
    vcalls=207,
)


def _read_pointers(kc: FilesetKernel, seg: Segment) -> dict[int, tuple[int, int, int, int, int]]:
    """Every chained fixup in a segment of a kext: address -> (target, auth, key, addr_div, div)."""
    off, fixups = 32, 0
    for _ in range(struct.unpack_from("<I", kc.buf, 16)[0]):
        cmd, size, data = struct.unpack_from("<III", kc.buf, off)
        if cmd == LC_DYLD_CHAINED_FIXUPS:
            fixups = data
        off += size
    starts = fixups + struct.unpack_from("<I", kc.buf, fixups + 4)[0]
    count = struct.unpack_from("<I", kc.buf, starts)[0]
    out: dict[int, tuple[int, int, int, int, int]] = {}
    for rel in struct.unpack_from(f"<{count}I", kc.buf, starts + 4):
        if not rel:
            continue
        _, page_size, fmt, seg_off, _, pages = struct.unpack_from("<IHHQIH", kc.buf, starts + rel)
        if fmt != 8:
            raise ValueError(f"Expected chained pointer format 8, got {fmt}")
        for page in range(pages):
            cur = seg_off + page * page_size
            if cur + page_size <= seg.fileoff or cur >= seg.fileoff + seg.filesize:
                continue
            start = struct.unpack_from("<H", kc.buf, starts + rel + 22 + 2 * page)[0]
            step = 0 if start == 0xFFFF else 1
            cur += start
            while step:
                raw = struct.unpack_from("<Q", kc.buf, cur)[0]
                if seg.fileoff <= cur < seg.fileoff + seg.filesize:
                    out[kc.off_to_va(cur)] = decode_pac_ptr(raw, kc.base_va)
                step = (raw >> 51) & 0xFFF
                cur += 4 * step
    return out


def _find_vtables(ptrs: dict[int, tuple[int, int, int, int, int]], start: int, end: int) -> dict[int, list[int]]:
    """Address of each vtable (two zero words, then authenticated pointers) -> discriminators of its slots."""
    out: dict[int, list[int]] = {}
    for va in range(start, end - 16, 8):
        if va in ptrs or va + 8 in ptrs:
            continue
        slots: list[int] = []
        while ptrs.get(va + 16 + 8 * len(slots), (0, 0, 0, 0, 0))[1:4] == (1, 0, 1):
            slots.append(ptrs[va + 16 + 8 * len(slots)][4])
        if slots:
            out[va] = slots
    return out


def _align_vtable(slots: list[int], parent: list[int]) -> list[int]:
    """New index of each vtable slot, now that the vtable it extends has the slots `parent`.

    Both lists hold discriminators, which are hashes of the method's name and signature. The slots of the
    parent come first and keep their order, the methods that a class adds itself follow.
    """
    moved: list[int] = []
    for i, div in enumerate(parent):
        if len(moved) < len(slots) and slots[len(moved)] == div:
            moved.append(i)
    return moved + [len(parent) + i for i in range(len(slots) - len(moved))]


def _all_vtable_slots(kc: FilesetKernel) -> set[tuple[int, int]]:
    """(offset, discriminator) of the slots of all vtables in a kernelcache."""
    dc = kc.segments_by_name["__DATA_CONST"]
    words = struct.unpack_from(f"<{dc.filesize // 8}Q", kc.buf, dc.fileoff)
    out: set[tuple[int, int]] = set()
    slot = -1
    for i, w in enumerate(words):
        if w >> 63 and (w >> 48) & 7 == 1:  # signed with key IA and its address
            slot = slot + 1 if slot >= 0 else 0 if words[i - 1] == words[i - 2] == 0 else -1
            if slot >= 0:
                out.add((8 * slot, (w >> 32) & 0xFFFF))
        else:
            slot = -1
    return out


def _class_size(kc: FilesetKernel, kext: str, name: str) -> set[int]:
    """Instance size that a kext registers for a class with OSMetaClass(this, name, superclass, size)."""
    text = kc.entries[kext].segments["__TEXT"]
    pos = kc.buf.find(f"\0{name}\0".encode(), text.fileoff, text.fileoff + text.filesize)
    if pos < 0:
        return set()
    sizes: set[int] = set()
    for xref in kc.find_adrp_add_xrefs(kc.off_to_va(pos + 1), kext):
        for va in range(xref + 8, xref + 32, 4):
            mov, call = kc.read_u32(va), kc.read_u32(va + 4)
            if (mov & 0xFFE0001F) == 0x52800003 and (call & 0xFC000000) == 0x94000000:  # mov w3, #size; bl
                sizes.add((mov >> 5) & 0xFFFF)
    return sizes


class _Unlinked:
    """The kext laid out from address 0, with one more vtable slot before each donor address in `grow`."""

    def __init__(self, kc: FilesetKernel, spec: DonorKext, ptrs: dict, grow: list[int]):
        self._grow = grow
        self._donor = {name: kc.entries[spec.bundle_id].segments[name] for name in SEGMENTS}
        self.segs: dict[str, tuple[int, int, int, int]] = {}
        end = 0
        for name, seg in self._donor.items():
            size = _align_up(seg.vmsize + 8 * self._grown(seg.vmaddr, seg.vmaddr + seg.vmsize))
            self.segs[name] = (end, size, end, size)
            end += size
        self.data = bytearray(end)
        for seg in self._donor.values():
            for off in range(0, seg.filesize, 4):
                dst = self.moved(seg.vmaddr + off)
                self.data[dst : dst + 4] = kc.buf[seg.fileoff + off : seg.fileoff + off + 4]

        slot_names: dict[int, str] = {}
        sections = {s.sectname: s for s in self._donor["__DATA_CONST"].sections}
        for sect, imports in (("__auth_got", spec.auth_got), ("__got", spec.got)):
            if sections[sect].size != 8 * len(imports):
                raise LookupError(f"{spec.name}: {sections[sect].size // 8} slots in {sect}, not {len(imports)}")
            slot_names.update((sections[sect].addr + 8 * i, name) for i, name in enumerate(imports))
        names = {ptrs[va][0]: name for va, name in slot_names.items()}
        self.pointers: dict[int, Pointer] = {}
        for va, (target, *pac) in ptrs.items():
            to: int | str | None = self.moved(target)
            if to is None and (va in slot_names or not pac[0]):  # a signed pointer elsewhere is a vtable slot
                to = names.get(target)
            self.pointers[self.moved(va)] = (to, *pac)
            self.data[self.moved(va) : self.moved(va) + 8] = bytes(8)
        self.branches = self._move_code(spec.name, names)
        self._move_header()

    def _grown(self, start: int, end: int) -> int:
        """Number of slots inserted between two donor addresses, the ones before `end` itself included."""
        return bisect_right(self._grow, end) - bisect_right(self._grow, start)

    def moved(self, va: int) -> int | None:
        """New address of a donor address, or None if it is outside of the kext."""
        for name, seg in self._donor.items():
            if seg.vmaddr <= va < seg.vmaddr + seg.vmsize:
                return self.segs[name][0] + (va - seg.vmaddr) + 8 * self._grown(seg.vmaddr, va)
        return None

    def _move_code(self, kext: str, names: dict[int, str]) -> dict[int, str]:
        """Re-encode the address loads. Returns the calls that leave the kext: address -> symbol name."""
        seg = self._donor["__TEXT_EXEC"]
        base, count = self.segs["__TEXT_EXEC"][0], seg.filesize // 4
        words = list(struct.unpack_from(f"<{count}I", self.data, base))
        branches: dict[int, str] = {}
        for i, w in enumerate(words):
            pc = seg.vmaddr + 4 * i
            if (w & 0x7C000000) == 0x14000000:  # b, bl
                target = pc + 4 * ((w & 0x3FFFFFF) - ((w & 0x2000000) << 1))
                if self.moved(target) is None:
                    if target not in names:
                        raise LookupError(f"{kext}: call at {pc:#x} to {target:#x}, which it does not import")
                    branches[base + 4 * i] = names[target]
                    words[i] = w & 0xFC000000
            elif (w & 0x9F000000) == 0x90000000:  # adrp
                imm = ((w >> 3) & 0x1FFFFC) | ((w >> 29) & 3)
                page = (pc & ~0xFFF) + ((imm - ((imm & 0x100000) << 1)) << 12)
                use = words[i + 1]
                if (use & 0xFFC00000) == 0x91000000:  # add
                    scale = 0
                elif (use & 0x3B000000) == 0x39000000:  # ldr, str with an unsigned offset
                    scale = (use >> 30) + (4 if (use & 0x04800000) == 0x04800000 else 0)
                else:
                    raise LookupError(f"{kext}: the instruction after the adrp at {pc:#x} does not use it")
                target = self.moved(page + (((use >> 10) & 0xFFF) << scale))
                if (use >> 5) & 31 != w & 31 or target is None or target & ((1 << scale) - 1):
                    raise LookupError(f"{kext}: cannot move the address load at {pc:#x}")
                words[i] = _encode_adrp(base + 4 * i, target & ~0xFFF, w & 31)
                words[i + 1] = (use & ~(0xFFF << 10)) | ((target & 0xFFF) >> scale) << 10
            elif (w & 0x9F000000) == 0x10000000 or (w & 0x3B000000) == 0x18000000:  # adr, ldr literal
                raise LookupError(f"{kext}: unexpected PC-relative load at {pc:#x}")
        struct.pack_into(f"<{count}I", self.data, base, *words)
        return branches

    def _move_header(self) -> None:
        """Update the segments and sections in the Mach-O header, which is at 0 now."""
        ncmds, sizeofcmds = struct.unpack_from("<II", self.data, 16)
        self.header_size = 32 + sizeofcmds
        off = 32
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", self.data, off)
            name = self.data[off + 8 : off + 24].rstrip(b"\x00").decode("ascii", "replace")
            if cmd == LC_SEGMENT_64 and name in self.segs:
                struct.pack_into("<QQQQ", self.data, off + 24, *self.segs[name])
                for i, s in enumerate(self._donor[name].sections):
                    addr = self.moved(s.addr) if s.size else self.segs[name][0]
                    grown = s.size + 8 * self._grown(s.addr, s.addr + s.size)
                    struct.pack_into("<QQI", self.data, off + 104 + 80 * i, addr, grown, addr if s.offset else 0)
            off += size

    def fingerprint(self) -> str:
        """Hash of all but the header. It does not depend on where a kernelcache has placed the kext."""
        rest = repr((sorted(self.branches.items()), sorted(self.pointers.items())))
        return hashlib.sha256(self.data[self.header_size :] + rest.encode()).hexdigest()


def prepare_donor_kext(
    spec: DonorKext, donor: FilesetKernel, target: FilesetKernel, symbols: dict[str, int], verbose: bool = True
) -> PreparedKext:
    """Take `spec` out of `donor` for `target`, whose symbol map is `symbols`.

    The methods that the driver inherits are added to `symbols` as `<vtable>[<slot>]`. Raises LookupError if
    this is not the driver that `spec` describes, or if it does not fit into `target`.
    """
    if spec.bundle_id not in donor.entries:
        raise LookupError(f"{spec.name}: not in {donor.source_path}")
    missing = sorted({*spec.auth_got, *spec.got, *spec.vtables, "___cxa_pure_virtual"} - symbols.keys())
    if missing:
        raise LookupError(f"{spec.name}: the target kernelcache has no {', '.join(missing)}")
    segments = donor.entries[spec.bundle_id].segments
    ptrs = {**_read_pointers(donor, segments["__DATA"]), **_read_pointers(donor, segments["__DATA_CONST"])}
    linked = _Unlinked(donor, spec, ptrs, [])
    if linked.fingerprint() != spec.fingerprint:
        raise LookupError(f"{spec.name}: not the known version, its fingerprint is {linked.fingerprint()}")
    sizes = _class_size(donor, *spec.base_class), _class_size(target, *spec.base_class)
    if sizes[0] != sizes[1] or len(sizes[0]) != 1:
        raise LookupError(f"{spec.name}: the size of {spec.base_class[1]} changed: {sizes[0]} -> {sizes[1]}")

    # Compare the vtables with the ones they extend in the target kernelcache
    dc, te = target.segments_by_name["__DATA_CONST"], target.segments_by_name["__TEXT_EXEC"]
    const = next(s for s in segments["__DATA_CONST"].sections if s.sectname == "__const")
    vtables = _find_vtables(ptrs, const.addr, const.addr + const.size)
    if len(vtables) != len(spec.vtables):
        raise LookupError(f"{spec.name}: found {len(vtables)} vtables, expected {len(spec.vtables)}")
    pure_virtual = symbols["___cxa_pure_virtual"]
    vcall_map: dict[tuple[int, int], int] = {}
    grow: list[int] = []
    layouts: list[tuple[int, str, list[tuple[int, int]], int]] = []
    own_slots: set[int] = set()
    for (va, slots), parent in zip(vtables.items(), spec.vtables):
        methods = read_vt(
            target.buf, dc.vmaddr, dc.fileoff, dc.filesize, te.vmaddr, te.vmsize, target.base_va, symbols[parent]
        )
        moved = _align_vtable(slots, [div for div, _ in methods])
        for i, (_, method) in enumerate(methods):
            if i not in moved:
                if method == pure_virtual:
                    raise LookupError(f"{spec.name}: does not implement the new method in slot {i} of {parent}")
                grow.append(va + 16 + 8 * bisect_left(moved, i))
        for old, (div, new) in enumerate(zip(slots, moved)):
            if vcall_map.setdefault((8 * old, div), 8 * new) != 8 * new:
                raise LookupError(f"{spec.name}: its classes disagree about vtable slot {old}")
            if new >= len(methods):
                own_slots.add(ptrs[va + 16 + 8 * old][0])
        layouts.append((va, parent, methods, max(len(methods), moved[-1] + 1)))
    # The only function outside of the kext in slots that the driver's classes add is __cxa_pure_virtual
    if len([va for va in own_slots if linked.moved(va) is None]) > 1:
        raise LookupError(f"{spec.name}: a class that it extends lost methods")

    kext = _Unlinked(donor, spec, ptrs, grow)
    pointers = kext.pointers
    for va, parent, methods, count in layouts:
        for i in range(count):
            slot = kext.moved(va) + 16 + 8 * i
            if slot in pointers and pointers[slot][0] is not None:
                continue  # the driver's own method
            if i < len(methods):
                symbols[f"{parent}[{i}]"] = methods[i][1]
                pointers[slot] = (f"{parent}[{i}]", 1, 0, 1, methods[i][0])
            else:
                pointers[slot] = ("___cxa_pure_virtual", *pointers[slot][1:])
    unknown = [va for va, p in pointers.items() if p[0] is None]
    if unknown:
        raise LookupError(f"{spec.name}: pointers out of the kext at {', '.join(map(hex, unknown))}")

    # Move the calls of virtual methods; the ones of other classes have to be where they were
    code_va, code_size = kext.segs["__TEXT_EXEC"][:2]
    data_va = kext.segs["__DATA"][0]
    code = kext.data[code_va : code_va + code_size]
    other_calls: list[tuple[int, int]] = []
    _, shifted, same = _rewrite_adrp_and_vcalls(
        code, code_va, code_va, 0, code_va, data_va, len(kext.data), data_va, vcall_map,
        may_grow=True, unmapped=other_calls,
    )
    kext.data[code_va : code_va + code_size] = code
    if shifted + same + len(other_calls) != spec.vcalls:
        raise LookupError(f"{spec.name}: found {shifted + same + len(other_calls)} virtual calls, not {spec.vcalls}")
    known = _all_vtable_slots(target)
    lost = sorted(c for c in set(other_calls) if c not in known and (c[0] - 16, c[1]) not in known)
    if lost:
        raise LookupError(f"{spec.name}: calls methods that moved: {', '.join(f'{o:#x}/{d:#x}' for o, d in lost)}")

    info = donor.segments_by_name["__PRELINK_INFO"]
    prelink = plistlib.loads(bytes(donor.buf[info.fileoff : info.fileoff + info.filesize]).rstrip(b"\x00"))
    plist = next(d for d in prelink["_PrelinkInfoDictionary"] if d.get("CFBundleIdentifier") == spec.bundle_id)
    if verbose:
        print(
            f"[kext_donor] {spec.name} {plist['CFBundleVersion']} from {donor.source_path.name}: "
            f"imports={len(spec.auth_got) + len(spec.got)}, calls={len(kext.branches)}, new vtable slots={len(grow)}, "
            f"vcalls={shifted} shifted/{same} same/{len(other_calls)} other methods"
        )
    return PreparedKext(
        name=spec.name,
        bundle_id=spec.bundle_id,
        kext_dir=donor.source_path,
        info_plist={k: v for k, v in plist.items() if not k.startswith("_")},
        raw_buf=bytes(kext.data),
        segs=kext.segs,
        binds={va: (*p, 0) for va, p in pointers.items() if isinstance(p[0], str)},
        rebases={va: p for va, p in pointers.items() if isinstance(p[0], int)},
        exports={},
        kmod_info_orig_va=kext.moved(plist["_PrelinkKmodInfo"] % (1 << 64)),
        vtable_stripped_slots=set(),
        vtable_remapped_fixups={},
        vcall_map={},
        text_alloc_size=_align_up(segments["__TEXT"].vmsize, ADRP_ALIGN),
        exec_alloc_size=_align_up(segments["__TEXT_EXEC"].vmsize, ADRP_ALIGN),
        data_dc_size=kext.segs["__DATA"][1] + kext.segs["__DATA_CONST"][1],
        branches=kext.branches,
    )
