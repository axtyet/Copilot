import Foundation

struct SpeechRoleAIReview: Identifiable, Sendable {
    struct Chapter: Equatable, Sendable {
        let bookID: String
        let sourceID: String
        let chapterID: String
    }

    enum Selection: Hashable, Sendable {
        case skip
        case narrator
        case role(UUID)
        case suggestedName(String)
    }

    struct Applied: Equatable {
        let count: Int
        let skipped: Int
    }

    let id = UUID()
    let chapter: Chapter
    let dialogues: [SpeechDialogue]
    let roles: [SpeechRole]
    private let digest: String
    private let roleIndices: [String: Int]

    init(chapter: Chapter, text: String, configuration: SpeechRoleConfiguration) {
        self.chapter = chapter
        digest = SpeechRoleConfiguration.chapterDigest(text)
        roles = configuration.roles
        roleIndices = configuration.speakerRoleIndices
        let ns = text as NSString
        dialogues = Self.unresolvedRanges(in: text, chapter: chapter, digest: digest, configuration: configuration)
            .enumerated().map { id, range in
                SpeechDialogue(id: id, range: range, text: ns.substring(with: range))
            }
    }

    func role(named name: String) -> SpeechRole? {
        roleIndices[SpeechRoleConfiguration.speakerNameKey(name)].map { roles[$0] }
    }

    /// Confirmations add unassigned ranges to the latest configuration as manual annotations.
    func apply(_ selections: [Int: Selection], suggestions: [Int: [SpeechRoleAIAnalyzer.Candidate]],
               chapter currentChapter: Chapter, text: String, to configuration: inout SpeechRoleConfiguration,
               voices: @autoclosure () -> [SpeechCastingVoice]) -> Applied {
        let selected = selections.filter { $0.value != .skip }
        guard !selected.isEmpty, chapter == currentChapter, digest == SpeechRoleConfiguration.chapterDigest(text) else {
            return Applied(count: 0, skipped: selected.count)
        }
        let unresolved = Set(Self.unresolvedRanges(in: text, chapter: chapter, digest: digest, configuration: configuration))
        let roleIDs = Set(configuration.roles.map(\.id))
        let currentRoleIndices = configuration.speakerRoleIndices
        let ns = text as NSString
        var newSpeakers: [SpeechDialogue] = []
        var voicesForNewSpeakers: [(name: String, voice: String)] = []
        var count = 0
        for dialogue in dialogues {
            guard let choice = selected[dialogue.id], unresolved.contains(dialogue.range),
                  ns.substring(with: dialogue.range) == dialogue.text else { continue }
            let roleID: UUID
            switch choice {
            case .skip:
                continue
            case .narrator:
                roleID = configuration.narrator.id
            case .role(let id):
                guard roleIDs.contains(id) else { continue }
                roleID = id
                if let candidate = suggestions[dialogue.id]?.first(where: { role(named: $0.speaker)?.id == id }),
                   let voice = candidate.voice {
                    configuration.confirmOfficialVoice(voice, for: id)
                }
            case .suggestedName(let name):
                let key = SpeechRoleConfiguration.speakerNameKey(name)
                guard let candidate = suggestions[dialogue.id]?.first(where: { $0.speaker == key }),
                      SpeechRoleConfiguration.isExplicitSpeakerName(key) else { continue }
                if let index = currentRoleIndices[key] {
                    roleID = configuration.roles[index].id
                    if let voice = candidate.voice { configuration.confirmOfficialVoice(voice, for: roleID) }
                } else {
                    // A reference to a role that disappeared during review cannot recreate it.
                    guard role(named: key) == nil else { continue }
                    var new = dialogue
                    new.speaker = key
                    if candidate.confidence >= 0.8 {
                        new.traits = SpeechRoleTraits(gender: candidate.gender, age: candidate.age)
                    }
                    newSpeakers.append(new)
                    if let voice = candidate.voice { voicesForNewSpeakers.append((key, voice)) }
                    count += 1
                    continue
                }
            }
            configuration.annotations.append(SpeechRoleAnnotation(sourceID: chapter.sourceID, chapterID: chapter.chapterID,
                chapterDigest: digest, location: dialogue.range.location, length: dialogue.range.length,
                text: dialogue.text, roleID: roleID))
            count += 1
        }
        if !newSpeakers.isEmpty {
            configuration.appendAttributedDialogues(newSpeakers, origin: nil, text: text, sourceID: chapter.sourceID,
                chapterID: chapter.chapterID, digest: digest, voices: voices())
            let speakers = configuration.speakerRoleIndices
            for (name, voice) in voicesForNewSpeakers {
                if let index = speakers[name] {
                    configuration.confirmOfficialVoice(voice, for: configuration.roles[index].id)
                }
            }
        }
        return Applied(count: count, skipped: selected.count - count)
    }

    private static func unresolvedRanges(in text: String, chapter: Chapter, digest: String,
                                         configuration: SpeechRoleConfiguration) -> [NSRange] {
        let ns = text as NSString
        let assigned = configuration.assignedRanges(sourceID: chapter.sourceID, chapterID: chapter.chapterID,
                                                    digest: digest, length: ns.length)
        let boundaryCharacters = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return SpeechRoleAnalyzer.dialogues(in: text, knownNames: configuration.knownSpeakerNames)
            .filter { $0.speaker == nil }
            .flatMap { SpeechRoleConfiguration.uncoveredRanges(in: $0.range, assigned: assigned) }
            .filter {
                ns.rangeOfComposedCharacterSequences(for: $0) == $0
                    && !ns.substring(with: $0).trimmingCharacters(in: boundaryCharacters).isEmpty
            }
    }
}
