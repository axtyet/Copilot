import SwiftUI

struct ReaderChapterCacheFailuresSheet: View {
    let failures: [ReaderChapterCacheReport.Failure]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatibleNavigationRoot {
            List(failures) { failure in
                VStack(alignment: .leading, spacing: 4) {
                    Text(failure.request.chapter.title)
                    Text(failure.reason).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("未缓存的章节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
