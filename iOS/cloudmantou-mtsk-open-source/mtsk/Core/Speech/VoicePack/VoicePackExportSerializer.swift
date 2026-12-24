//
//  VoicePackExportSerializer.swift
//  mtsk
//
//  Exports TTS profiles to Legado-compatible httpTTS.json or mtsk-voicepack v1 JSON.
//  Keychain credentials and local login secrets are intentionally never serialized.
//

import Foundation

enum VoicePackExportError: LocalizedError, Equatable {
    case noExportableProfiles
    case noLegadoCompatibleProfiles

    var errorDescription: String? {
        switch self {
        case .noExportableProfiles:
            return "没有可导出的语音配置。"
        case .noLegadoCompatibleProfiles:
            return "所选语音中没有包含兼容阅读（Legado）的 HTTP TTS 规则。"
        }
    }
}

enum VoicePackExportSerializer {
    private struct LegadoExportItem: Encodable {
        let id: Int64
        let name: String
        let url: String
        let contentType: String?
        let concurrentRate: String?
        let header: String?
        let jsLib: String?
        let enabledCookieJar: Bool
        let loginUrl: String?
        let loginUi: String?
        let loginCheckJs: String?
        let lastUpdateTime: Int64
    }

    static func exportLegadoJSON(profiles: [TTSProviderProfile]) throws -> Data {
        let rules = profiles.compactMap { $0.voicePackConfig?.httpRule }
        guard !rules.isEmpty else {
            throw VoicePackExportError.noLegadoCompatibleProfiles
        }
        let items = rules.map { rule in
            LegadoExportItem(
                id: rule.id,
                name: rule.name,
                url: rule.url,
                contentType: rule.contentType,
                concurrentRate: rule.concurrentRate,
                header: rule.header,
                jsLib: rule.jsLib,
                enabledCookieJar: rule.enabledCookieJar,
                loginUrl: rule.loginUrl,
                loginUi: rule.loginUi,
                loginCheckJs: rule.loginCheckJs,
                lastUpdateTime: rule.lastUpdateTime
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(items)
    }

    static func exportMTSKPackageJSON(
        profiles: [TTSProviderProfile],
        packageName: String? = nil,
        exportedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> Data {
        let exportable = profiles.filter { !$0.isOfficial && $0.kind != .system && $0.kind != .localModel }
        guard !exportable.isEmpty else {
            throw VoicePackExportError.noExportableProfiles
        }

        let entries = exportable.map { profile in
            MTSKVoicePackEntry(
                externalID: profile.voicePackConfig?.externalID ?? profile.id.uuidString,
                name: profile.name,
                kind: profile.kind,
                endpoint: profile.endpoint,
                model: profile.model,
                voice: profile.voice,
                synthesisOptions: profile.synthesisOptions,
                lastUpdateTime: profile.voicePackConfig?.lastUpdateTime ?? exportedAt,
                httpRule: profile.voicePackConfig?.httpRule,
                availableVoices: profile.voicePackConfig?.availableVoices
            )
        }

        let envelope = MTSKVoicePackEnvelope(
            packageName: packageName,
            exportedAt: exportedAt,
            profiles: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }
}
