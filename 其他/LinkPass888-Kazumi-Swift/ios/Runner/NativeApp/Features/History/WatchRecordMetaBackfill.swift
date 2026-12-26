import Foundation

@MainActor
enum WatchRecordMetaBackfill {
    private static var inFlight: Set<Int> = []

    static func fill(_ records: [WatchRecord], in library: LibraryStore) {
        for record in records {
            let missingName = record.bangumiName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let missingImage = record.imageURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard missingName || missingImage else { continue }
            guard inFlight.insert(record.bangumiID).inserted else { continue }

            Task { @MainActor in
                defer { inFlight.remove(record.bangumiID) }
                guard let item = await BangumiAPI.info(id: record.bangumiID) else { return }
                library.backfillHistoryMeta(
                    bangumiID: record.bangumiID,
                    name: item.displayName,
                    imageURL: item.largeImage
                )
            }
        }
    }
}
