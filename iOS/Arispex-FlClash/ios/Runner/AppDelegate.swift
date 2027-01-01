import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = ScriptNoticeCenter.shared
    return super.application(application, didFinishLaunchingWithOptions: options)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    GeneratedPluginRegistrant.register(with: registry)
    if let registrar = registry.registrar(forPlugin: "\(TunnelPlugin.self)") {
      TunnelPlugin.register(with: registrar)
    }
    if let registrar = registry.registrar(forPlugin: "\(ForkPlugin.self)") {
      ForkPlugin.register(with: registrar)
    }
  }
}
