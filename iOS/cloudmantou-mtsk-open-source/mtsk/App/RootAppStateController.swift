import SwiftUI

@MainActor
final class RootAppStateController: ObservableObject {
    @Published var toastMessage: String?

    private var toastTask: Task<Void, Never>?

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                guard self?.toastMessage == message else { return }
                self?.toastMessage = nil
            }
        }
    }

    func handleSourceMutationNotification(
        _ notification: Notification,
        action: RootSourceMutationAction,
        container: DependencyContainer,
        sourceLibraryViewModel: SourceLibraryViewModel,
        discoverViewModel: DiscoverViewModel
    ) {
        guard let key = notification.userInfo?["sourceKey"] as? String else { return }
        let name = notification.userInfo?["sourceName"] as? String ?? ""
        let displayName = name.isEmpty ? key : name

        Task {
            do {
                let id = try await container.sourceRepository.sourceIDForLegadoAction(key)
                switch action {
                case .disable:
                    try await container.sourceRepository.disableSourceByID(id)
                case .delete:
                    try await container.sourceRepository.deleteSourceByID(id)
                }
                showToast(action.successMessage(sourceName: displayName))
                if sourceLibraryViewModel.isLoaded {
                    // RootView refreshes an already-opened discovery catalog on publication.
                    await sourceLibraryViewModel.loadSources()
                } else if discoverViewModel.hasLoadedSourceCatalog {
                    await discoverViewModel.refreshSourceCatalog()
                }
            } catch {
                showToast(action.failureMessage(error.localizedDescription))
            }
        }
    }
}

enum RootSourceMutationAction {
    case disable
    case delete

    func successMessage(sourceName: String) -> String {
        switch self {
        case .disable:
            String(localized: "已禁用书源：\(sourceName)")
        case .delete:
            String(localized: "已删除书源：\(sourceName)")
        }
    }

    func failureMessage(_ reason: String) -> String {
        switch self {
        case .disable:
            String(localized: "禁用书源失败：\(reason)")
        case .delete:
            String(localized: "删除书源失败：\(reason)")
        }
    }
}
