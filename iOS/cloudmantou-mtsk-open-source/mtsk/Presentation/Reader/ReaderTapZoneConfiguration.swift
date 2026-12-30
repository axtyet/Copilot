import SwiftUI

struct ReaderTapZoneConfiguration: Equatable {
    enum Action: Int, CaseIterable, Identifiable {
        case none = 0, menu = 1, previous = 2, next = 3
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .none: return "无操作"
            case .menu: return "菜单"
            case .previous: return "上一页"
            case .next: return "下一页"
            }
        }
    }
    static let key = "reader.tapZones"
    static let standard = "2,2,3,2,1,3,3,3,3"
    private static let standardActions: [Action] = [
        .previous, .previous, .next,
        .previous, .menu, .next,
        .next, .next, .next
    ]
    let actions: [Action]

    static func parseValidActions(rawValue: String) -> [Action]? {
        let components = rawValue.split(separator: ",", omittingEmptySubsequences: false)
        guard components.count == 9 else { return nil }
        let values = components.compactMap { token -> Action? in
            guard let raw = Int(token),
                  let action = Action(rawValue: raw),
                  String(action.rawValue) == String(token) else {
                return nil
            }
            return action
        }
        guard values.count == 9, values.contains(.menu) else { return nil }
        return values
    }

    static func isValidRawValue(_ rawValue: String) -> Bool {
        parseValidActions(rawValue: rawValue) != nil
    }

    init(rawValue: String) {
        actions = Self.parseValidActions(rawValue: rawValue) ?? Self.standardActions
    }
    var rawValue: String { actions.map { String($0.rawValue) }.joined(separator: ",") }
    func setting(_ action: Action, at index: Int) -> Self? {
        guard actions.indices.contains(index) else { return nil }
        var values = actions; values[index] = action
        guard values.contains(.menu) else { return nil }
        return Self(rawValue: values.map { String($0.rawValue) }.joined(separator: ","))
    }
    func action(at point: CGPoint, size: CGSize) -> Action {
        guard point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return .none }
        let col = min(max(Int(min(max(point.x / size.width, 0), 1) * 3), 0), 2)
        let row = min(max(Int(min(max(point.y / size.height, 0), 1) * 3), 0), 2)
        return actions[row * 3 + col]
    }
}

struct ReaderTapZoneEditor: View {
    @Environment(\.dismiss) private var dismiss
    var onBackToInteraction: (() -> Void)? = nil
    @AppStorage(ReaderTapZoneConfiguration.key) private var stored = ReaderTapZoneConfiguration.standard
    @State private var showsMenuWarning = false
    private var configuration: ReaderTapZoneConfiguration { .init(rawValue: stored) }
    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 20) {
                Text("点击区域选择功能，至少保留一个菜单区域。设置只影响点按，滑动翻页保持原方式。")
                    .font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(0..<9) { index in
                        Menu {
                            ForEach(ReaderTapZoneConfiguration.Action.allCases) { action in
                                Button(action.title) {
                                    guard let updated = configuration.setting(action, at: index) else {
                                        showsMenuWarning = true; return
                                    }
                                    stored = updated.rawValue
                                }
                            }
                        } label: {
                            Text(configuration.actions[index].title)
                                .frame(maxWidth: .infinity, minHeight: 90)
                                .background(configuration.actions[index] == .menu ? Color.orange.opacity(0.25) : AppPalette.interactiveAccent.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("第\(index / 3 + 1)行第\(index % 3 + 1)列，\(configuration.actions[index].title)")
                        .accessibilityIdentifier("reader.tapZone.\(index)")
                    }
                }
                Button("恢复默认") { stored = ReaderTapZoneConfiguration.standard }
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appCanvasBackgroundCompat(InkPaper.groupedCanvas)
            .appThemeTint()
            .navigationTitle("翻页区域")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if let onBackToInteraction {
                        Button {
                            dismiss()
                            onBackToInteraction()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.backward")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("手势")
                            }
                        }
                        .accessibilityIdentifier("reader.tapZone.backToInteraction")
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .alert("请保留一个菜单区域", isPresented: $showsMenuWarning) { Button("知道了", role: .cancel) {} }
        }
    }
}
