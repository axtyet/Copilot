import SwiftUI

struct KazumiRootView: View {
    let environment: AppEnvironment
    var storageFailure: AppEnvironment.StartupFailure?

    var body: some View {
        AppRoot(failure: storageFailure)
            .environment(environment)
            .environment(environment.settings)
            .environment(environment.downloadDirectory)
            .environment(environment.library)
            .environment(environment.router)
            .environment(environment.plugins)
            .environment(environment.updates)
            .preferredColorScheme(environment.settings.themeMode.preferredColorScheme)
            .kazumiWindowStyle(environment.settings.themeMode)
    }
}
