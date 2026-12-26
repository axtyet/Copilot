import SwiftUI
import UIKit

struct SystemMenuButton: UIViewRepresentable {
    typealias Selection = SelectionMenuModel

    struct Item {
        var title: String
        var symbol: String
        var symbolImage: UIImage? = nil
        var symbolPointSize: CGFloat? = nil
        var isDestructive: Bool = false
        var subtitle: String? = nil
        var isChecked: Bool = false
        var submenu: [Item]? = nil
        var selection: Selection? = nil
        var action: () -> Void
    }

    var items: [Item] = []
    var selection: Selection? = nil
    var title: String?
    var symbol: String
    var accessibilityLabel: String
    var tint: Color = .white
    var showsChevron: Bool = false
    var chevronPointSize: CGFloat = 12
    var menuTint: Color = .primary
    var symbolSize: CGFloat = 18
    var symbolWeight: Font.Weight = .medium
    var symbolOptical: PlayerIconOptical = .standard
    var hierarchicalSymbol: Bool = false
    var hitSize: CGFloat = 40
    var minimumHeight: CGFloat = 0
    var customFont: UIFont? = nil
    var capsuleBackgroundColor: UIColor? = nil
    var customContentInsets: NSDirectionalEdgeInsets? = nil
    var onOpen: () -> Void = {}
    var capsule: Bool = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(
            title == nil ? .required : .defaultLow,
            for: .horizontal
        )
        button.addAction(
            UIAction { [weak coordinator = context.coordinator] _ in
                MainActor.assumeIsolated {
                    coordinator?.onOpen()
                }
            },
            for: .menuActionTriggered
        )
        apply(to: button, context: context)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        apply(to: button, context: context)
        button.setNeedsLayout()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UIButton,
        context: Context
    ) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        let minimumW: CGFloat = title == nil ? hitSize : 0
        let minimumH: CGFloat = title == nil ? hitSize : minimumHeight
        guard intrinsic.width > 0 || minimumW > 0,
              intrinsic.height > 0 || minimumH > 0
        else { return nil }

        var width = max(minimumW, intrinsic.width)
        var height = max(minimumH, intrinsic.height)
        if let proposed = proposal.width, proposed.isFinite, proposed > 0 {
            width = min(width, proposed)
        }
        if let proposed = proposal.height, proposed.isFinite, proposed > 0 {
            height = min(height, proposed)
        }
        return CGSize(width: width, height: height)
    }

    private var resolvedItems: [Item] {
        let roots: [Item]
        if let selection {
            roots = selection.options.map { option in
                Item(title: option.title, symbol: "", isChecked: option.isSelected) {
                    option.action()
                }
            }
        } else {
            roots = items
        }
        return roots.map(Self.resolve)
    }

    private static func resolve(_ item: Item) -> Item {
        var result = item
        if let selection = item.selection {
            result.submenu = selection.options.map { option in
                Item(title: option.title, symbol: "", isChecked: option.isSelected) {
                    option.action()
                }
            }
            result.selection = nil
        } else if let submenu = item.submenu {
            result.submenu = submenu.map(resolve)
        }
        return result
    }

    private func apply(to button: UIButton, context: Context) {
        let coordinator = context.coordinator
        let resolvedItems = resolvedItems
        coordinator.items = resolvedItems
        coordinator.flat = Coordinator.flatten(resolvedItems)
        coordinator.onOpen = onOpen

        let tintColor = Self.uiColor(tint)
        let effectiveSymbolSize = symbolSize - (symbolOptical.shrinksOneStep ? 0.9 : 0)
        let appearanceSignature = [
            title ?? "",
            symbol,
            String(describing: effectiveSymbolSize),
            String(describing: symbolWeight),
            String(describing: symbolOptical),
            String(hierarchicalSymbol),
            String(showsChevron),
            String(describing: chevronPointSize),
            String(capsule),
            String(describing: tintColor),
            String(describing: customFont),
            String(describing: capsuleBackgroundColor),
            String(describing: customContentInsets),
        ].joined(separator: "|")

        if appearanceSignature != coordinator.appearanceSignature {
            coordinator.appearanceSignature = appearanceSignature
            if let title {
                var configuration = UIButton.Configuration.plain()
                configuration.title = title
                configuration.baseForegroundColor = tintColor
                configuration.titleLineBreakMode = .byTruncatingTail
                if let customContentInsets {
                    configuration.contentInsets = customContentInsets
                } else {
                    configuration.contentInsets = capsule
                        ? NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
                        : .zero
                }
                if showsChevron {
                    configuration.image = UIImage(
                        systemName: "chevron.down",
                        withConfiguration: UIImage.SymbolConfiguration(pointSize: chevronPointSize, weight: .semibold)
                    )
                    configuration.imagePlacement = .trailing
                    configuration.imagePadding = 5
                }
                if capsule {
                    configuration.background.backgroundColor = capsuleBackgroundColor ?? .secondarySystemBackground
                    configuration.cornerStyle = .capsule
                }
                let fontOverride = customFont
                configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var outgoing = incoming
                    outgoing.font = fontOverride ?? .preferredFont(forTextStyle: .subheadline)
                    return outgoing
                }
                button.configuration = configuration
            } else {
                button.configuration = nil
                button.setTitle(nil, for: .normal)
                var symbolConfig = UIImage.SymbolConfiguration(
                    pointSize: effectiveSymbolSize,
                    weight: Self.uiWeight(symbolWeight),
                    scale: .medium
                )
                if hierarchicalSymbol {
                    symbolConfig = symbolConfig.applying(
                        UIImage.SymbolConfiguration(hierarchicalColor: tintColor)
                    )
                }
                button.setImage(
                    UIImage(
                        systemName: symbol,
                        withConfiguration: symbolConfig
                    ),
                    for: .normal
                )
            }
        }

        button.tintColor = tintColor
        button.accessibilityLabel = accessibilityLabel
        button.contentHorizontalAlignment = .center
        button.contentVerticalAlignment = .center

        let signature = Self.signature(resolvedItems)
        guard signature != coordinator.menuSignature else { return }
        coordinator.menuSignature = signature
        button.menu = UIMenu(children: coordinator.makeElements(resolvedItems))
    }

    private static func signature(_ items: [Item]) -> String {
        items.map { item in
            [
                item.title,
                item.symbol,
                item.symbolImage == nil ? "" : "image",
                String(item.isDestructive),
                item.subtitle ?? "",
                String(item.isChecked),
                item.submenu.map(signature) ?? "",
            ].joined(separator: "|")
        }.joined(separator: "#")
    }

    private static func menuImage(_ item: Item) -> UIImage? {
        if let image = item.symbolImage { return image }
        guard !item.symbol.isEmpty else { return nil }
        return UIImage(
            systemName: item.symbol,
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: item.symbolPointSize ?? 18,
                weight: .medium
            )
        )
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIImage.SymbolWeight {
        switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }

    private static func uiColor(_ color: Color) -> UIColor {
        switch color {
        case .primary: .label
        case .secondary: .secondaryLabel
        case .white: .white
        case .black: .black
        default: UIColor(color)
        }
    }

    @MainActor
    final class Coordinator {
        var items: [Item] = []
        var flat: [Item] = []
        var onOpen: () -> Void = {}
        var appearanceSignature = ""
        var menuSignature = ""

        static func flatten(_ items: [Item]) -> [Item] {
            items.flatMap { item in
                if let submenu = item.submenu { return flatten(submenu) }
                return [item]
            }
        }

        func makeElements(_ items: [Item]) -> [UIMenuElement] {
            var leafIndex = 0
            func elements(_ list: [Item]) -> [UIMenuElement] {
                list.map { item in
                    if let submenu = item.submenu {
                        return UIMenu(
                            title: item.title,
                            subtitle: item.subtitle ?? "",
                            image: SystemMenuButton.menuImage(item),
                            children: elements(submenu)
                        )
                    }
                    let index = leafIndex
                    leafIndex += 1
                    let action = UIAction(
                        title: item.title,
                        image: SystemMenuButton.menuImage(item),
                        attributes: item.isDestructive ? .destructive : []
                    ) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.flat[safe: index]?.action()
                        }
                    }
                    action.state = item.isChecked ? .on : .off
                    return action
                }
            }
            return elements(items)
        }
    }
}

struct SwiftSelectionMenuButton: View {
    var selection: SystemMenuButton.Selection
    var title: String
    var accessibilityLabel: String
    var tint: Color = .accentColor
    var showsChevron = true
    var capsule = true

    var body: some View {
        Menu {
            ForEach(Array(selection.options.enumerated()), id: \.offset) { _, option in
                Button {
                    option.action()
                } label: {
                    if option.isSelected {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
                if showsChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, capsule ? 12 : 0)
            .frame(height: capsule ? 32 : nil)
            .background {
                if capsule {
                    Capsule(style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                }
            }
            .frame(height: capsule ? 44 : nil)
            .contentShape(Rectangle())
        }
        .tint(tint)
        .accessibilityLabel(accessibilityLabel)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
