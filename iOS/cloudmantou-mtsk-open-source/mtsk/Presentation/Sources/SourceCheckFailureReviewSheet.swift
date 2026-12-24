import SwiftUI

struct SourceCheckFailureReview: Identifiable {
    struct Item: Identifiable, Equatable {
        let source: SourceSummary
        let result: SourceCheckResult

        var id: String { source.alias }
        var isConfirmedFailure: Bool { SourceCheckAutoDisablePolicy.shouldDisable(result: result) }
    }

    let id = UUID()
    let jobID: String?
    let items: [Item]

    static func eligibleItems(sources: [SourceSummary], results: [String: SourceCheckResult]) -> [Item] {
        sources.compactMap { source in
            guard source.isEnabled,
                  let result = results[source.alias], result.countsAsFailure,
                  let checkedAt = result.checkedAt, source.updatedAt <= checkedAt else { return nil }
            return Item(source: source, result: result)
        }
    }
}

struct SourceCheckFailureReviewSheet: View {
    let review: SourceCheckFailureReview
    let onApply: (Set<String>) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var isApplying = false

    init(review: SourceCheckFailureReview, onApply: @escaping (Set<String>) async -> Void) {
        self.review = review
        self.onApply = onApply
        _selected = State(initialValue: Set(review.items.filter(\.isConfirmedFailure).map(\.id)))
    }

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    Button("仅选择确认失效") {
                        selected = Set(review.items.filter(\.isConfirmedFailure).map(\.id))
                    }
                    Button("选择所有失败（含超时）") { selected = Set(review.items.map(\.id)) }
                }
                ForEach(review.items) { item in
                    Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { value in
                        if value { selected.insert(item.id) } else { selected.remove(item.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.source.name)
                            Text(item.isConfirmedFailure
                                 ? (item.result.failureGroup ?? String(localized: "确认失效"))
                                 : (item.result.failureGroup ?? String(localized: "未确认失效")))
                                .font(.footnote).foregroundStyle(.secondary)
                            ForEach(Array(item.result.stages.enumerated()), id: \.offset) { _, stage in
                                if let elapsed = stage.elapsedMs, elapsed.isFinite, elapsed >= 0 {
                                    Text("\(stage.stage) · \(elapsed / 1000, format: .number.precision(.fractionLength(2))) 秒")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .disabled(isApplying)
            .navigationTitle("确认禁用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isApplying)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("禁用 \(selected.count) 个", role: .destructive) {
                        isApplying = true
                        let targets = selected
                        Task {
                            await onApply(targets)
                            dismiss()
                        }
                    }
                    .disabled(selected.isEmpty || isApplying)
                }
            }
            .interactiveDismissDisabled(isApplying)
        }
    }
}
