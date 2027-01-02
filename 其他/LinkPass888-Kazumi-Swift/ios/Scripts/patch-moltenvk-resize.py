#!/usr/bin/env python3
"""Patch MPVKit's MoltenVK backend so mpv follows CAMetalLayer resizes live.

MPVKit 1.1.1 ships mpv v0.42.0, whose MoltenVK context (added by MPVKit's
0001-player-add-moltenvk-context.patch) returns VO_NOTIMPL for every control
request. After a CAMetalLayer drawableSize change the swapchain and viewport
therefore stay at their initial size until something recreates the video
output.

This script replaces only the `video_out_vulkan_context_moltenvk.m.o` member
of Libmpv.a inside Libmpv.xcframework with the adapted backend in
`context_moltenvk.m.inc`, compiled against the pinned mpv v0.42.0 and
Vulkan-Headers sources. All other archive members and bundled libraries stay
untouched.

Supported input: the clonedSourcePackagesDirPath used by xcodebuild
(e.g. "$RUNNER_TEMP/spm" or "$RUNNER_TEMP/spm-catalyst"), or a direct
Libmpv.xcframework path. The script is idempotent: slices whose archive
already contains the marker symbol are skipped.
"""

import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tarfile
import tempfile
import urllib.request

MARKER = "_kazumi_moltenvk_resize_v1"
MEMBER = "video_out_vulkan_context_moltenvk.m.o"
MPV_VERSION_MARKER = b"libmpv-v0.42.0/"
TARGET_IOS_VERSION = "16.0"
SOURCES = {
    "mpv": (
        "https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz",
        "bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd",
        "mpv-0.42.0",
    ),
    "vulkan": (
        "https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v1.4.304.tar.gz",
        "5e1a06b3f27e7581b55d1dea176fd97ee0a2f299406db2f437c1d2f297ceba5b",
        "Vulkan-Headers-1.4.304",
    ),
}


def run(*args, cwd=None):
    command = [str(a) for a in args]
    process = subprocess.run(command, cwd=cwd, text=True, capture_output=True)
    if process.returncode != 0:
        raise RuntimeError(
            "Command failed ({}): {}\n{}\n{}".format(
                process.returncode, " ".join(command), process.stdout, process.stderr
            )
        )
    return process.stdout


def source_archive(name, destination):
    url, digest, directory = SOURCES[name]
    cache = Path(
        os.environ.get(
            "KAZUMI_MPV_PATCH_CACHE", str(Path.home() / "Library/Caches/Kazumi-MPVKit")
        )
    )
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / (digest + ".tar.gz")
    if archive.exists() and hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        archive.unlink()
    if not archive.exists():
        print("[kazumi-mpv] Downloading {}".format(url))
        request = urllib.request.Request(
            url, headers={"User-Agent": "kazumi-mpv-patch/1.0"}
        )
        with urllib.request.urlopen(request, timeout=120) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != digest:
            raise RuntimeError("Unexpected checksum for {}".format(name))
        archive.write_bytes(data)
    # Python 3.9+ support without trusting archive paths, links, or permissions.
    with tarfile.open(archive) as package:
        for member in package.getmembers():
            relative = Path(member.name)
            if relative.is_absolute() or ".." in relative.parts:
                raise RuntimeError("Invalid archive path: {}".format(member.name))
            if not member.isfile():
                continue
            target = destination / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            with package.extractfile(member) as data:
                target.write_bytes(data.read())
    return destination / directory


def is_gpl_artifact(path):
    return any("GPL" in part for part in path.parts)


def select_artifact(matches, name, target_name):
    if not matches:
        raise RuntimeError("{} not found (run Resolve Swift Packages first)".format(name))
    # SPM extracts each binary target as:
    #   artifacts/<package>/<target-name>/<xcframework-name>.xcframework
    # MPVKit also ships *-GPL binary targets whose xcframework folder has the
    # same name (Libmpv-GPL/Libmpv.xcframework). Pick the non-GPL target folder.
    preferred = [
        path
        for path in matches
        if not is_gpl_artifact(path) and path.parent.name == target_name
    ]
    if not preferred:
        preferred = [path for path in matches if not is_gpl_artifact(path)]
    if len(preferred) == 1:
        return preferred[0]
    raise RuntimeError(
        "Ambiguous {} candidates: {}".format(
            name, ", ".join(str(path) for path in (preferred or matches))
        )
    )


def find_xcframework(root):
    root = root.resolve()
    if root.is_dir() and root.name == "Libmpv.xcframework":
        return root
    if not root.is_dir():
        raise RuntimeError("Directory does not exist: {}".format(root))
    matches = sorted(
        {path.resolve() for path in root.rglob("Libmpv.xcframework") if path.is_dir()}
    )
    return select_artifact(matches, "Libmpv.xcframework", "Libmpv")


def find_artifact(xcframework, name, target_name, search_root):
    for base in (xcframework.parent, xcframework.parent.parent):
        candidate = base / name
        if candidate.is_dir() and not is_gpl_artifact(candidate):
            return candidate
    root = search_root.resolve()
    if root.is_file() or root.name == "Libmpv.xcframework":
        root = xcframework.parent.parent
    matches = sorted({path.resolve() for path in root.rglob(name) if path.is_dir()})
    return select_artifact(matches, name, target_name)


def framework_headers(xcframework, identifier, library_name):
    if not xcframework.is_dir():
        raise RuntimeError("Missing {} next to Libmpv.xcframework".format(library_name))
    metadata = plistlib.loads((xcframework / "Info.plist").read_bytes())
    for item in metadata["AvailableLibraries"]:
        if item["LibraryIdentifier"] != identifier:
            continue
        framework_dir = xcframework / identifier / item["LibraryPath"]
        for candidate in (
            framework_dir / "Headers",
            framework_dir / "Versions" / "A" / "Headers",
        ):
            if candidate.is_dir():
                return candidate
    raise RuntimeError(
        "Missing {} headers for slice {}".format(library_name, identifier)
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "packages",
        type=Path,
        help="clonedSourcePackagesDirPath (e.g. $RUNNER_TEMP/spm) or Libmpv.xcframework",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Rebuild even if the marker symbol is already present",
    )
    args = parser.parse_args()

    xcframework = find_xcframework(args.packages)
    metadata = plistlib.loads((xcframework / "Info.plist").read_bytes())
    slices = [
        item
        for item in metadata["AvailableLibraries"]
        if item["SupportedPlatform"] == "ios"
    ]
    if not slices:
        raise RuntimeError("Libmpv.xcframework has no iOS slices")

    binaries = []
    for item in slices:
        identifier = item["LibraryIdentifier"]
        binary = (
            xcframework / identifier / item["LibraryPath"] / "Libmpv"
        ).resolve()
        if not binary.is_file():
            raise RuntimeError("Missing Libmpv binary: {}".format(binary))
        binaries.append((item, binary))

    first_binary = binaries[0][1]
    if MPV_VERSION_MARKER not in first_binary.read_bytes():
        raise RuntimeError(
            "Libmpv.xcframework is not the pinned mpv v0.42.0 build (MPVKit 1.1.1)"
        )

    pending = []
    for item, binary in binaries:
        symbols = run("xcrun", "nm", "-arch", "all", "-g", binary)
        marker_count = symbols.count(MARKER)
        expected = len(item["SupportedArchitectures"])
        if args.force or marker_count != expected:
            pending.append((item, binary))
    if not pending:
        print("[kazumi-mpv] MoltenVK resize fix already applied to every iOS slice.")
        return

    backend = Path(__file__).resolve().parent / "context_moltenvk.m.inc"
    with tempfile.TemporaryDirectory(prefix="kazumi-mpv-resize-") as temporary:
        work = Path(temporary)
        mpv = source_archive("mpv", work)
        vulkan = source_archive("vulkan", work)
        (work / "config.h").write_text("#define HAVE_POSIX 1\n")
        libplacebo = find_artifact(
            xcframework, "Libplacebo.xcframework", "Libplacebo", args.packages
        )
        libavutil = find_artifact(
            xcframework, "Libavutil.xcframework", "Libavutil", args.packages
        )

        for item, binary in pending:
            identifier = item["LibraryIdentifier"]
            headers = work / identifier / "include"
            headers.mkdir(parents=True)
            for library, module in [
                ("Libplacebo", "libplacebo"),
                ("Libavutil", "libavutil"),
            ]:
                xcframework_dir = libplacebo if library == "Libplacebo" else libavutil
                source_headers = framework_headers(xcframework_dir, identifier, library)
                (headers / module).symlink_to(source_headers, target_is_directory=True)

            variant = item.get("SupportedPlatformVariant")
            sdk = "iphonesimulator" if variant == "simulator" else "iphoneos"
            suffix = "-simulator" if variant == "simulator" else ""
            if variant == "maccatalyst":
                sdk = "macosx"
                suffix = "-macabi"
            sdk_path = run("xcrun", "--sdk", sdk, "--show-sdk-path").strip()

            archives = []
            for arch in item["SupportedArchitectures"]:
                if arch not in ("arm64", "x86_64"):
                    raise RuntimeError("Unsupported architecture: {}".format(arch))
                build = work / identifier / arch
                build.mkdir()
                archive = build / "Libmpv.a"
                run("xcrun", "lipo", binary, "-thin", arch, "-output", archive)
                if run("xcrun", "ar", "-t", archive).splitlines().count(MEMBER) != 1:
                    raise RuntimeError(
                        "Unexpected MPVKit backend archive: {}".format(binary)
                    )
                target = "{}-apple-ios{}{}".format(arch, TARGET_IOS_VERSION, suffix)
                obj = build / MEMBER
                run(
                    "xcrun", "clang",
                    "-target", target,
                    "-isysroot", sdk_path,
                    "-O2",
                    "-x", "objective-c",
                    "-fno-objc-arc",
                    "-I", work,
                    "-I", headers,
                    "-I", mpv,
                    "-I", mpv / "video/out/vulkan",
                    "-I", vulkan / "include",
                    "-c", backend,
                    "-o", obj,
                )
                run("xcrun", "ar", "-r", archive, obj)
                run("xcrun", "ranlib", archive)
                if run("xcrun", "ar", "-t", archive).splitlines().count(MEMBER) != 1:
                    raise RuntimeError(
                        "Backend member missing after replacement: {}".format(
                            identifier
                        )
                    )
                if MARKER not in run("xcrun", "nm", "-g", archive):
                    raise RuntimeError(
                        "Missing fixed backend marker: {}/{}".format(identifier, arch)
                    )
                archives.append(archive)

            # Stage next to the target so os.replace is atomic on the same volume.
            staged = binary.with_name("Libmpv.resize-fixed")
            try:
                run("xcrun", "lipo", "-create", *archives, "-output", staged)
                staged.chmod(binary.stat().st_mode)
                os.replace(staged, binary)
            finally:
                if staged.exists():
                    staged.unlink()
            print("[kazumi-mpv] Patched MoltenVK resize: {}".format(identifier))


if __name__ == "__main__":
    main()
