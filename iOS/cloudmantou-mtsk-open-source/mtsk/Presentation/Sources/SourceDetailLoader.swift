import SwiftUI

/// 发现页直接显示所选书源。恢复导航时可能只有别名，此时再从仓库加载。
struct SourceDetailLoader: View {
    let alias: String
    let library: SourceLibraryViewModel
    @EnvironmentObject private var container: DependencyContainer
    @State private var model: SourceDetailViewModel?
    @State private var message: String?

    init(alias: String, library: SourceLibraryViewModel, initialSource: StoredSource?) {
        self.alias = alias
        self.library = library
        if let initialSource, initialSource.alias == alias {
            _model = State(initialValue: library.makeSourceDetailViewModel(source: initialSource))
        }
    }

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
            guard model == nil else { return }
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
