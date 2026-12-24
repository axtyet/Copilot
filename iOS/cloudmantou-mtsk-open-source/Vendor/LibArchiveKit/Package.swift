// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LibArchiveKit",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(name: "LibArchiveKit", targets: ["LibArchiveKit"])
    ],
    targets: [
        .binaryTarget(
            name: "CLibArchive",
            path: "LibArchive.xcframework"
        ),
        .target(
            name: "LibArchiveKit",
            dependencies: ["CLibArchive"],
            // zlib and bzip2 are SDK libraries; liblzma is compiled into libarchive.a
            // (the system liblzma is not public API).
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("bz2")
            ]
        )
    ],
    cLanguageStandard: .c11
)
