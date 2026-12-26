import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    (window?.rootViewController as? BiliSailViewController)?.refreshStatusBar()
  }
}

final class BiliSailViewController: FlutterViewController {
  private var windowChannel: FlutterMethodChannel?
  private var sceneTitle: String?
  private var playbackFullScreen = false
  private var checkPending = false
  private var visibleBarPixels: CGFloat = 0

  override var prefersStatusBarHidden: Bool {
    playbackFullScreen || super.prefersStatusBarHidden
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    let channel = FlutterMethodChannel(name: "bilisail/mobile_window", binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if let self, call.method == "setTitle", let title = call.arguments as? String {
        self.sceneTitle = title
        self.viewIfLoaded?.window?.windowScene?.title = title
        result(nil)
        return
      }
      guard let self, call.method == "setFullScreen", let enabled = call.arguments as? Bool else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.playbackFullScreen = enabled
      if !enabled { self.visibleBarPixels = 0 }
      self.refreshStatusBar()
      result(nil)
    }
    windowChannel = channel
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if let sceneTitle { view.window?.windowScene?.title = sceneTitle }
    if playbackFullScreen { refreshStatusBar() }
  }

  override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
    super.viewWillTransition(to: size, with: coordinator)
    coordinator.animate(alongsideTransition: nil) { [weak self] _ in
      self?.refreshStatusBar()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    scheduleStatusBarCheck()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    scheduleStatusBarCheck()
  }

  fileprivate func refreshStatusBar() {
    setNeedsStatusBarAppearanceUpdate()
    scheduleStatusBarCheck()
  }

  // UIKit may keep the bar visible even when the safe area has no top inset.
  // Read the current scene after layout, never a captured rotation preference.
  private func scheduleStatusBarCheck() {
    guard playbackFullScreen, !checkPending else { return }
    checkPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.checkPending = false
      guard self.playbackFullScreen, let scene = self.viewIfLoaded?.window?.windowScene,
            let bar = scene.statusBarManager else { return }
      let pixels = bar.isStatusBarHidden ? 0 : bar.statusBarFrame.height * scene.screen.scale
      guard pixels != self.visibleBarPixels else { return }
      self.visibleBarPixels = pixels
      self.windowChannel?.invokeMethod("statusBarHeightChanged", arguments: Double(pixels))
      // Retry only on a new visible height. A persistent system overlay must
      // not cause a loop of layout requests.
      if pixels > 0 { self.refreshStatusBar() }
    }
  }
}
