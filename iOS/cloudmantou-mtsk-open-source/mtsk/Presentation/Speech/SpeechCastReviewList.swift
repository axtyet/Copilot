import SwiftUI

struct SpeechCastReviewList: View {
    @Binding var draft: SpeechBookCastDraft

    var body: some View {
        List(draft.lines) { row in
            NavigationLink {
                choices(for: row.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.chapterTitle).font(.caption).foregroundStyle(.secondary)
                    Text(row.dialogue.text).lineLimit(2)
                    Text(name(for: row.selected)).font(.subheadline).foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("listening.review.line.\(row.id)")
        }.navigationTitle("待确认对白")
    }

    private func name(for id: UUID?) -> String {
        if id == draft.configuration.narrator.id { return String(localized: "旁白") }
        return draft.configuration.roles.first { $0.id == id }?.name ?? String(localized: "暂不分配")
    }

    private func choices(for index: Int) -> some View {
        let row = draft.lines[index]
        let book = draft.configuration
        let lookup = book.speakerRoleIndices
        var seen = Set<UUID>()
        let candidates = row.candidates.compactMap { candidate -> SpeechRole? in
            guard let i = lookup[candidate.speaker], seen.insert(book.roles[i].id).inserted else { return nil }
            return book.roles[i]
        }
        return List {
            Section(row.chapterTitle) { Text(row.dialogue.text); Text(row.context).font(.footnote).foregroundStyle(.secondary) }
            Section("AI 候选角色") {
                ForEach(candidates) { role in choice(role.name, id: role.id, row: row) }
                choice("暂不分配", id: nil, row: row)
                choice("设为旁白", id: book.narrator.id, row: row)
            }
            Section("本书其他角色") {
                ForEach(book.roles.filter { !seen.contains($0.id) }) { role in choice(role.name, id: role.id, row: row) }
            }
        }.navigationTitle("改这句的说话人")
    }

    private func choice(_ title: String, id: UUID?, row: SpeechBookCastDraft.Line) -> some View {
        Button {
            draft.choose(id, for: row.id)
        } label: {
            HStack { Text(title); Spacer(); if row.selected == id { Image(systemName: "checkmark") } }
        }
        .accessibilityAddTraits(row.selected == id ? .isSelected : [])
        .accessibilityIdentifier("listening.review.choice.\(title)")
    }
}
