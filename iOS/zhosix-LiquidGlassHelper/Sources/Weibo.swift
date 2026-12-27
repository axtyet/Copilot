//
//  Weibo.swift
//  微博液态玻璃本地配置：WBAB2 实验字典 + Alchemy 会话。
//  实验读写结构参考 WBDuoGlass / GlassForSlabs（GPL-3.0）。
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

extension ExtraAppsStore {
    static let weiboEnableKey = "p_current_liquidGlass_tab_enable"
    static let weiboDisableKey = "feature_use_liquidGlass_tab_disable"
    static let weiboLegacyKeys = [
        "p_feed_detail_dyna_bottom_bar_glass_search_enable",
        "p_enable_feed_detail_glass_height",
    ]
    static var weiboKeys: [String] { [weiboEnableKey, weiboDisableKey] + weiboLegacyKeys }
    static var weiboCoreKeys: Set<String> { [weiboEnableKey, weiboDisableKey] }

    static let weiboABDictKey = "WBAB2ServerABDictionaryConfiguration"
    static let weiboPushDictKey = "WBAB2PushPlistFileName"
    static let weiboRescueDictKey = "1612010_WBAB2DataRescue"
    static let weiboManualDictKey = "1612010_WBAB2DataManual"
    static let weiboValidVersionKey = "WBAB2ServerValidVersionConfiguration"
    static let weiboGlobalFile = "WBAB2GlobalConfiguration.plist"
    static let weiboLatestAccountKey = "WBLatestAccountUserID"
    static let weiboAlchemyPrefix = "com.mobileconfig.alchemy.session-user-"
    static let weiboMainFile = "com.sina.weibo.plist"

    static func weiboContext() -> String? {
        return container("liquidglasshelper.container.weibo", [["Library/Preferences/\(weiboMainFile)"]])
    }

    static func weiboABFiles(_ prefsDir: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: prefsDir)) ?? []
        var files: [String] = []
        if names.contains(weiboGlobalFile) { files.append(weiboGlobalFile) }
        files.append(contentsOf: names.filter {
            $0.hasSuffix("_WBAB2Configuration.plist") && $0 != weiboGlobalFile
        }.sorted())
        return files
    }

    static func weiboStringFromValue(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.boolValue ? "true" : "false" }
        return nil
    }

    static func weiboValueIsTrue(_ value: Any?) -> Bool {
        if let string = value as? String {
            return !string.isEmpty && (string as NSString).boolValue
        }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    static func weiboValue(for key: String, enabled: Bool) -> String {
        if key == weiboDisableKey { return enabled ? "false" : "true" }
        return enabled ? "true" : "false"
    }

    static func weiboDict(_ root: NSDictionary, _ key: String) -> NSDictionary {
        return root[key] as? NSDictionary ?? NSDictionary()
    }

    static func weiboMutableDict(_ root: NSMutableDictionary, _ key: String) throws -> NSMutableDictionary {
        if let dict = root[key] as? NSMutableDictionary { return dict }
        if let existing = root[key] {
            guard existing is NSDictionary else {
                throw ExtraAppError.failed(L("微博 AB 字典损坏：%@", key))
            }
            let mutable = NSMutableDictionary(dictionary: existing as! NSDictionary)
            root[key] = mutable
            return mutable
        }
        let mutable = NSMutableDictionary()
        root[key] = mutable
        return mutable
    }

    /// 与 WBABTest2Manager 一致：server ← push ← rescue ← manual（后者覆盖前者）。
    static func weiboMergedDict(_ root: NSDictionary) -> [String: Any] {
        var merged: [String: Any] = [:]
        for key in [weiboABDictKey, weiboPushDictKey, weiboRescueDictKey, weiboManualDictKey] {
            guard let dict = root[key] as? NSDictionary else { continue }
            for (k, v) in dict {
                if let name = k as? String { merged[name] = v }
            }
        }
        return merged
    }

    /// 版本字典值 > "GC1" 时 policy:2 读取直接判为 0。
    static func weiboInvalidatedByVersion(_ root: NSDictionary, _ key: String) -> Bool {
        guard let versions = root[weiboValidVersionKey] as? NSDictionary,
              let value = weiboStringFromValue(versions[key]), !value.isEmpty else { return false }
        return ("GC1" as NSString).compare(value) == .orderedAscending
    }

    static func weiboEffectiveValue(_ root: NSDictionary, _ key: String) -> Any? {
        if weiboInvalidatedByVersion(root, key) { return nil }
        return weiboMergedDict(root)[key]
    }

    static func weiboEffectiveOn(_ root: NSDictionary) -> Bool {
        let enable = weiboValueIsTrue(weiboEffectiveValue(root, weiboEnableKey))
        let disable = weiboValueIsTrue(weiboEffectiveValue(root, weiboDisableKey))
        return enable && !disable
    }

    static func weiboLatestAccountUID(_ prefsDir: String) -> String? {
        guard let (main, _) = readPlist(prefsDir + "/" + weiboMainFile) else { return nil }
        if let uid = main[weiboLatestAccountKey] as? String, !uid.isEmpty { return uid }
        if let uid = main[weiboLatestAccountKey] as? NSNumber { return uid.stringValue }
        return nil
    }

    /// 16.12.x：登录后只读 <uid>_WBAB2Configuration.plist；未登录才读 Global。
    static func weiboActiveConfigName(_ prefsDir: String) -> String {
        if let uid = weiboLatestAccountUID(prefsDir), !uid.isEmpty {
            return "\(uid)_WBAB2Configuration.plist"
        }
        return weiboGlobalFile
    }

    static func weiboHasAlchemyEntry(_ main: NSDictionary) -> Bool {
        for key in main.allKeys {
            guard let k = key as? String, k.hasPrefix(weiboAlchemyPrefix),
                  let session = main[k] as? NSDictionary,
                  let datas = session["datas"] as? NSArray else { continue }
            for item in datas {
                guard let row = item as? NSDictionary, let name = row["name"] as? String,
                      weiboKeys.contains(name) else { continue }
                return true
            }
        }
        return false
    }

    static func weiboAlchemyEnabled(_ main: NSDictionary) -> Bool {
        for key in main.allKeys {
            guard let k = key as? String, k.hasPrefix(weiboAlchemyPrefix),
                  let session = main[k] as? NSDictionary,
                  let datas = session["datas"] as? NSArray else { continue }
            for item in datas {
                guard let row = item as? NSDictionary, let name = row["name"] as? String,
                      name == weiboEnableKey else { continue }
                if weiboValueIsTrue(row["values"]) { return true }
            }
        }
        return false
    }

    static func weiboLocked(_ prefsDir: String) -> Bool {
        let names = weiboABFiles(prefsDir)
        return names.contains { extraIsFrozen(prefsDir + "/" + $0) }
    }

    static func weiboProbe() -> ProbeResult {
        guard let container = weiboContext() else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        let prefsDir = container + "/Library/Preferences"
        let abFiles = weiboABFiles(prefsDir)
        let main = readPlist(prefsDir + "/" + weiboMainFile)?.0
        let hasAlchemy = main.map { weiboHasAlchemyEntry($0) } ?? false
        guard !abFiles.isEmpty || hasAlchemy else {
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }

        var enabled = false
        if !abFiles.isEmpty {
            let active = weiboActiveConfigName(prefsDir)
            if let activeRoot = readPlist(prefsDir + "/" + active)?.0 {
                enabled = weiboEffectiveOn(activeRoot)
            }
        } else if let main {
            enabled = weiboAlchemyEnabled(main)
        }

        let locked = weiboLocked(prefsDir)
        let detail: String
        if abFiles.isEmpty {
            detail = L("Alchemy 会话")
        } else {
            detail = L("%@ 份 AB 配置", "\(abFiles.count)") + " · " + (locked ? L("已锁定") : L("未锁定"))
        }
        return ProbeResult(available: true, enabled: enabled,
                           status: enabled ? L("已开启") : L("未开启"), detail: detail)
    }

    static func weiboApply(_ enabled: Bool) throws {
        guard let container = weiboContext() else {
            throw ExtraAppError.failed(L("未找到微博数据容器"))
        }
        if extraProcessRunning("Weibo") {
            throw ExtraAppError.failed(L("微博正在运行，请先彻底退出微博后再操作"))
        }
        let prefsDir = container + "/Library/Preferences"
        let mainPath = prefsDir + "/" + weiboMainFile
        let existingAB = weiboABFiles(prefsDir)
        let mainOriginalData = readData(mainPath)
        let mainRootOriginal = readPlist(mainPath)?.0
        let hadAlchemy = mainRootOriginal.map { weiboHasAlchemyEntry($0) } ?? false
        guard !existingAB.isEmpty || hadAlchemy else {
            throw ExtraAppError.failed(L("未发现微博 AB 或已有 Alchemy 实验配置"))
        }

        let activeName = weiboActiveConfigName(prefsDir)
        var writeNames = [weiboGlobalFile] + existingAB.filter { $0 != weiboGlobalFile }
        if !writeNames.contains(activeName) { writeNames.append(activeName) }

        // 读取所有目标文件并保留原始字节，失败时整体回滚。
        var roots: [String: NSMutableDictionary] = [:]
        var existed: [String: Bool] = [:]
        var originals: [String: Data] = [:]
        for name in writeNames {
            let path = prefsDir + "/" + name
            if let data = readData(path) {
                guard let (root, _) = readPlist(path) else {
                    throw ExtraAppError.failed(L("微博配置读取失败：%@", name))
                }
                roots[name] = root
                originals[name] = data
                existed[name] = true
            } else {
                // 允许创建缺失的当前账号 / Global 配置，其余缺失文件跳过。
                guard name == weiboGlobalFile || name == activeName else { continue }
                roots[name] = NSMutableDictionary()
                existed[name] = false
            }
        }

        // 解除旧锁定（微博启用时会在成功后重新冻结）。
        let lockTargets = [mainPath] + existingAB.map { prefsDir + "/" + $0 }
        for path in lockTargets where fileExists(path) {
            if extraIsFrozen(path) { _ = extraSetFrozen(path, false) }
        }

        var backups: [(String, Data)] = []
        var createdPaths: [String] = []
        func rollback() {
            for (path, data) in backups {
                if extraIsFrozen(path) { _ = extraSetFrozen(path, false) }
                _ = extraWritePreservingMode(data, path)
            }
            for path in createdPaths {
                if extraIsFrozen(path) { _ = extraSetFrozen(path, false) }
                try? FileManager.default.removeItem(atPath: path)
            }
        }

        do {
            for name in writeNames {
                guard let root = roots[name] else { continue }
                let existedBefore = existed[name] ?? false
                var touched = false
                let serverBefore = weiboDict(root, weiboABDictKey)
                let pushBefore = weiboDict(root, weiboPushDictKey)
                let rescueBefore = weiboDict(root, weiboRescueDictKey)
                let manualBefore = weiboDict(root, weiboManualDictKey)
                let validBefore = weiboDict(root, weiboValidVersionKey)

                var server: NSMutableDictionary?
                var manual: NSMutableDictionary?
                for key in weiboKeys {
                    let core = weiboCoreKeys.contains(key)
                    let keyPresent = serverBefore[key] != nil || pushBefore[key] != nil ||
                        rescueBefore[key] != nil || manualBefore[key] != nil
                    if core || keyPresent {
                        if server == nil { server = try weiboMutableDict(root, weiboABDictKey) }
                        if manual == nil { manual = try weiboMutableDict(root, weiboManualDictKey) }
                        let value = weiboValue(for: key, enabled: enabled)
                        server?[key] = value
                        manual?[key] = value
                        touched = true
                    }
                    if validBefore[key] != nil, let valid = root[weiboValidVersionKey] as? NSMutableDictionary {
                        valid.removeObject(forKey: key)
                        touched = true
                    }
                }
                guard touched || !existedBefore else { continue }
                guard let data = try? PropertyListSerialization.data(
                    fromPropertyList: root, format: .binary, options: 0
                ) else {
                    throw ExtraAppError.failed(L("写入微博 AB 配置失败：%@", name))
                }
                let path = prefsDir + "/" + name
                guard extraWritePreservingMode(data, path) else {
                    throw ExtraAppError.failed(L("写入微博 AB 配置失败：%@", name))
                }
                if existedBefore {
                    backups.append((path, originals[name]!))
                } else {
                    createdPaths.append(path)
                }
            }

            // Alchemy（旧 WBAB v1 路径）：只更新已存在的实验条目，不新增。
            if let main = mainRootOriginal {
                let main = main.mutableCopy() as! NSMutableDictionary
                var touched = false
                for key in main.allKeys {
                    guard let k = key as? String, k.hasPrefix(weiboAlchemyPrefix),
                          let session = main[k] as? NSMutableDictionary,
                          let datas = session["datas"] as? NSMutableArray else { continue }
                    for item in datas {
                        guard let row = item as? NSMutableDictionary,
                              let name = row["name"] as? String,
                              weiboKeys.contains(name) else { continue }
                        let value = weiboValue(for: name, enabled: enabled)
                        let onLike = weiboValueIsTrue(value)
                        if row["values"] is NSString {
                            row["values"] = onLike ? "true" : "false"
                        } else {
                            row["values"] = NSNumber(value: onLike)
                        }
                        touched = true
                    }
                }
                if touched {
                    guard let data = try? PropertyListSerialization.data(
                        fromPropertyList: main, format: .binary, options: 0
                    ), extraWritePreservingMode(data, mainPath) else {
                        throw ExtraAppError.failed(L("写入微博 Alchemy 配置失败"))
                    }
                    if let mainOriginalData { backups.append((mainPath, mainOriginalData)) }
                }
            }
            guard !backups.isEmpty || !createdPaths.isEmpty else {
                throw ExtraAppError.failed(L("未发现微博 AB 或已有 Alchemy 实验配置"))
            }

            // 写入后按生效配置校验实际结果。
            guard let activeRoot = readPlist(prefsDir + "/" + activeName)?.0 else {
                throw ExtraAppError.failed(L("微博配置回读校验失败，已恢复原配置"))
            }
            let nowOn = weiboEffectiveOn(activeRoot)
            guard nowOn == enabled else {
                throw ExtraAppError.failed(L("微博配置回读校验失败，已恢复原配置"))
            }
        } catch {
            rollback()
            throw error
        }

        if enabled {
            // 冻结 AB 文件，防止微博启动后用服务端配置覆盖。
            let afterAB = weiboABFiles(prefsDir)
            var ok = true
            for name in afterAB where !extraSetFrozen(prefsDir + "/" + name, true) { ok = false }
            if fileExists(mainPath), !extraSetFrozen(mainPath, true) { ok = false }
            if !ok {
                rollback()
                throw ExtraAppError.failed(L("锁定微博实验配置失败"))
            }
        } else {
            let afterAB = weiboABFiles(prefsDir)
            for name in afterAB { if extraIsFrozen(prefsDir + "/" + name) { _ = extraSetFrozen(prefsDir + "/" + name, false) } }
            if fileExists(mainPath), extraIsFrozen(mainPath) { _ = extraSetFrozen(mainPath, false) }
        }
    }
}
