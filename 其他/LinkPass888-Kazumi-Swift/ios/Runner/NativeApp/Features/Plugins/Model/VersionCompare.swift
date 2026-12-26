import Foundation

enum VersionCompare {
    static func needUpdate(local: String, remote: String) -> Bool {
        let localParts = local.split(separator: ".", omittingEmptySubsequences: false)
        let remoteParts = remote.split(separator: ".", omittingEmptySubsequences: false)
        let maxLength = max(localParts.count, remoteParts.count)
        for index in 0..<maxLength {
            let localSegment = index < localParts.count ? segment(localParts[index]) : 0
            let remoteSegment = index < remoteParts.count ? segment(remoteParts[index]) : 0
            if remoteSegment > localSegment { return true }
            if remoteSegment < localSegment { return false }
        }
        return false
    }

    private static func segment(_ value: Substring) -> Int {
        Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
}
