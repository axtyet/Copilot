//
//  LocalEPUBTableSheet.swift
//  mtsk
//
//  Scrollable native table viewer for structured EPUB <table> elements.
//

import SwiftUI

struct LocalEPUBTableSheet: View {
    let table: LocalBookPublicationChapter.TableData
    @Environment(\.dismiss) private var dismiss

    private let columnCount: Int
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 142

    init(table: LocalBookPublicationChapter.TableData) {
        self.table = table
        columnCount = max(table.headers.count, table.rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                if let caption = table.caption, !caption.isEmpty {
                    Text(caption)
                        .appFont(size: 14, weight: .semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemBackground))
                    Divider()
                }
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !table.headers.isEmpty {
                            tableRowView(cells: table.headers, isHeader: true, isAlternating: false)
                        }
                        ForEach(table.rows.indices, id: \.self) { index in
                            tableRowView(cells: table.rows[index], isHeader: false, isAlternating: index % 2 == 1)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("表格详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("local.reader.table.close")
                }
            }
        }
    }

    private func tableRowView(cells: [String], isHeader: Bool, isAlternating: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<max(columnCount, 1), id: \.self) { col in
                let text = col < cells.count ? cells[col] : ""
                Text(text)
                    .appFont(size: isHeader ? 14 : 13, weight: isHeader ? .semibold : .regular)
                    .textSelection(.enabled)
                    .frame(width: columnWidth, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .overlay(alignment: .trailing) {
                        if col + 1 < columnCount {
                            Rectangle()
                                .fill(Color(.separator).opacity(0.45))
                                .frame(width: 0.5)
                        }
                    }
            }
        }
        .background(
            isHeader
                ? Color(.tertiarySystemFill)
                : (isAlternating ? Color(.secondarySystemBackground).opacity(0.6) : Color.clear)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator).opacity(0.55))
                .frame(height: isHeader ? 1 : 0.5)
        }
    }
}
