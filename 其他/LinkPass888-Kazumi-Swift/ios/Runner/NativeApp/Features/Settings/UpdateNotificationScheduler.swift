import Foundation
import UIKit
import UserNotifications

struct ScheduledUpdateNotification: Identifiable, Hashable {
    let id: String
    let bangumiID: Int
    let title: String
    let body: String
    let fireAt: Date
}

@MainActor
final class UpdateNotificationScheduler {
    static let shared = UpdateNotificationScheduler()

    private static let maxLead: TimeInterval = 7 * 24 * 60 * 60
    private static let defaultPeriod: TimeInterval = 7 * 24 * 60 * 60
    private static let idBase = 400_000
    private static let idRange = 100_000
    private static let maxEpisodesPerBangumi = 2
    private static let maxPendingRequests = 60

    private let center = UNUserNotificationCenter.current()
    private var lastOperation: Task<Void, Never>?

    private init() {}

    // MARK: - 权限

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func ensurePermission() async -> PermissionOutcome {
        let before = await authorizationStatus()
        switch before {
        case .authorized, .provisional, .ephemeral:
            return .granted
        case .denied:
            return .needsSettings
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            let after = await authorizationStatus()
            if granted, after == .authorized || after == .provisional {
                return .granted
            }
            return after == .notDetermined ? .asked : .needsSettings
        @unknown default:
            return .needsSettings
        }
    }

    enum PermissionOutcome {
        case granted
        case asked
        case needsSettings
    }

    // MARK: - 排定

    func reschedule(watching entries: [LibraryEntry], now: Date = Date()) async {
        await enqueue { [self] in
            await self.performReschedule(watching: entries, now: now)
        }
    }

    func cancelAll() async {
        await enqueue { [self] in
            await self.removeManagedPendingRequests()
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) async {
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        lastOperation = task
        await task.value
    }

    private struct CandidateMeta: Sendable {
        let fireAt: Date
        let bangumiID: Int
        let displayName: String
        let identifier: String
        let coverURLString: String
    }

    private func performReschedule(watching entries: [LibraryEntry], now: Date) async {
        guard !entries.isEmpty else {
            await removeManagedPendingRequests()
            return
        }
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional || status == .ephemeral else {
            await removeManagedPendingRequests()
            return
        }

        var candidates: [CandidateMeta] = []
        candidates.reserveCapacity(entries.count * Self.maxEpisodesPerBangumi)

        for entry in entries {
            let airing = AniListClient.shared.staleCached(entry.id, now: now)
            if let airing, airing.finished { continue }

            let schedule = BangumiAirTimeService.shared.schedule(for: entry.id)
            if airing == nil,
               entry.totalEpisodes > 0,
               let schedule,
               schedule.period > 0,
               now.timeIntervalSince(schedule.first) >= Double(entry.totalEpisodes) * schedule.period {
                continue
            }

            guard let firstFireAt = firstUpcomingDate(for: entry.id, schedule: schedule, now: now) else {
                continue
            }
            let period = (schedule?.period ?? 0) > 0 ? schedule!.period : Self.defaultPeriod

            let coverURL = !entry.imageURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? entry.imageURL
                : (BangumiSubjectCache.shared.memoryItem(for: entry.id)?.largeImage ?? "")

            var scheduled = 0
            var fireAt = firstFireAt
            while scheduled < Self.maxEpisodesPerBangumi,
                  fireAt.timeIntervalSince(now) > 0,
                  fireAt.timeIntervalSince(now) <= Self.maxLead {
                let identifier = "\(Self.identifier(for: entry.id))-\(scheduled)"
                candidates.append(
                    CandidateMeta(
                        fireAt: fireAt,
                        bangumiID: entry.id,
                        displayName: entry.displayName,
                        identifier: identifier,
                        coverURLString: coverURL
                    )
                )
                scheduled += 1
                fireAt = firstFireAt.addingTimeInterval(Double(scheduled) * period)
            }
        }

        candidates.sort { $0.fireAt < $1.fireAt }
        let selected = Array(candidates.prefix(Self.maxPendingRequests))

        let preparedCoverURLs: [String: URL] = await Self.prepareCoverAttachmentFiles(for: selected)

        var tempURLsToClean = Array(preparedCoverURLs.values)
        defer {
            for tempURL in tempURLsToClean {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        let calendar = Calendar.current
        var requests: [UNNotificationRequest] = []
        requests.reserveCapacity(selected.count)
        for meta in selected {
            let content = UNMutableNotificationContent()
            content.title = String(localized: "番剧更新")
            content.body = String(localized: "「\(String(describing: meta.displayName))」已更新")
            content.sound = .default
            content.userInfo = ["bangumiID": meta.bangumiID, "fireAt": meta.fireAt.timeIntervalSince1970]

            if let tempURL = preparedCoverURLs[meta.identifier],
               let attachment = try? UNNotificationAttachment(
                   identifier: "cover-\(meta.identifier)",
                   url: tempURL,
                   options: nil
               ) {
                content.attachments = [attachment]
            }

            let components = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: meta.fireAt
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            requests.append(
                UNNotificationRequest(
                    identifier: meta.identifier,
                    content: content,
                    trigger: trigger
                )
            )
        }

        await removeManagedPendingRequests()
        for request in requests {
            try? await center.add(request)
        }
        tempURLsToClean = tempURLsToClean.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    private func removeManagedPendingRequests() async {
        let pending = await center.pendingNotificationRequests()
        let ids = pending
            .map(\.identifier)
            .filter(Self.isManagedIdentifier)
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func scheduledNotifications() async -> [ScheduledUpdateNotification] {
        await lastOperation?.value
        let pending = await center.pendingNotificationRequests()
        var result: [ScheduledUpdateNotification] = []
        for request in pending {
            guard Self.isManagedIdentifier(request.identifier) else { continue }
            let bangumiID = request.content.userInfo["bangumiID"] as? Int ?? 0
            let epoch = request.content.userInfo["fireAt"] as? TimeInterval ?? 0
            guard epoch > 0 else { continue }
            result.append(
                ScheduledUpdateNotification(
                    id: request.identifier,
                    bangumiID: bangumiID,
                    title: request.content.title,
                    body: request.content.body,
                    fireAt: Date(timeIntervalSince1970: epoch)
                )
            )
        }
        return result.sorted { $0.fireAt < $1.fireAt }
    }

    // MARK: - 推算

    private func firstUpcomingDate(
        for subjectID: Int,
        schedule: BangumiAirSchedule?,
        now: Date
    ) -> Date? {
        if let epochMs = BangumiAirTimeService.shared.nextUpdateEpoch(for: subjectID, now: now) {
            let candidate = Date(timeIntervalSince1970: Double(epochMs) / 1000)
            if candidate > now { return candidate }
        }
        guard let schedule else { return nil }
        return nextOccurrence(of: schedule, after: now)
    }

    private static func isManagedIdentifier(_ identifier: String) -> Bool {
        guard let prefix = identifier.split(separator: "-").first,
              let value = Int(prefix) else { return false }
        return value >= idBase && value < idBase + idRange
    }

    private func nextOccurrence(of schedule: BangumiAirSchedule, after now: Date) -> Date {
        guard schedule.period > 0 else { return schedule.first }
        if schedule.first > now { return schedule.first }
        let elapsed = now.timeIntervalSince(schedule.first)
        let cycles = (elapsed / schedule.period).rounded(.down) + 1
        return schedule.first.addingTimeInterval(cycles * schedule.period)
    }

    private static func identifier(for bangumiID: Int) -> Int {
        idBase + (abs(bangumiID) % idRange)
    }

    // MARK: - 封面附件

    private enum CachedCover {
        case hit(data: Data, ext: String)
        case miss
    }

    private nonisolated static func prepareCoverAttachmentFiles(
        for candidates: [CandidateMeta]
    ) async -> [String: URL] {
        var encodedCache: [String: CachedCover] = [:]
        var result: [String: URL] = [:]
        let tempDir = FileManager.default.temporaryDirectory

        for candidate in candidates where !candidate.coverURLString.isEmpty {
            let key = candidate.coverURLString
            let entry: CachedCover
            if let cached = encodedCache[key] {
                entry = cached
            } else if let loaded = loadEncodedCoverData(for: key) {
                entry = .hit(data: loaded.data, ext: loaded.ext)
                encodedCache[key] = entry
            } else {
                entry = .miss
                encodedCache[key] = entry
            }
            guard case let .hit(data, ext) = entry else { continue }

            let tempURL = tempDir
                .appendingPathComponent("notif_cover_\(UUID().uuidString)")
                .appendingPathExtension(ext)
            do {
                try data.write(to: tempURL, options: .atomic)
                result[candidate.identifier] = tempURL
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        return result
    }

    private nonisolated static func loadEncodedCoverData(
        for coverURLString: String
    ) -> (data: Data, ext: String)? {
        guard let data = KazumiImageLoader.shared.cachedDiskData(for: coverURLString) else {
            return nil
        }
        let isJPEG = data.count >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF
        let isPNG = data.count >= 4 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47
        if isJPEG {
            return (data, "jpg")
        }
        if isPNG {
            return (data, "png")
        }
        guard let image = UIImage(data: data),
              let converted = image.jpegData(compressionQuality: 0.85) else {
            return nil
        }
        return (converted, "jpg")
    }
}
