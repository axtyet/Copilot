import SwiftUI

extension View {
    /// Search that stays out of the way: a magnifying glass in the
    /// navigation bar opens the search field, which closes again when it is
    /// cancelled and empty. Searching is rare, so it takes no row of its own.
    func quietSearch(text: Binding<String>, prompt: String) -> some View {
        modifier(QuietSearch(text: text, prompt: prompt))
    }

    /// The same search field, opened by the page's own control (a row of its
    /// menu) instead of a button here.
    func quietSearch(text: Binding<String>, isOpen: Binding<Bool>, prompt: String) -> some View {
        modifier(SearchField(text: text, open: isOpen, prompt: prompt))
    }
}

private struct QuietSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    @State private var open = false

    func body(content: Content) -> some View {
        content.modifier(SearchField(text: $text, open: $open, prompt: prompt))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    open = true
                } label: {
                    Label(prompt, systemImage: "magnifyingglass")
                }
                .accessibilityLabel(Text(Words.ui("phone.search")))
            }
        }
    }
}

private struct SearchField: ViewModifier {
    @Binding var text: String
    @Binding var open: Bool
    let prompt: String

    func body(content: Content) -> some View {
        if open || !text.isEmpty {
            content.searchable(text: $text, isPresented: $open, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else {
            content
        }
    }
}
