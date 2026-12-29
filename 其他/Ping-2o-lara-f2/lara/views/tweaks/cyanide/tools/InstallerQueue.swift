//
//  InstallerQueue.swift
//  lara
//
//  Sileo-style install/uninstall queue (ported from Cyanide PackageQueue,
//  adapted to lara, AGPL-3.0).
//

import Foundation
import Combine

final class InstallerQueue: ObservableObject {
    static let shared = InstallerQueue()

    @Published var queuedInstalls: [InstallerPackage] = []
    @Published var queuedUninstalls: [InstallerPackage] = []
    @Published var isCommitting = false
    @Published var progressLog: [String] = []
    @Published var showProgress = false
    @Published var lastResult: String?

    private init() {}

    var pendingCount: Int { queuedInstalls.count + queuedUninstalls.count }

    func intent(for package: InstallerPackage) -> InstallerQueueIntent {
        if package.kind == .directTool { return .none }
        if queuedInstalls.contains(where: { $0.id == package.id }) { return .install }
        if queuedUninstalls.contains(where: { $0.id == package.id }) { return .uninstall }
        return .none
    }

    func canQueue(_ package: InstallerPackage) -> Bool {
        if package.kind == .directTool { return false }
        if package.isInstalled { return true }
        return !package.isInstallDisabled
    }

    func toggle(_ package: InstallerPackage) {
        if package.kind == .directTool { return }
        if let idx = queuedInstalls.firstIndex(where: { $0.id == package.id }) {
            queuedInstalls.remove(at: idx)
            return
        }
        if let idx = queuedUninstalls.firstIndex(where: { $0.id == package.id }) {
            queuedUninstalls.remove(at: idx)
            return
        }
        if package.isInstalled {
            queuedUninstalls.append(package)
        } else if !package.isInstallDisabled {
            queuedInstalls.append(package)
        }
    }

    func remove(_ package: InstallerPackage) {
        queuedInstalls.removeAll { $0.id == package.id }
        queuedUninstalls.removeAll { $0.id == package.id }
    }

    func clear() {
        queuedInstalls.removeAll()
        queuedUninstalls.removeAll()
    }

    private func appendLog(_ line: String) {
        DispatchQueue.main.async {
            self.progressLog.append(line)
            cyLog(line)
        }
    }

    func commit() {
        guard !isCommitting else { return }
        guard pendingCount > 0 else {
            lastResult = "Nothing queued."
            return
        }
        let installs = queuedInstalls
        let uninstalls = queuedUninstalls
        isCommitting = true
        showProgress = true
        progressLog = ["Applying \(installs.count) install(s), \(uninstalls.count) uninstall(s)..."]
        lastResult = nil

        DispatchQueue.global(qos: .userInitiated).async {
            var failures = 0
            for pkg in uninstalls {
                if !self.apply(pkg, install: false) { failures += 1 }
            }
            for pkg in installs {
                if !self.apply(pkg, install: true) { failures += 1 }
            }
            DispatchQueue.main.async {
                self.isCommitting = false
                self.clear()
                if failures == 0 {
                    self.lastResult = "Done. All changes applied."
                    self.progressLog.append("Done.")
                } else {
                    self.lastResult = "Finished with \(failures) failure(s). Check the log."
                    self.progressLog.append("Finished with \(failures) failure(s).")
                }
            }
        }
    }

    private func apply(_ pkg: InstallerPackage, install: Bool) -> Bool {
        appendLog("\(install ? "Installing" : "Uninstalling") \(pkg.name)...")
        switch pkg.kind {
        case .directTool:
            return true
        case .toggle:
            guard let key = pkg.enabledKey else { return false }
            UserDefaults.standard.set(install, forKey: key)
            UserDefaults.standard.synchronize()
            if key == QuickLoaderStore.enabledKey {
                if install {
                    DispatchQueue.main.sync {
                        QuickLoaderStore.runSavedIfAvailable()
                    }
                } else {
                    DispatchQueue.main.sync {
                        QuickLoaderRuntime.shared.stop()
                    }
                }
            } else if key == "RepoTweaksEnabled" {
                DispatchQueue.main.sync {
                    if install {
                        RepoTweaksStore.shared.runEnabledTweaks()
                    } else {
                        RepoTweaksStore.shared.stopAll()
                    }
                }
            }
            appendLog("\(pkg.name): \(install ? "enabled" : "disabled")")
            return true
        case .repoTweak:
            guard let url = pkg.repoURL, let tid = pkg.repoTweakID,
                  let (_, tweak) = RepoTweaksStore.shared.tweak(url: url, tweakID: tid) else {
                appendLog("\(pkg.name): source no longer lists this tweak")
                return false
            }
            if install {
                let ok = RepoTweaksStore.shared.installTweakSync(url: url, tweak: tweak)
                appendLog("\(pkg.name): \(ok ? "installed" : "failed")")
                return ok
            } else {
                RepoTweaksStore.shared.uninstallTweakSync(url: url, tweakID: tid)
                appendLog("\(pkg.name): uninstalled")
                return true
            }
        }
    }
}
