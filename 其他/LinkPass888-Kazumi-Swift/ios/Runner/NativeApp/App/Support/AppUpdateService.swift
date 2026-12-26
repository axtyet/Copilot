import Foundation
import Observation

@MainActor
@Observable
final class AppUpdateService {
    struct AppUpdateNotice: Identifiable, Sendable {
        let id = UUID()
        let version: String
        let notes: String
    }

    var appUpdate: AppUpdateNotice?
    var pluginUpdateCount = 0

    private var hasChecked = false

    func checkOnLaunch(settings: SettingsStore, plugins: PluginsController) async {
        guard !hasChecked else { return }
        hasChecked = true

        if settings.autoUpdateCheck {
            await checkAppUpdate(settings: settings)
        }
        if settings.checkPluginUpdateOnStartup {
            pluginUpdateCount = await plugins.checkPluginUpdatesOnStartup(enabled: true)
        }
    }

    private func checkAppUpdate(settings: SettingsStore) async {
        do {
            var request = URLRequest(url: KazumiAppInfo.latestReleaseAPIURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 15
            let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
            guard settings.autoUpdateCheck else { return }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return
            }
            let json = try JSONValue.decode(data)
            let tag = json["tag_name"].stringValue ?? ""
            let remote = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard !remote.isEmpty else { return }
            guard remote != settings.skippedAppUpdateVersion else { return }
            guard VersionCompare.needUpdate(local: KazumiAppInfo.version, remote: remote) else {
                return
            }
            let body = json["body"].stringValue ?? ""
            appUpdate = AppUpdateNotice(version: remote, notes: body)
        } catch {
            KazumiLog.app.info("启动检查应用更新失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
