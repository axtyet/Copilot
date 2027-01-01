import Foundation

/// An outbound mode a shortcut chose, kept until the tunnel (`services/tunnel/src/fork.rs`) and
/// the app have each taken it: either may not be running.
enum ModeWish: String, CaseIterable {
  case tunnel, app

  static func leave(_ mode: String) throws {
    for taker in allCases {
      guard let file = taker.file else {
        throw CocoaError(.fileNoSuchFile)
      }
      try Data(mode.utf8).write(to: file, options: .atomic)
    }
  }

  func take() -> String? {
    guard let file, let data = try? Data(contentsOf: file) else {
      return nil
    }
    try? FileManager.default.removeItem(at: file)
    return String(decoding: data, as: UTF8.self)
  }

  func drop(unless mode: String?) {
    if let mode, let file, (try? Data(contentsOf: file)) == Data(mode.utf8) {
      return
    }
    _ = take()
  }

  private var file: URL? {
    TunnelGroup.directory?.appendingPathComponent("mode-\(rawValue)")
  }
}
