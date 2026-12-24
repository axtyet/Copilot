import Foundation

enum ChineseConversionMode: Int, CaseIterable, Identifiable, Sendable {
    case followGlobal = -1
    case original = 0
    case simplified = 1
    case traditional = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .followGlobal:
            return "跟随全局"
        case .original:
            return "保持原文"
        case .simplified:
            return "强制简体"
        case .traditional:
            return "强制繁体"
        }
    }
}

/// Adapted for Swift from quick-transfer-core 0.2.16 (Apache-2.0).
/// This port parses its UTF-16 dictionary format and applies longest phrase
/// matching to preserve Android source-script conversion behavior.
/// Dictionaries are loaded only when a conversion is requested.
enum ChineseConverter {
    private static let traditionalToSimplifiedMapping = loadMapping(
        resourceName: "quick-transfer-tc-t2s",
        excludedWordsResourceName: "legado-t2s-exclusions"
    )
    private static let simplifiedToTraditionalMapping = loadMapping(
        resourceName: "quick-transfer-tc-s2t",
        excludedWordsResourceName: nil
    )

    static func traditionalToSimplified(_ text: String) -> String {
        traditionalToSimplifiedMapping?.convert(text) ?? text
    }

    static func simplifiedToTraditional(_ text: String) -> String {
        simplifiedToTraditionalMapping?.convert(text) ?? text
    }

    static func convert(_ text: String, mode: Int) -> String {
        guard !text.isEmpty, mode != 0 else { return text }
        switch mode {
        case 1:
            return traditionalToSimplified(text)
        case 2:
            return simplifiedToTraditional(text)
        default:
            return text
        }
    }

    private static func loadMapping(
        resourceName: String,
        excludedWordsResourceName: String?
    ) -> Mapping? {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "txt"),
              let data = try? Data(contentsOf: url),
              let contents = String(data: data, encoding: .utf8) else {
            assertionFailure("Missing or unreadable Chinese conversion resource: \(resourceName).txt")
            return nil
        }

        var mapping = Mapping(contents: contents)
        if let excludedWordsResourceName {
            guard let exclusionsURL = Bundle.main.url(
                forResource: excludedWordsResourceName,
                withExtension: "txt"
            ),
                  let exclusions = try? String(contentsOf: exclusionsURL, encoding: .utf8) else {
                assertionFailure("Missing or unreadable Chinese conversion resource: \(excludedWordsResourceName).txt")
                return nil
            }
            mapping.applyExclusions(exclusions)
        }
        return mapping
    }

    private struct Mapping: Sendable {
        private var characterMap: [UInt16: UInt16] = [:]
        private var phraseMap: [[UInt16]: [UInt16]] = [:]
        private var maximumKeyLength = 2

        init(contents: String) {
            for line in contents.components(separatedBy: .newlines) {
                guard !line.isEmpty, !line.hasPrefix("#"),
                      let separator = line.firstIndex(of: "=") else {
                    continue
                }

                let key = Array(line[..<separator].utf16)
                let value = Array(line[line.index(after: separator)...].utf16)
                add(key: key, value: value)
            }
        }

        mutating func applyExclusions(_ contents: String) {
            for line in contents.components(separatedBy: .newlines)
                where !line.isEmpty && !line.hasPrefix("#") {
                let key = Array(line.utf16)
                if key.count == 1 {
                    characterMap.removeValue(forKey: key[0])
                } else {
                    // Android's BasicDictionary.remove adds a same-to-same
                    // terminal to the phrase trie, overriding that phrase.
                    phraseMap[key] = key
                }
            }
        }

        func convert(_ text: String) -> String {
            let input = Array(text.utf16)
            var output: [UInt16] = []
            output.reserveCapacity(input.count)

            var offset = 0
            while offset < input.count {
                let maximumAvailableLength = min(maximumKeyLength, input.count - offset)
                var matched = false

                if maximumAvailableLength > 0 {
                    for length in stride(from: maximumAvailableLength, through: 1, by: -1) {
                        let key = Array(input[offset..<(offset + length)])
                        guard let value = phraseMap[key] else { continue }
                        output.append(contentsOf: value)
                        offset += length
                        matched = true
                        break
                    }
                }

                if !matched {
                    let unit = input[offset]
                    output.append(characterMap[unit] ?? unit)
                    offset += 1
                }
            }

            return String(decoding: output, as: UTF16.self)
        }

        private mutating func add(key: [UInt16], value: [UInt16]) {
            guard !key.isEmpty else { return }
            if key.count == 1, value.count == 1 {
                characterMap[key[0]] = value[0]
            } else {
                maximumKeyLength = max(maximumKeyLength, key.count)
                phraseMap[key] = value
            }
        }
    }
}
