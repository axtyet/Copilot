import Foundation

/// Distinguishes the defaults of a new installation from the legacy defaults retained by an update.
/// The profile is recorded once and never changes when the user edits a setting later.
enum AppInstallDefaultProfile: String, Equatable, Sendable {
    case legacy
    case current
}

/// Default preferences for a fresh installation. Runtime fallbacks stay unchanged so an upgraded
/// installation that never stored a key keeps its previous effective behavior.
enum AppInstallDefaults {
    static let profileKey = "app.installDefaults.profile.v1"

    static let currentValues: [String: ConfigTransferValue] = [
        "bs_tapCoverOpensDetail": .bool(true),
        "tr_autoHomeIndicator": .bool(true),
        ReaderStatusBarVisibility.defaultsKey: .int(ReaderStatusBarVisibility.menu.rawValue),
        ReaderSwipeDirection.up.storageKey: .string(ReaderSwipeGestureAction.exitReader.rawValue),
        ReaderSwipeDirection.down.storageKey: .string(ReaderSwipeGestureAction.toggleBookmark.rawValue),
        "tr_showFProgress": .bool(true),
        "cr_showFProgress": .bool(true)
    ]

    static func profile(in defaults: UserDefaults) -> AppInstallDefaultProfile? {
        defaults.string(forKey: profileKey).flatMap(AppInstallDefaultProfile.init(rawValue:))
    }

    /// Run before the database is opened or any preference store is created.
    /// - Parameter legacyInstallExists: a database left by a previous installation.
    @discardableResult
    static func applyIfNeeded(
        defaults: UserDefaults = .standard,
        legacyInstallExists: Bool
    ) -> AppInstallDefaultProfile {
        if let existing = profile(in: defaults) { return existing }
        let profile: AppInstallDefaultProfile = legacyInstallExists ? .legacy : .current
        if profile == .current {
            for (key, value) in currentValues where defaults.object(forKey: key) == nil {
                value.write(to: defaults, forKey: key)
            }
            defaults.synchronize()
        }
        defaults.set(profile.rawValue, forKey: profileKey)
        defaults.synchronize()
        return profile
    }
}
