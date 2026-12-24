import Foundation
import Combine

@MainActor
final class SpeechRoleStore: ObservableObject {
    static let shared = SpeechRoleStore()
    let changes = PassthroughSubject<String, Never>()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ bookID: String) -> String {
        "com.mtsk.speech.roles.v1." + SpeechRoleConfiguration.digest(bookID)
    }

    func revision(for bookID: String) -> Data? { defaults.data(forKey: key(bookID)) }

    func selectSingleVoice(_ profile: TTSProviderProfile, for bookID: String) throws {
        var book = configuration(for: bookID)
        book.listeningMode = .single
        book.singleProfileID = profile.id
        book.singleVoice = profile.voice
        try save(book, for: bookID)
    }

    func selectCastProfile(_ profile: TTSProviderProfile, for bookID: String) throws {
        try PremiumGate.current?.require(.multiRoleListening)
        var book = configuration(for: bookID)
        book.listeningMode = .multiple
        book.castProfileID = profile.id
        try save(book, for: bookID)
    }

    func saveRole(_ edited: SpeechRole, replacing original: SpeechRole?, for bookID: String) throws {
        try PremiumGate.current?.require(.multiRoleListening)
        var book = configuration(for: bookID)
        if let original {
            let current = original.id == book.narrator.id ? book.narrator : book.roles.first { $0.id == original.id }
            guard current == original else { throw SpeechRoleIdentityError.roleUnavailable }
        }
        let isNarrator = edited.id == book.narrator.id
        guard isNarrator || SpeechRoleConfiguration.isExplicitSpeakerName(edited.name) else {
            throw SpeechRoleIdentityError.invalidName
        }
        var voice = edited
        voice.aliases = nil
        try book.updateRoleVoice(voice, isNew: original == nil)
        if !isNarrator { try book.setAliases(edited.aliases ?? [], for: edited.id) }
        try save(book, for: bookID)
    }

    func configuration(for bookID: String) -> SpeechRoleConfiguration {
        guard let data = defaults.data(forKey: key(bookID)),
              let configuration = try? JSONDecoder().decode(SpeechRoleConfiguration.self, from: data) else {
            return SpeechRoleConfiguration()
        }
        return configuration
    }

    /// Chapter preparation must not publish recursively into the active playback session.
    func prepare(bookID: String, text: String, sourceID: String, chapterID: String,
                 profiles: [TTSProviderProfile] = [], fallback: TTSProviderProfile = .defaultSystem) -> SpeechRoleConfiguration {
        var config = configuration(for: bookID)
        let narrator = config.narrator
        let offline = config.usesOfflineCasting(fallback: fallback)
        if config.analyzeLocally(text: text, sourceID: sourceID, chapterID: chapterID,
            voices: offline ? SpeechCastingVoice.installed(narrator: narrator, profiles: profiles, fallback: fallback) : []) {
            try? save(config, for: bookID, notify: false)
        }
        return config
    }

    func save(_ configuration: SpeechRoleConfiguration, for bookID: String, notify: Bool = true) throws {
        let data = try JSONEncoder().encode(configuration)
        defaults.set(data, forKey: key(bookID))
        if notify { changes.send(bookID) }
    }
}
