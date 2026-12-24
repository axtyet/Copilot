import Foundation

enum OfficialTTSConfig {
    /// Preserve the identifier used by saved speech profiles and role casting.
    static let profileID = UUID(uuidString: "10000000-0000-0000-0000-0000000000F1")!
    static let displayName = "官方模型"

    static var profile: TTSProviderProfile {
        TTSProviderProfile(
            id: profileID,
            name: displayName,
            kind: .mimo,
            endpoint: OfficialReaderSpeechConfig.defaultBaseURL,
            model: OfficialReaderSpeechConfig.synthesisModel,
            voice: "",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3)
        )
    }
}

extension TTSProviderProfile {
    var isOfficial: Bool { id == OfficialTTSConfig.profileID }
}
