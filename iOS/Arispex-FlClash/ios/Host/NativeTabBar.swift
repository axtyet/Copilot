import Flutter
import UIKit

/// Makes the system tab bar lib/widgets/app_navigation_dock.dart embeds.
final class NativeTabBarFactory: NSObject, FlutterPlatformViewFactory {
    static let viewType = "com.follow.clash/tab_bar"
    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) { self.messenger = messenger }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        let channel = FlutterMethodChannel(name: "\(Self.viewType)_\(viewId)", binaryMessenger: messenger)
        return NativeTabBar(frame: frame, channel: channel, state: args as? [String: Any] ?? [:])
    }
}

/// Shows only the bar of a tab bar controller laid out for the whole window: the system places a
/// controller's bar, on iPhone Duo beside the content, where it leaves a bare UITabBar at the foot.
private final class TabBarStrip: UIView {
    let tabs = UITabBarController()
    var onLeft = false { didSet { setNeedsLayout() } }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil, tabs.parent != nil else { return }
        tabs.willMove(toParent: nil)
        tabs.view.removeFromSuperview()
        tabs.removeFromParent()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let responders = sequence(first: self as UIResponder, next: \.next)
        guard window != nil, tabs.parent == nil,
            let parent = responders.lazy.compactMap({ $0 as? UIViewController }).first
        else { return }
        parent.addChild(tabs)
        tabs.view.backgroundColor = .clear
        addSubview(tabs.view)
        tabs.didMove(toParent: parent)
    }

    /// Set out from this strip's own edges, as the strip may be sliding in while it is laid out.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = window?.bounds.size, tabs.parent != nil else { return }
        tabs.view.frame = CGRect(
            x: onLeft ? 0 : bounds.width - size.width, y: bounds.height - size.height,
            width: size.width, height: size.height)
    }
}

private final class NativeTabBar: NSObject, FlutterPlatformView, UITabBarControllerDelegate {
    private let strip: TabBarStrip
    private let channel: FlutterMethodChannel
    private var tabs: UITabBarController { strip.tabs }

    init(frame: CGRect, channel: FlutterMethodChannel, state: [String: Any]) {
        strip = TabBarStrip(frame: frame)
        self.channel = channel
        super.init()
        tabs.delegate = self
        apply(state)
        channel.setMethodCallHandler { [weak self] call, result in
            guard call.method == "update", let state = call.arguments as? [String: Any] else {
                return result(FlutterMethodNotImplemented)
            }
            self?.apply(state)
            result(nil)
        }
    }

    deinit { channel.setMethodCallHandler(nil) }

    func view() -> UIView { strip }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        channel.invokeMethod("select", arguments: tabBarController.selectedIndex)
    }

    /// Takes only what changed: `items` is absent while the destinations stay the same.
    private func apply(_ state: [String: Any]) {
        if let items = state["items"] as? [[String: Any]] {
            let scale = state["scale"] as? Double ?? 1
            tabs.setViewControllers(items.map { Self.page($0, scale: scale) }, animated: false)
        }
        if let onLeft = state["onLeft"] as? Bool { strip.onLeft = onLeft }
        if let dark = state["dark"] as? Bool { tabs.overrideUserInterfaceStyle = dark ? .dark : .light }
        if let rtl = state["rtl"] as? Bool {
            tabs.tabBar.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
        }
        if let tint = state["tint"] as? Int {
            tabs.view.tintColor = UIColor(
                red: CGFloat(tint >> 16 & 0xFF) / 255, green: CGFloat(tint >> 8 & 0xFF) / 255,
                blue: CGFloat(tint & 0xFF) / 255, alpha: 1)
        }
        if let selected = state["selected"] as? Int, tabs.selectedIndex != selected,
            tabs.viewControllers?.indices.contains(selected) == true {
            tabs.selectedIndex = selected
        }
    }

    private static func page(_ item: [String: Any], scale: Double) -> UIViewController {
        func image(_ key: String) -> UIImage? {
            (item[key] as? FlutterStandardTypedData)
                .flatMap { UIImage(data: $0.data, scale: scale) }?
                .withRenderingMode(.alwaysTemplate)
        }
        let page = UIViewController()
        page.view.backgroundColor = .clear
        page.tabBarItem = UITabBarItem(
            title: item["title"] as? String, image: image("icon"), selectedImage: image("selectedIcon"))
        return page
    }
}
