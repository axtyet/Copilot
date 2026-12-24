import XCTest

extension XCUIApplication {
    /// UI tests find controls by their Simplified Chinese labels. The app now follows the
    /// system language (en / zh-Hans / zh-Hant), so pin it to zh-Hans regardless of how the
    /// simulator is set up. Arguments a test already passes for these keys win.
    func launchInSimplifiedChinese() {
        if !launchArguments.contains("-AppleLanguages") {
            launchArguments += ["-AppleLanguages", "(zh-Hans)"]
        }
        if !launchArguments.contains("-AppleLocale") {
            launchArguments += ["-AppleLocale", "zh_CN"]
        }
        launch()
    }
}
