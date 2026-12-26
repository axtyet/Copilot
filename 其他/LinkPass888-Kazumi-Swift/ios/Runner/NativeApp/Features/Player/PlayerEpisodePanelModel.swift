import Foundation

@Observable
final class PlayerEpisodePanelModel {
    var detailTab: PlayerDetailTab = .episodes
    var episodeGridPage = 0
    var isChoosingDownloads = false
    var downloadSelection: Set<Int> = []
    var showsEpisodesPanel = false
}
