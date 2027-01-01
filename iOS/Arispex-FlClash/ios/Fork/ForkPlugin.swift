import Flutter
import UIKit

/// The native half of `IosFork`.
@MainActor
final class ForkPlugin: NSObject, FlutterPlugin {
  private static weak var channel: FlutterMethodChannel?
  private static let alwaysOnKey = "alwaysOn"

  static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    let channel = FlutterMethodChannel(name: channelName("fork"), binaryMessenger: messenger)
    let plugin = ForkPlugin()
    registrar.addMethodCallDelegate(plugin, channel: channel)
    registrar.register(
      NativeTabBarFactory(messenger: messenger), withId: NativeTabBarFactory.viewType)
    Self.channel = channel
    NotificationCenter.default.addObserver(
      plugin, selector: #selector(left), name: UIScene.didEnterBackgroundNotification, object: nil)
  }

  static func tellMode() {
    BackgroundTime.take()
    channel?.invokeMethod("modeWished", arguments: nil)
  }

  @objc private func left() {
    BackgroundTime.take()
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setStyle":
      WindowStyle.set(call.arguments as? String)
      result(nil)
    case "askNotifications":
      ScriptNoticeCenter.shared.ask { result(nil) }
    case "takeMode":
      result(ModeWish.app.take())
    case "modeChanged":
      ModeWish.tunnel.drop(unless: call.arguments as? String)
      result(nil)
    case "takeAlwaysOn":
      let defaults = UserDefaults.standard
      result(defaults.bool(forKey: Self.alwaysOnKey))
      defaults.removeObject(forKey: Self.alwaysOnKey)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
