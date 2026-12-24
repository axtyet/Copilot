//
//  VoicePackArchiveInstaller.swift
//  mtsk
//
//  Safely extracts, validates, and manages disk storage for offline TTS voice pack
//  archives (.zip / .tar / .tar.bz2 / .tar.gz / .mtskvoice) supporting Piper/VITS,
//  Matcha, and Kokoro ONNX model layouts.
//

import CryptoKit
import Foundation
#if canImport(LibArchiveKit)
import LibArchiveKit
#endif

enum VoicePackArchiveError: LocalizedError, Equatable {
    case unsupportedArchiveFormat
    case unsafeArchivePath(String)
    case emptyOrCorruptedArchive(String)
    case missingRequiredFile(String)
    case checksumMismatch(String)
    case unsupportedLayout(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedArchiveFormat:
            return String(localized: "不支持的离线语音包格式，请选择 .zip、.tar.bz2、.tar.gz 或 .mtskvoice 模型包。")
        case .unsafeArchivePath(let path):
            return String(localized: "压缩包内包含不安全路径（\(path)），已拒绝导入。")
        case .emptyOrCorruptedArchive(let detail):
            return String(localized: "语音包解压失败：\(detail)")
        case .missingRequiredFile(let file):
            return String(localized: "离线语音包缺少必要文件：\(file)")
        case .checksumMismatch(let file):
            return String(localized: "文件校验失败（SHA-256 不匹配）：\(file)")
        case .unsupportedLayout(let reason):
            return String(localized: "无法识别离线模型结构：\(reason)")
        }
    }
}

struct StagedOfflineArchive: Equatable, Sendable {
    var candidate: VoicePackImportCandidate
    let stagingDirectory: URL
    let stagingCleanupRoot: URL
}

struct ResolvedOfflineModelFiles: Equatable, Sendable {
    let packDirectory: URL
    let modelURL: URL
    let tokensURL: URL
    let lexiconPaths: [String]
    let voicesURL: URL?
    let dataDirURL: URL?
    let dictDirURL: URL?
    let vocoderURL: URL?
    let ruleFstPaths: [String]
}

final class VoicePackArchiveInstaller: @unchecked Sendable {
    static let shared = VoicePackArchiveInstaller()

    /// Offline ONNX voice packs can be several hundred megabytes (e.g. Kokoro multi-lang).
    static let defaultMaximumTotalBytes: Int64 = 2_147_483_648   // 2 GiB
    static let defaultMaximumEntryBytes: Int64 = 805_306_368     // 768 MiB
    static let defaultMaximumEntries: Int = 30_000

    static let fileExtension = "mtskvoice"

    let voicePacksRoot: URL
    private let stagingRoot: URL
    private let fileManager: FileManager

    init(
        voicePacksRoot: URL? = nil,
        stagingRoot: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let voicePacksRoot {
            self.voicePacksRoot = voicePacksRoot
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.voicePacksRoot = appSupport.appendingPathComponent("VoicePacks", isDirectory: true)
        }
        if let stagingRoot {
            self.stagingRoot = stagingRoot
        } else {
            self.stagingRoot = fileManager.temporaryDirectory.appendingPathComponent("mtsk_voicepack_staging", isDirectory: true)
        }
    }

    // MARK: - Archive Format Sniffing

    static func isSupportedArchiveExtension(_ fileURL: URL) -> Bool {
        let lowerName = fileURL.lastPathComponent.lowercased()
        let multiSuffixes = [".tar.bz2", ".tar.gz", ".tar.xz"]
        if multiSuffixes.contains(where: { lowerName.hasSuffix($0) }) {
            return true
        }
        switch fileURL.pathExtension.lowercased() {
        case fileExtension, "zip", "tar", "tbz", "tbz2", "tgz", "txz":
            return true
        default:
            return false
        }
    }

    /// Header-only inspection used by `ExternalFileImportKind` so ordinary `.zip` files
    /// or non-existent paths never misroute into offline voice pack import.
    static func looksLikeOfflineVoicePackArchive(at fileURL: URL) -> Bool {
        guard fileURL.isFileURL, isSupportedArchiveExtension(fileURL) else {
            return false
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir),
              !isDir.boolValue else {
            return false
        }
        if fileURL.pathExtension.lowercased() == fileExtension {
            return true
        }
        #if canImport(LibArchiveKit)
        guard let entries = try? LibArchiveReader.shared.listEntryNames(
            archivePath: fileURL.path,
            maximumEntries: defaultMaximumEntries
        ) else {
            return false
        }
        let filtered = entries.compactMap { normalizedVisibleRelativePath($0) }
        if filtered.contains(where: { URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "mtsk-voicepack.json" }) {
            return true
        }
        let hasTokens = filtered.contains { URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "tokens.txt" }
        let hasONNX = filtered.contains {
            let lower = URL(fileURLWithPath: $0).lastPathComponent.lowercased()
            return lower.hasSuffix(".onnx") && !lower.hasSuffix(".onnx.json")
        }
        return hasTokens && hasONNX
        #else
        return false
        #endif
    }

    // MARK: - Stage, Commit, Cleanup

    func stageArchive(at archiveURL: URL) async throws -> StagedOfflineArchive {
        guard Self.isSupportedArchiveExtension(archiveURL) else {
            throw VoicePackArchiveError.unsupportedArchiveFormat
        }
        return try await Task.detached(priority: .userInitiated) { [self] in
            try stageArchiveSync(at: archiveURL)
        }.value
    }

    func commitStagedArchive(_ staged: StagedOfflineArchive) throws -> OfflineVoicePackDescriptor {
        guard var descriptor = staged.candidate.profile.voicePackConfig?.offlinePack else {
            throw VoicePackArchiveError.unsupportedLayout("缺少离线模型描述信息")
        }

        try ensureVoicePacksRootPrepared()

        let finalName = Self.sanitizedDirectoryName(descriptor.directoryName)
        descriptor.directoryName = finalName
        let destination = voicePacksRoot.appendingPathComponent(finalName, isDirectory: true)

        if fileManager.fileExists(atPath: destination.path) {
            let backup = voicePacksRoot.appendingPathComponent(".replacing-\(UUID().uuidString)", isDirectory: true)
            try fileManager.moveItem(at: destination, to: backup)
            do {
                try fileManager.moveItem(at: staged.stagingDirectory, to: destination)
                try? fileManager.removeItem(at: backup)
            } catch {
                try? fileManager.moveItem(at: backup, to: destination)
                throw error
            }
        } else {
            try fileManager.moveItem(at: staged.stagingDirectory, to: destination)
        }

        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var mutableDest = destination
        try? mutableDest.setResourceValues(excluded)

        cleanupStagingRoot(staged.stagingCleanupRoot)
        return descriptor
    }

    func cleanupStagedArchive(_ staged: StagedOfflineArchive) {
        cleanupStagingRoot(staged.stagingCleanupRoot)
    }

    func removeInstalledPack(for profile: TTSProviderProfile) {
        guard let descriptor = profile.voicePackConfig?.offlinePack else { return }
        removeInstalledPack(directoryName: descriptor.directoryName)
    }

    func removeInstalledPack(directoryName: String) {
        let cleaned = Self.sanitizedDirectoryName(directoryName)
        guard !cleaned.isEmpty else { return }
        let target = voicePacksRoot.appendingPathComponent(cleaned, isDirectory: true).standardizedFileURL
        let rootPath = voicePacksRoot.standardizedFileURL.path
        guard target.path.hasPrefix(rootPath + "/") else { return }
        try? fileManager.removeItem(at: target)
    }

    func directoryURL(for descriptor: OfflineVoicePackDescriptor) -> URL? {
        let cleaned = Self.sanitizedDirectoryName(descriptor.directoryName)
        guard !cleaned.isEmpty else { return nil }
        let target = voicePacksRoot.appendingPathComponent(cleaned, isDirectory: true).standardizedFileURL
        let rootPath = voicePacksRoot.standardizedFileURL.path
        guard target.path.hasPrefix(rootPath + "/") else { return nil }
        return target
    }

    func resolveFiles(for descriptor: OfflineVoicePackDescriptor) throws -> ResolvedOfflineModelFiles {
        guard let packDir = directoryURL(for: descriptor) else {
            throw VoicePackArchiveError.unsupportedLayout("非法离线语音包目录")
        }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: packDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw VoicePackArchiveError.missingRequiredFile("离线模型目录已被删除")
        }

        let modelURL = try resolveSafeSubpath(descriptor.modelRelativePath, under: packDir)
        let tokensURL = try resolveSafeSubpath(descriptor.tokensRelativePath, under: packDir)
        guard fileManager.fileExists(atPath: modelURL.path) else {
            throw VoicePackArchiveError.missingRequiredFile(descriptor.modelRelativePath)
        }
        guard fileManager.fileExists(atPath: tokensURL.path) else {
            throw VoicePackArchiveError.missingRequiredFile(descriptor.tokensRelativePath)
        }

        let lexiconPaths = try parseCommaSeparatedSubpaths(descriptor.lexiconRelativePath, under: packDir)
        let ruleFstPaths = try parseCommaSeparatedSubpaths(descriptor.ruleFstsRelativePath, under: packDir)
        let voicesURL = try descriptor.voicesRelativePath.map { try resolveSafeSubpath($0, under: packDir) }
        let dataDirURL = try descriptor.dataDirRelativePath.map { try resolveSafeSubpath($0, under: packDir) }
        let dictDirURL = try descriptor.dictDirRelativePath.map { try resolveSafeSubpath($0, under: packDir) }
        let vocoderURL = try descriptor.vocoderRelativePath.map { try resolveSafeSubpath($0, under: packDir) }

        return ResolvedOfflineModelFiles(
            packDirectory: packDir,
            modelURL: modelURL,
            tokensURL: tokensURL,
            lexiconPaths: lexiconPaths,
            voicesURL: voicesURL,
            dataDirURL: dataDirURL,
            dictDirURL: dictDirURL,
            vocoderURL: vocoderURL,
            ruleFstPaths: ruleFstPaths
        )
    }

    func totalInstalledBytes() -> Int64 {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: voicePacksRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return entries.reduce(0) { $0 + directoryByteSize(at: $1) }
    }

    // MARK: - Private Staging & Detection

    private func stageArchiveSync(at archiveURL: URL) throws -> StagedOfflineArchive {
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stageID = UUID().uuidString
        let stageRoot = stagingRoot.appendingPathComponent("stage-\(stageID)", isDirectory: true)
        try fileManager.createDirectory(at: stageRoot, withIntermediateDirectories: true)

        do {
            #if canImport(LibArchiveKit)
            do {
                try LibArchiveReader.shared.extractPublication(
                    archivePath: archiveURL.path,
                    to: stageRoot,
                    maximumBytes: Self.defaultMaximumTotalBytes,
                    maximumEntryBytes: Self.defaultMaximumEntryBytes,
                    maximumEntries: Self.defaultMaximumEntries
                )
            } catch let error as LibArchiveError {
                switch error {
                case .unsafeEntryPath(let badPath):
                    throw VoicePackArchiveError.unsafeArchivePath(badPath)
                case .openFailed(let msg),
                     .readFailed(let msg),
                     .passphraseRequired(let msg),
                     .unsupportedEncryption(let msg),
                     .invalidPassphrase(let msg),
                     .limitExceeded(let msg):
                    throw VoicePackArchiveError.emptyOrCorruptedArchive(msg)
                }
            }
            #else
            throw VoicePackArchiveError.emptyOrCorruptedArchive("LibArchiveKit 不可用")
            #endif

            try verifyNoSymbolicLinks(under: stageRoot)
            removeAppleMetadataFiles(under: stageRoot)

            let packageRoot = try unwrapSingleRootDirectory(from: stageRoot)
            let candidate = try inspectAndBuildCandidate(
                at: packageRoot,
                archiveBaseName: Self.stripArchiveExtension(archiveURL.lastPathComponent)
            )
            return StagedOfflineArchive(
                candidate: candidate,
                stagingDirectory: packageRoot,
                stagingCleanupRoot: stageRoot
            )
        } catch {
            try? fileManager.removeItem(at: stageRoot)
            throw error
        }
    }

    private func inspectAndBuildCandidate(
        at packageRoot: URL,
        archiveBaseName: String
    ) throws -> VoicePackImportCandidate {
        let files = try collectRelativeFiles(under: packageRoot)
        let directories = collectRelativeDirectories(under: packageRoot)
        guard !files.isEmpty else {
            throw VoicePackArchiveError.emptyOrCorruptedArchive("压缩包内无有效模型文件")
        }

        let manifest = try loadManifestIfPresent(in: packageRoot, files: files)

        // Check manifest-declared per-file checksums first if provided.
        if let checksums = manifest?.checksums {
            for (relPath, expectedHex) in checksums {
                let fileURL = try resolveSafeSubpath(relPath, under: packageRoot)
                guard fileManager.fileExists(atPath: fileURL.path) else {
                    throw VoicePackArchiveError.missingRequiredFile(relPath)
                }
                let actual = try sha256Hex(of: fileURL)
                guard actual.caseInsensitiveCompare(expectedHex.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame else {
                    throw VoicePackArchiveError.checksumMismatch(relPath)
                }
            }
        }

        let detection = try resolveModelDescriptor(
            manifest: manifest,
            packageRoot: packageRoot,
            files: files,
            directories: directories,
            archiveBaseName: archiveBaseName
        )

        if let expectedModelHash = manifest?.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expectedModelHash.isEmpty {
            let modelFileURL = try resolveSafeSubpath(detection.descriptor.modelRelativePath, under: packageRoot)
            let actual = try sha256Hex(of: modelFileURL)
            guard actual.caseInsensitiveCompare(expectedModelHash) == .orderedSame else {
                throw VoicePackArchiveError.checksumMismatch(detection.descriptor.modelRelativePath)
            }
        }

        var descriptor = detection.descriptor
        descriptor.installedBytes = directoryByteSize(at: packageRoot)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let displayName = detection.displayName
        let defaultVoiceID = detection.availableVoices.first?.id ?? "speaker-\(descriptor.defaultSpeakerID)"
        let sampleRate = descriptor.sampleRate ?? 22050

        let config = TTSVoicePackConfig(
            origin: .localOfflineModel,
            externalID: descriptor.packID,
            packageName: displayName,
            lastUpdateTime: manifest?.lastUpdateTime ?? nowMs,
            httpRule: nil,
            availableVoices: detection.availableVoices,
            offlinePack: descriptor
        )

        let profile = TTSProviderProfile(
            name: displayName,
            kind: .localModel,
            endpoint: "",
            model: descriptor.engine.rawValue,
            voice: defaultVoiceID,
            synthesisOptions: TTSSynthesisOptions(format: .wav, sampleRate: sampleRate),
            voicePackConfig: config
        )

        let previewSummary = """
        \(descriptor.engine.displayName)
        model: \(descriptor.modelRelativePath)
        tokens: \(descriptor.tokensRelativePath)
        size: \(ByteCountFormatter.string(fromByteCount: descriptor.installedBytes, countStyle: .file))
        """

        return VoicePackImportCandidate(
            id: "localModel:\(descriptor.packID)",
            profile: profile,
            sourceFormat: .offlineArchive,
            rawJSONPreview: previewSummary
        )
    }

    private struct ResolvedDescriptorResult {
        let descriptor: OfflineVoicePackDescriptor
        let displayName: String
        let availableVoices: [TTSVoiceOption]
    }

    private func resolveModelDescriptor(
        manifest: OfflineVoicePackManifest?,
        packageRoot: URL,
        files: [String],
        directories: [String],
        archiveBaseName: String
    ) throws -> ResolvedDescriptorResult {
        // 1. tokens.txt
        let tokensPath: String
        if let explicitTokens = nonEmpty(manifest?.tokens) {
            let url = try resolveSafeSubpath(explicitTokens, under: packageRoot)
            guard fileManager.fileExists(atPath: url.path) else {
                throw VoicePackArchiveError.missingRequiredFile(explicitTokens)
            }
            tokensPath = explicitTokens
        } else if let found = files
            .filter({ URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "tokens.txt" })
            .sorted(by: shallowestFirst)
            .first {
            tokensPath = found
        } else {
            throw VoicePackArchiveError.missingRequiredFile("tokens.txt")
        }

        // 2. .onnx weights
        let onnxFiles = files
            .filter { path in
                let lower = URL(fileURLWithPath: path).lastPathComponent.lowercased()
                return lower.hasSuffix(".onnx") && !lower.hasSuffix(".onnx.json")
            }
            .sorted(by: shallowestFirst)

        if manifest?.model == nil && onnxFiles.isEmpty {
            throw VoicePackArchiveError.missingRequiredFile("*.onnx")
        }

        let vocoderCandidate = onnxFiles.first { isVocoderFilename($0) }
        let acousticCandidate = onnxFiles.first { !isVocoderFilename($0) } ?? onnxFiles.first

        // 3. Companion paths
        let lexiconPath: String? = try {
            if let explicit = nonEmpty(manifest?.lexicon) {
                for sub in explicit.split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) }) where !sub.isEmpty {
                    let url = try resolveSafeSubpath(sub, under: packageRoot)
                    guard fileManager.fileExists(atPath: url.path) else {
                        throw VoicePackArchiveError.missingRequiredFile(sub)
                    }
                }
                return explicit
            }
            let lexicons = files
                .filter { path in
                    let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
                    return name == "lexicon.txt" || (name.hasPrefix("lexicon") && name.hasSuffix(".txt"))
                }
                .sorted(by: shallowestFirst)
            if lexicons.isEmpty { return nil }
            if let exact = lexicons.first(where: { URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "lexicon.txt" }) {
                return exact
            }
            return lexicons.joined(separator: ",")
        }()

        let voicesPath: String? = try {
            if let explicit = nonEmpty(manifest?.voices) {
                let url = try resolveSafeSubpath(explicit, under: packageRoot)
                guard fileManager.fileExists(atPath: url.path) else {
                    throw VoicePackArchiveError.missingRequiredFile(explicit)
                }
                return explicit
            }
            return files
                .filter { path in
                    let lower = URL(fileURLWithPath: path).lastPathComponent.lowercased()
                    return lower == "voices.bin" || (lower.contains("voices") && lower.hasSuffix(".bin"))
                }
                .sorted(by: shallowestFirst)
                .first
        }()

        let dictDirPath: String? = try {
            if let explicit = nonEmpty(manifest?.dictDir) {
                let url = try resolveSafeSubpath(explicit, under: packageRoot)
                guard fileManager.fileExists(atPath: url.path) else {
                    throw VoicePackArchiveError.missingRequiredFile(explicit)
                }
                return explicit
            }
            return directories
                .filter { URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "dict" }
                .sorted(by: shallowestFirst)
                .first
        }()

        let dataDirPath: String? = try {
            if let explicit = nonEmpty(manifest?.dataDir) {
                let url = try resolveSafeSubpath(explicit, under: packageRoot)
                guard fileManager.fileExists(atPath: url.path) else {
                    throw VoicePackArchiveError.missingRequiredFile(explicit)
                }
                return explicit
            }
            return directories
                .filter { URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "espeak-ng-data" }
                .sorted(by: shallowestFirst)
                .first
        }()

        let ruleFstsPath: String? = try {
            if let explicit = nonEmpty(manifest?.ruleFsts) {
                for sub in explicit.split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) }) where !sub.isEmpty {
                    let url = try resolveSafeSubpath(sub, under: packageRoot)
                    guard fileManager.fileExists(atPath: url.path) else {
                        throw VoicePackArchiveError.missingRequiredFile(sub)
                    }
                }
                return explicit
            }
            let fsts = files
                .filter { $0.lowercased().hasSuffix(".fst") }
                .sorted(by: shallowestFirst)
            return fsts.isEmpty ? nil : fsts.joined(separator: ",")
        }()

        // 4. Engine determination
        let engine: OfflineVoicePackEngine
        let modelPath: String
        let vocoderPath: String?

        if let explicitEngine = manifest?.engine {
            engine = explicitEngine
            modelPath = try {
                if let m = nonEmpty(manifest?.model) {
                    let u = try resolveSafeSubpath(m, under: packageRoot)
                    guard fileManager.fileExists(atPath: u.path) else {
                        throw VoicePackArchiveError.missingRequiredFile(m)
                    }
                    return m
                }
                guard let m = acousticCandidate else {
                    throw VoicePackArchiveError.missingRequiredFile("*.onnx")
                }
                return m
            }()
            vocoderPath = try {
                if let v = nonEmpty(manifest?.vocoder) {
                    let u = try resolveSafeSubpath(v, under: packageRoot)
                    guard fileManager.fileExists(atPath: u.path) else {
                        throw VoicePackArchiveError.missingRequiredFile(v)
                    }
                    return v
                }
                return engine == .matcha ? vocoderCandidate : nil
            }()
        } else if voicesPath != nil || onnxFiles.contains(where: { $0.lowercased().contains("kokoro") }) {
            engine = .kokoro
            guard let model = onnxFiles.first(where: { $0.lowercased().contains("kokoro") }) ?? acousticCandidate else {
                throw VoicePackArchiveError.missingRequiredFile("*.onnx")
            }
            guard voicesPath != nil else {
                throw VoicePackArchiveError.missingRequiredFile("voices.bin")
            }
            modelPath = model
            vocoderPath = nil
        } else if (vocoderCandidate != nil && acousticCandidate != nil && vocoderCandidate != acousticCandidate)
                    || onnxFiles.contains(where: { $0.lowercased().contains("matcha") }) {
            engine = .matcha
            guard let model = acousticCandidate else {
                throw VoicePackArchiveError.missingRequiredFile("acoustic *.onnx")
            }
            guard let vocoder = vocoderCandidate else {
                throw VoicePackArchiveError.missingRequiredFile("*vocoder*.onnx")
            }
            modelPath = model
            vocoderPath = vocoder
        } else {
            engine = .vitsPiper
            guard let model = acousticCandidate else {
                throw VoicePackArchiveError.missingRequiredFile("*.onnx")
            }
            modelPath = model
            vocoderPath = nil
        }

        if engine == .matcha && (vocoderPath == nil || vocoderPath?.isEmpty == true) {
            throw VoicePackArchiveError.missingRequiredFile("vocoder (*.onnx)")
        }
        if engine == .kokoro && (voicesPath == nil || voicesPath?.isEmpty == true) {
            throw VoicePackArchiveError.missingRequiredFile("voices.bin")
        }

        // 5. Companion *.onnx.json metadata (Piper speaker map & sample rate)
        let companionMeta = loadCompanionPiperMetadata(
            forModelRelativePath: modelPath,
            files: files,
            packageRoot: packageRoot
        )

        let modelFileURL = try resolveSafeSubpath(modelPath, under: packageRoot)
        let modelSHA256 = try sha256Hex(of: modelFileURL)
        let shortHash = String(modelSHA256.prefix(12))

        let fallbackName = nonEmpty(manifest?.name)
            ?? nonEmpty(manifest?.packageName)
            ?? nonEmpty(archiveBaseName)
            ?? URL(fileURLWithPath: modelPath).deletingPathExtension().lastPathComponent
        let sanitizedBase = Self.sanitizedDirectoryName(fallbackName)
        let rawExternalID = nonEmpty(manifest?.id)
            ?? nonEmpty(manifest?.externalID)
            ?? "\(sanitizedBase)-\(shortHash)"
        let directoryName = "\(sanitizedBase)-\(shortHash)"

        let sampleRate = manifest?.sampleRate ?? companionMeta.sampleRate
        let defaultSID = manifest?.defaultSpeakerID ?? 0

        let voices: [TTSVoiceOption]
        if let declared = manifest?.availableVoices, !declared.isEmpty {
            voices = declared
        } else if !companionMeta.voices.isEmpty {
            voices = companionMeta.voices
        } else if let count = manifest?.speakerCount, count > 1 {
            voices = (0..<min(count, 200)).map { sid in
                TTSVoiceOption(id: String(sid), name: "说话人 \(sid)", speakerID: sid)
            }
        } else {
            voices = [TTSVoiceOption(id: String(defaultSID), name: "默认音色", speakerID: defaultSID)]
        }

        let speakerCount = max(manifest?.speakerCount ?? companionMeta.speakerCount ?? voices.count, 1)

        let descriptor = OfflineVoicePackDescriptor(
            packID: rawExternalID,
            directoryName: directoryName,
            engine: engine,
            modelRelativePath: modelPath,
            tokensRelativePath: tokensPath,
            lexiconRelativePath: lexiconPath,
            voicesRelativePath: voicesPath,
            dataDirRelativePath: dataDirPath,
            dictDirRelativePath: dictDirPath,
            ruleFstsRelativePath: ruleFstsPath,
            vocoderRelativePath: vocoderPath,
            sampleRate: sampleRate,
            defaultSpeakerID: defaultSID,
            speakerCount: speakerCount,
            checksumSHA256: modelSHA256,
            installedBytes: 0
        )

        return ResolvedDescriptorResult(
            descriptor: descriptor,
            displayName: fallbackName,
            availableVoices: voices
        )
    }

    // MARK: - Helpers & Safety

    private func ensureVoicePacksRootPrepared() throws {
        try fileManager.createDirectory(at: voicePacksRoot, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var root = voicePacksRoot
        try? root.setResourceValues(excluded)
    }

    private func cleanupStagingRoot(_ url: URL) {
        let standardized = url.standardizedFileURL
        let rootPath = stagingRoot.standardizedFileURL.path
        if standardized.path.hasPrefix(rootPath + "/") {
            try? fileManager.removeItem(at: standardized)
        }
    }

    private func verifyNoSymbolicLinks(under directory: URL) throws {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }
        for case let itemURL as URL in enumerator {
            if let values = try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
               values.isSymbolicLink == true {
                throw VoicePackArchiveError.unsafeArchivePath(itemURL.lastPathComponent)
            }
        }
    }

    private func removeAppleMetadataFiles(under directory: URL) {
        let macosx = directory.appendingPathComponent("__MACOSX", isDirectory: true)
        if fileManager.fileExists(atPath: macosx.path) {
            try? fileManager.removeItem(at: macosx)
        }
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return
        }
        var toDelete: [URL] = []
        for case let itemURL as URL in enumerator {
            let name = itemURL.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") || name == "__MACOSX" {
                toDelete.append(itemURL)
            }
        }
        for url in toDelete {
            try? fileManager.removeItem(at: url)
        }
    }

    private func unwrapSingleRootDirectory(from stageRoot: URL) throws -> URL {
        var current = stageRoot
        for _ in 0..<3 {
            let contents = try fileManager.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            ).filter { !Self.isIgnoredSystemEntry($0.lastPathComponent) }

            guard contents.count == 1,
                  let single = contents.first,
                  (try? single.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                break
            }
            current = single
        }
        return current
    }

    private func collectRelativeFiles(under root: URL) throws -> [String] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return []
        }
        let basePrefix = root.standardizedFileURL.path + "/"
        var files: [String] = []
        for case let itemURL as URL in enumerator {
            if Self.isIgnoredSystemEntry(itemURL.lastPathComponent) { continue }
            guard (try? itemURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let full = itemURL.standardizedFileURL.path
            if full.hasPrefix(basePrefix) {
                files.append(String(full.dropFirst(basePrefix.count)))
            }
        }
        return files
    }

    private func collectRelativeDirectories(under root: URL) -> [String] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return []
        }
        let basePrefix = root.standardizedFileURL.path + "/"
        var dirs: [String] = []
        for case let itemURL as URL in enumerator {
            if Self.isIgnoredSystemEntry(itemURL.lastPathComponent) { continue }
            guard (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            let full = itemURL.standardizedFileURL.path
            if full.hasPrefix(basePrefix) {
                dirs.append(String(full.dropFirst(basePrefix.count)))
            }
        }
        return dirs
    }

    private func parseCommaSeparatedSubpaths(_ raw: String?, under root: URL) throws -> [String] {
        guard let raw = nonEmpty(raw) else { return [] }
        var resolved: [String] = []
        for part in raw.split(separator: ",") {
            let trimmed = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = try resolveSafeSubpath(trimmed, under: root)
            if fileManager.fileExists(atPath: url.path) {
                resolved.append(url.path)
            }
        }
        return resolved
    }

    private func resolveSafeSubpath(_ relativePath: String, under root: URL) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("\\") else {
            throw VoicePackArchiveError.unsafeArchivePath(relativePath)
        }
        let candidate = root.appendingPathComponent(trimmed).standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard candidate.path.hasPrefix(rootPath + "/") else {
            throw VoicePackArchiveError.unsafeArchivePath(relativePath)
        }
        return candidate
    }

    private func directoryByteSize(at directory: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 256 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func loadManifestIfPresent(
        in packageRoot: URL,
        files: [String]
    ) throws -> OfflineVoicePackManifest? {
        guard let manifestRel = files
            .filter({ URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "mtsk-voicepack.json" })
            .sorted(by: shallowestFirst)
            .first else {
            return nil
        }
        let url = try resolveSafeSubpath(manifestRel, under: packageRoot)
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if let manifest = try? decoder.decode(OfflineVoicePackManifest.self, from: data) {
            return manifest
        }
        if let envelope = try? decoder.decode(MTSKVoicePackEnvelope.self, from: data),
           let first = envelope.profiles.first {
            return OfflineVoicePackManifest(
                id: first.externalID,
                externalID: first.externalID,
                name: first.name,
                packageName: envelope.packageName,
                engineRaw: first.model,
                model: nil,
                tokens: nil,
                lexicon: nil,
                voices: nil,
                dataDir: nil,
                dictDir: nil,
                ruleFsts: nil,
                vocoder: nil,
                sampleRate: first.synthesisOptions?.sampleRate,
                defaultSpeakerID: nil,
                speakerCount: nil,
                sha256: nil,
                checksums: nil,
                lastUpdateTime: first.lastUpdateTime ?? envelope.exportedAt,
                availableVoices: first.availableVoices
            )
        }
        throw VoicePackArchiveError.unsupportedLayout("mtsk-voicepack.json 格式无效")
    }

    private struct CompanionPiperMetadata {
        var sampleRate: Int?
        var speakerCount: Int?
        var voices: [TTSVoiceOption] = []
    }

    private func loadCompanionPiperMetadata(
        forModelRelativePath modelPath: String,
        files: [String],
        packageRoot: URL
    ) -> CompanionPiperMetadata {
        let jsonCandidates = [
            modelPath + ".json",
            files.first(where: { $0.lowercased().hasSuffix(".onnx.json") })
        ].compactMap { $0 }

        for candidateRel in jsonCandidates {
            guard let url = try? resolveSafeSubpath(candidateRel, under: packageRoot),
                  let data = try? Data(contentsOf: url),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            var meta = CompanionPiperMetadata()
            if let audio = obj["audio"] as? [String: Any],
               let sr = audio["sample_rate"] as? Int, sr > 0 {
                meta.sampleRate = sr
            }
            if let num = obj["num_speakers"] as? Int, num > 0 {
                meta.speakerCount = num
            }
            if let map = obj["speaker_id_map"] as? [String: Int], !map.isEmpty {
                meta.voices = map
                    .sorted { $0.value < $1.value }
                    .map { TTSVoiceOption(id: String($0.value), name: $0.key, speakerID: $0.value) }
                meta.speakerCount = max(meta.speakerCount ?? 0, map.count)
            }
            return meta
        }
        return CompanionPiperMetadata()
    }

    private func isVocoderFilename(_ path: String) -> Bool {
        let lower = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return lower.contains("vocoder")
            || lower.contains("vocos")
            || lower.contains("hifigan")
            || lower.contains("istftnet")
    }

    private func shallowestFirst(_ lhs: String, _ rhs: String) -> Bool {
        let lDepth = lhs.split(separator: "/").count
        let rDepth = rhs.split(separator: "/").count
        if lDepth != rDepth { return lDepth < rDepth }
        return lhs < rhs
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func isIgnoredSystemEntry(_ name: String) -> Bool {
        name == "__MACOSX" || name == ".DS_Store" || name.hasPrefix("._")
    }

    private static func normalizedVisibleRelativePath(_ raw: String) -> String? {
        let components = raw.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return nil }
        if components.contains(where: { isIgnoredSystemEntry($0) }) {
            return nil
        }
        return components.joined(separator: "/")
    }

    private static func stripArchiveExtension(_ filename: String) -> String {
        let lower = filename.lowercased()
        for suffix in [".tar.bz2", ".tar.gz", ".tar.xz", ".mtskvoice", ".zip", ".tar", ".tbz2", ".tbz", ".tgz", ".txz"] {
            if lower.hasSuffix(suffix) {
                return String(filename.dropLast(suffix.count))
            }
        }
        return URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
    }

    static func sanitizedDirectoryName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { scalar -> Character in
            if allowed.contains(scalar) {
                return Character(scalar)
            }
            return "-"
        }
        let collapsed = String(cleaned)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        return collapsed.isEmpty ? "voicepack" : String(collapsed.prefix(64))
    }
}

private struct OfflineVoicePackManifest: Decodable {
    var id: String?
    var externalID: String?
    var name: String?
    var packageName: String?
    var engineRaw: String?
    var model: String?
    var tokens: String?
    var lexicon: String?
    var voices: String?
    var dataDir: String?
    var dictDir: String?
    var ruleFsts: String?
    var vocoder: String?
    var sampleRate: Int?
    var defaultSpeakerID: Int?
    var speakerCount: Int?
    var sha256: String?
    var checksums: [String: String]?
    var lastUpdateTime: Int64?
    var availableVoices: [TTSVoiceOption]?

    enum CodingKeys: String, CodingKey {
        case id, externalID, name, packageName, engine, model, tokens, lexicon
        case voices, dataDir, dictDir, ruleFsts, vocoder, sampleRate
        case defaultSpeakerID, sid, speakerCount, sha256, checksums
        case lastUpdateTime, availableVoices
    }

    init(
        id: String? = nil,
        externalID: String? = nil,
        name: String? = nil,
        packageName: String? = nil,
        engineRaw: String? = nil,
        model: String? = nil,
        tokens: String? = nil,
        lexicon: String? = nil,
        voices: String? = nil,
        dataDir: String? = nil,
        dictDir: String? = nil,
        ruleFsts: String? = nil,
        vocoder: String? = nil,
        sampleRate: Int? = nil,
        defaultSpeakerID: Int? = nil,
        speakerCount: Int? = nil,
        sha256: String? = nil,
        checksums: [String: String]? = nil,
        lastUpdateTime: Int64? = nil,
        availableVoices: [TTSVoiceOption]? = nil
    ) {
        self.id = id
        self.externalID = externalID
        self.name = name
        self.packageName = packageName
        self.engineRaw = engineRaw
        self.model = model
        self.tokens = tokens
        self.lexicon = lexicon
        self.voices = voices
        self.dataDir = dataDir
        self.dictDir = dictDir
        self.ruleFsts = ruleFsts
        self.vocoder = vocoder
        self.sampleRate = sampleRate
        self.defaultSpeakerID = defaultSpeakerID
        self.speakerCount = speakerCount
        self.sha256 = sha256
        self.checksums = checksums
        self.lastUpdateTime = lastUpdateTime
        self.availableVoices = availableVoices
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id)
        self.externalID = try c.decodeIfPresent(String.self, forKey: .externalID)
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.packageName = try c.decodeIfPresent(String.self, forKey: .packageName)
        self.engineRaw = try c.decodeIfPresent(String.self, forKey: .engine)
        self.model = try c.decodeIfPresent(String.self, forKey: .model)
        self.tokens = try c.decodeIfPresent(String.self, forKey: .tokens)
        self.lexicon = try c.decodeIfPresent(String.self, forKey: .lexicon)
        self.voices = try c.decodeIfPresent(String.self, forKey: .voices)
        self.dataDir = try c.decodeIfPresent(String.self, forKey: .dataDir)
        self.dictDir = try c.decodeIfPresent(String.self, forKey: .dictDir)
        self.ruleFsts = try c.decodeIfPresent(String.self, forKey: .ruleFsts)
        self.vocoder = try c.decodeIfPresent(String.self, forKey: .vocoder)
        self.sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate)
        let explicitSID = try c.decodeIfPresent(Int.self, forKey: .defaultSpeakerID)
        let fallbackSID = try c.decodeIfPresent(Int.self, forKey: .sid)
        self.defaultSpeakerID = explicitSID ?? fallbackSID
        self.speakerCount = try c.decodeIfPresent(Int.self, forKey: .speakerCount)
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.checksums = try c.decodeIfPresent([String: String].self, forKey: .checksums)
        self.lastUpdateTime = try c.decodeIfPresent(Int64.self, forKey: .lastUpdateTime)
        self.availableVoices = try c.decodeIfPresent([TTSVoiceOption].self, forKey: .availableVoices)
    }

    var engine: OfflineVoicePackEngine? {
        guard let raw = engineRaw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        if let direct = OfflineVoicePackEngine(rawValue: raw) {
            return direct
        }
        if raw.contains("kokoro") { return .kokoro }
        if raw.contains("matcha") { return .matcha }
        if raw.contains("vits") || raw.contains("piper") { return .vitsPiper }
        if raw.contains("sherpa") { return .sherpaAuto }
        return nil
    }
}
