@MainActor
func persistWatchProgress(
    library: LibraryStore,
    privateMode: Bool,
    controller: PlayerController,
    position: Double,
    duration: Double
) {
    guard !privateMode else { return }
    guard position.isFinite, duration.isFinite, duration > 0, position >= 1 else { return }
    let progress = min(position, duration)
    let pluginName = controller.effectivePluginName
    let entry = library.entry(for: controller.bangumiID)
    let storedName = [
        controller.source?.itemName,
        library.record(for: controller.bangumiID, pluginName: pluginName)?.bangumiName,
        entry?.displayName,
    ].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    let storedImage = entry?.imageURL ?? ""
    library.recordWatch(
        bangumiID: controller.bangumiID,
        bangumiName: storedName,
        imageURL: storedImage,
        pluginName: pluginName,
        episodeNumber: controller.currentEpisode,
        episodeTitle: "",
        road: controller.selectedRoad,
        position: progress,
        duration: duration.isFinite && duration > 0 ? duration : 0
    )

    guard storedName.isEmpty || storedImage.isEmpty else { return }
    let bangumiID = controller.bangumiID
    Task { @MainActor in
        guard let item = await BangumiAPI.info(id: bangumiID) else { return }
        library.backfillHistoryMeta(
            bangumiID: bangumiID,
            name: item.displayName,
            imageURL: item.largeImage
        )
    }
}
