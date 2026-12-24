import SwiftUI

/// Navigation can resolve an alias even before either source list has been opened.
struct SourceDetailLoader: View {
    let alias: String
    let library: SourceLibraryViewModel
    @EnvironmentObject private var container: DependencyContainer
    @State private var model: SourceDetailViewModel?
    @State private var message: String?

    var body: some View {
        Group {
            if let model {
                SourceDetailView(viewModel: model, library: library)
            } else if let message {
                Text(message).foregroundStyle(.secondary).padding()
            } else {
                ProgressView("读取书源")
            }
        }
        .task(id: alias) {
            model = nil
            message = nil
            do {
                guard let source = try await container.sourceRepository.fetchSource(alias: alias) else {
                    message = "未找到对应书源：\(alias)"
                    return
                }
                try Task.checkCancellation()
                model = library.makeSourceDetailViewModel(source: source)
            } catch is CancellationError {
            } catch {
                message = "书源读取失败：\(error.localizedDescription)"
            }
        }
    }
}
