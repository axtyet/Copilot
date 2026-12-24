import SwiftUI

/// Compatibility alias forwarding to `AppTopBar` so all navigation headers share one implementation.
struct AppChromeBar<Leading: View, Trailing: View>: View {
    let title: String
    private let leading: Leading
    private let trailing: Trailing

    init(
        title: String,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        AppTopBar(
            title: title,
            leading: { leading },
            trailing: { trailing }
        )
    }
}
