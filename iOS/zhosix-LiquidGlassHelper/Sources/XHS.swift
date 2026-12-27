//
//  XHS.swift
//  小红书液态玻璃本地配置：JSON 快照 + MMKV + 机型识别名单。
//  页面方案与稳定性校验参考 RedGlassSwitch / GlassForSlabs（GPL-3.0）。
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

private enum XHSError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

extension ExtraAppsStore {
    static let xhsModelKey = "ios_device_foldable_arr"
    static let xhsCacheKey = "ios_device_foldable_use_once"
    static let xhsMainKey = "ios_liquid_glass_enable"
    private static let xhsRepresentationRelative = "Documents/XYStorageCoreRoot/Infra/storage.infra.configCenter/Files/storage.infra.configCenter.representation"
    private static let xhsSpecialRelative = "Documents/XYStorageCoreRoot/Infra/storage.infra.configCenter/KVPairs/specialCharacter"
    private static let xhsMaxModelLength = 65

    static let xhsProfile: [String: Bool] = [
        "ios_applet_liquid_glass_adapter": true,
        "ios_base_vc_liquid_glass_adapter_enable": false,
        "ios_bcim_duo_glass_enable": true,
        "ios_board_profile_liquid_glass_adapter_0730": true,
        "ios_cmt_feedback_panel_duo_liquid_glass_enable": false,
        "ios_comment_at_vc_adapt_liquid_glass": false,
        "ios_con_profile_private_notes_liquid_glass_adapter": true,
        "ios_dots_liquid_glass_enabled": true,
        "ios_follow_requests_adapt_liquid_glass": true,
        "ios_hybrid_liquid_glass_adapt_enable": true,
        "ios_im_duo_glass_viewport_reentrancy_fix": true,
        "ios_im_duo_input_glass_enable": true,
        "ios_interact_follow_adapt_liquid_glass": false,
        "ios_like_and_collect_adapt_liquid_glass": false,
        "ios_liquid_glass_enable": true,
        "ios_live_enable_liquid_glass_opt": true,
        "ios_live_liquid_glass_adapt_enable": true,
        "ios_live_push_bottom_glass_duo": true,
        "ios_live_vod_slide_liquid_glass_opt": true,
        "ios_message_box_comment_adapt_liquid_glass": true,
        "ios_message_center_disable_liquid_glass": false,
        "ios_note_duo_layout_v2_enable": false,
        "ios_note_duo_toolbar_background_layout_fix_enable": false,
        "ios_note_duo_toolbar_share_capsule_enable": false,
        "ios_note_liquid_glass_adapter_enable": false,
        "ios_relation_following_batch_manage_adapt_liquid_glass": true,
        "ios_relation_vc_adapt_liquid_glass": true,
        "ios_social_liquid_glass_disable_glass_navbar_button": false,
        "ios_social_liquid_glass_fix_create_group_uiswitch_size": true,
        "ios_social_liquid_glass_fix_transparent_keyboard": true,
        "ios_tabbar_adapt_liquid_glass": true,
        "ios_vf_duo_glass_background_style_enable": false,
        "ios_vf_duo_glass_cancel_exit_fix_enable": false,
        "ios_xyqrcode_adapt_liquid_glass": true,
        "ios_search_duo_adapt_enabled": false,
        "ios_search_pre_resizable_ui_enabled": false,
        "ios_video_feed_foldable_enable": false,
        "ios_video_detail_foldable_enable": false,
        "ios_vf_foldable_enable": false,
        "ios_live_rn_container_duo_adapt_enable": false,
        "ios_live_duo_play_control_adapt_enable": false,
        "ios_live_enable_iphone_duo_gift_opti": false,
        "ios_live_duo_landscape_gift_adapt": false,
        "ios_live_prep_close_btn_duo_size": false,
        "ios_live_prep_duo_trait_change_relayout": false,
        "ios_live_push_share_btn_duo_relayout": false,
        "ios_live_push_close_btn_left_duo": false,
        "ios_live_duo_bottom_bar_item_filter_enable": false,
        "ios_live_duo_bottom_bar_comment_width_adapt_enable": false,
        "ios_live_duo_bottom_bar_spacing_adapt_enable": false,
        "ios_live_shopping_iphone_duo_switch": false,
        "ios_live_enable_fix_top_safe_area": false,
        "ios_live_enable_fix_top_safe_area_v2": false,
        "ios_live_enable_fullscreen_status_bar": false,
        "ios_live_duo_status_bar_safe_area_inset_enable": false,
        "ios_live_duo_loop_banner_status_bar_adapt_enable": false,
        "ios_live_safe_current_window_scene": false,
    ]

    private static let xhsDeviceNames: [String: String] = [
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE 2",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,6": "iPhone SE 3rd",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone 17 Air",
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone19,2": "iPhone 18 Pro",
        "iPhone19,3": "iPhone 18 Pro Max",
        "iPhone19,7": "iPhone 18 Pro Max",
    ]

    private static let xhsLiquidMarkerRelative = "Library/Preferences/com.zhosix.xhsliquid.plist"
    private static let xhsLegacyBypassMarkerRelative = "Library/Preferences/com.zhosix.xhsbypass.plist"

    private struct XHSPaths {
        let container: String
        let json: String
        let mmkv: String
        let crc: String
        let patched: Bool
        let pluginPatched: Bool
        let pluginMarkerPresent: Bool
        let pluginPatchedCount: Int
        let pluginExpectedCount: Int
    }

    private static func xhsPaths() -> XHSPaths? {
        // 仅识别官方小红书或注入了 XHSLiquid 插件的变体（按插件标记定位，不针对特定克隆包名）。
        let groups: [[String]] = [
            [xhsLiquidMarkerRelative, xhsRepresentationRelative],
            [xhsLegacyBypassMarkerRelative, xhsRepresentationRelative],
            ["Library/Preferences/com.xingin.discover.plist", xhsRepresentationRelative],
        ]
        guard let container = WCAppContainerFind("liquidglasshelper.container.xhs.v4", groups, nil) else {
            return nil
        }
        let json = container + "/" + xhsRepresentationRelative
        let special = container + "/" + xhsSpecialRelative
        let known = special + "/c79ecfc23ec6bfdefa17a0faa8d3e7aa"
        var pluginMarkerPresent = false
        var pluginComplete = false
        var pluginPatchedCount = 0
        var pluginExpectedCount = 0
        let markerPath = [xhsLiquidMarkerRelative, xhsLegacyBypassMarkerRelative]
            .map { container + "/" + $0 }
            .first { xhsFileExists($0) } ?? (container + "/" + xhsLiquidMarkerRelative)
        if let markerData = xhsReadFile(markerPath),
           let marker = try? PropertyListSerialization.propertyList(
               from: markerData, options: [], format: nil
           ) as? [String: Any] {
            pluginMarkerPresent = true
            pluginPatchedCount = (marker["patched"] as? NSNumber)?.intValue ?? 0
            pluginExpectedCount = (marker["expected"] as? NSNumber)?.intValue ?? 0
            let complete = (marker["complete"] as? NSNumber)?.boolValue ?? false
            pluginComplete = complete && pluginExpectedCount > 0 &&
                pluginPatchedCount == pluginExpectedCount
        }
        let patched = pluginComplete
        var mmkv = known
        if !(xhsFileExists(known) && xhsFileExists(known + ".crc")) {
            if let items = try? FileManager.default.contentsOfDirectory(atPath: special),
               let name = items.sorted().first(where: {
                   !$0.hasSuffix(".crc") &&
                   xhsFileExists(special + "/" + $0) &&
                   xhsFileExists(special + "/" + $0 + ".crc")
               }) {
                mmkv = special + "/" + name
            }
        }
        return XHSPaths(container: container, json: json, mmkv: mmkv,
                        crc: mmkv + ".crc", patched: patched,
                        pluginPatched: pluginComplete,
                        pluginMarkerPresent: pluginMarkerPresent,
                        pluginPatchedCount: pluginPatchedCount,
                        pluginExpectedCount: pluginExpectedCount)
    }

    static func xhsCanApply() -> Bool {
        guard let paths = xhsPaths() else { return false }
        return paths.patched || xhsSystemSupported()
    }

    static func xhsSystemSupported() -> Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 1)
    }

    private static func xhsFileExists(_ path: String) -> Bool {
        return FileManager.default.fileExists(atPath: path)
    }

    private static func xhsReadFile(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                close(fd)
                return nil
            }
            if n == 0 { break }
            data.append(buffer, count: n)
        }
        close(fd)
        return data
    }

    private static func xhsRewriteText(_ text: String, booleans: [String: Bool]) throws -> String {
        let result = NSMutableString(string: text)
        var missing: [String] = []
        for key in booleans.keys.sorted() {
            let on = booleans[key] ?? false
            let escaped = NSRegularExpression.escapedPattern(for: key)
            let pattern = "\"\(escaped)\"\\s*:\\s*(true|false)"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = regex.rangeOfFirstMatch(in: result as String, options: [],
                                                range: NSRange(location: 0, length: result.length))
            if range.location != NSNotFound {
                result.replaceCharacters(in: range, with: "\"\(key)\":\(on ? "true" : "false")")
            } else {
                missing.append(key)
            }
        }
        if !missing.isEmpty {
            let brace = (result as String as NSString).range(of: "}", options: .backwards)
            guard brace.location != NSNotFound else {
                throw XHSError.failed(L("小红书配置 JSON 结构异常"))
            }
            let addition = missing.map { ",\"\($0)\":\(booleans[$0] == true ? "true" : "false")" }.joined()
            result.insert(addition, at: brace.location)
        }
        let output = result as String
        guard let data = output.data(using: .utf8),
              let check = try? JSONSerialization.jsonObject(with: data),
              check is NSDictionary else {
            throw XHSError.failed(L("小红书配置改写后不是合法 JSON"))
        }
        return output
    }

    private static func xhsTeardownUnsupportedConfig() {
        guard let paths = xhsPaths(), !paths.patched,
              let data = xhsReadFile(paths.json),
              let text = String(data: data, encoding: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else { return }
        let mainOn = (obj[xhsMainKey] as? NSNumber)?.boolValue ?? false
        guard mainOn || extraIsFrozen(paths.json) else { return }
        let booleans = Dictionary(uniqueKeysWithValues: xhsProfile.keys.map { ($0, false) })
        guard let updated = try? xhsRewriteText(text, booleans: booleans),
              let output = updated.data(using: .utf8) else { return }
        _ = extraWritePreservingMode(output, paths.json)
    }

    private static func xhsValidVersion(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty, string.utf8.count < 64 else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789.")
        guard string.rangeOfCharacter(from: allowed.inverted) == nil,
              let first = string.unicodeScalars.first,
              let last = string.unicodeScalars.last,
              CharacterSet.decimalDigits.contains(first),
              CharacterSet.decimalDigits.contains(last) else { return nil }
        return string
    }

    /// 小红书最近运行版本必须是同一版本且为有效版本串，否则写入后会被升级/同步流程覆盖。
    private static func xhsVerifyRecentLaunchVersion(_ container: String) throws {
        let prefsPath = container + "/Library/Preferences/com.xingin.discover.plist"
        guard xhsFileExists(prefsPath) else { return }
        guard let (prefs, _) = readPlist(prefsPath) else { return }
        guard let launched = xhsValidVersion(prefs["NowVersionHasLaunchedOnce"]),
              let lastLaunch = xhsValidVersion(prefs["com.xycanvas.lastAppLaunchVersion"]) else {
            throw XHSError.failed(L("小红书最近运行版本记录无效，请先打开当前版本的小红书并完全退出后重试"))
        }
        guard launched == lastLaunch else {
            throw XHSError.failed(L("小红书最近运行版本记录不一致，请先打开当前版本的小红书并完全退出后重试"))
        }
    }

    private static func xhsFamilyPrefix(_ ident: String) -> String {
        for family in ["iPhone", "iPad", "iPod"] where ident.hasPrefix(family) {
            return family
        }
        return "iPhone"
    }

    private static func xhsFilteredModels(_ value: Any?, matchName: String? = nil) -> [String] {
        let raw: [Any]
        if let array = value as? [Any] {
            raw = array
        } else if let array = value as? [String] {
            raw = array
        } else {
            return []
        }
        var out: [String] = []
        var seen = Set<String>()
        for item in raw {
            guard let entry = item as? String, !entry.isEmpty,
                  entry.utf8.count < xhsMaxModelLength else { continue }
            if let matchName, !matchName.isEmpty, matchName.hasPrefix(entry) { continue }
            if seen.insert(entry).inserted { out.append(entry) }
        }
        return out
    }

    private static func xhsModelMatches(_ models: [String], _ matchName: String) -> Bool {
        guard !matchName.isEmpty else { return false }
        return models.contains { !$0.isEmpty && matchName.hasPrefix($0) }
    }

    private struct XHSState {
        let on: Bool
        let jsonMaster: Bool
        let jsonModel: Bool
        let mmkvMaster: Bool
        let mmkvModel: Bool
        let jsonModels: [String]
        let mmkvModels: [String]
    }

    private static func xhsEvaluate(json: [String: Any], map: [String: Data], matchName: String) -> XHSState {
        let jsonMaster: Bool
        if let value = json[xhsMainKey] {
            if let number = value as? NSNumber {
                jsonMaster = number.boolValue
            } else if let string = value as? String {
                jsonMaster = string.lowercased() == "true" || string == "1"
            } else {
                jsonMaster = false
            }
        } else {
            jsonMaster = true
        }
        let jsonModels = xhsFilteredModels(json[xhsModelKey])
        let jsonModel = xhsModelMatches(jsonModels, matchName)

        var mmkvMaster = true
        if let value = map[xhsMainKey] {
            mmkvMaster = value.first.map { $0 != 0 } ?? false
        }
        let mmkvModels: [String]
        if let archive = map[xhsModelKey],
           let decoded = try? XHSConfigCodec.modelArray(fromArchive: archive) {
            mmkvModels = xhsFilteredModels(decoded)
        } else {
            mmkvModels = []
        }
        let mmkvModel = xhsModelMatches(mmkvModels, matchName)
        return XHSState(on: jsonMaster && mmkvMaster && jsonModel && mmkvModel,
                        jsonMaster: jsonMaster, jsonModel: jsonModel,
                        mmkvMaster: mmkvMaster, mmkvModel: mmkvModel,
                        jsonModels: jsonModels, mmkvModels: mmkvModels)
    }

    private static func xhsConfigStillMatches(_ paths: XHSPaths, json: Data, mmkv: Data, crc: Data) -> Bool {
        guard let jsonNow = xhsReadFile(paths.json),
              let mmkvNow = xhsReadFile(paths.mmkv),
              let crcNow = xhsReadFile(paths.crc) else { return false }
        return jsonNow == json && mmkvNow == mmkv && crcNow == crc
    }

    static func xhsProbe() -> ProbeResult {
        guard let paths = xhsPaths() else {
            if !xhsSystemSupported() {
                return ProbeResult(available: false, enabled: false, status: L("需 iOS 27.1+"),
                                   detail: L("官方小红书 9.58+ 首页/底栏液态玻璃要求 iOS 27.1 及以上。"))
            }
            return ProbeResult(available: false, enabled: false, status: L("未检测到应用"))
        }
        if !paths.patched && !xhsSystemSupported() {
            xhsTeardownUnsupportedConfig()
            if paths.pluginMarkerPresent {
                return ProbeResult(available: false, enabled: false, status: L("插件未适配"),
                                   detail: L("检测到小红书绕过插件，但特征码仅命中 %@；请更新插件特征码。", "\(paths.pluginPatchedCount)/\(paths.pluginExpectedCount)"))
            }
            return ProbeResult(available: false, enabled: false, status: L("需 iOS 27.1+"),
                               detail: L("官方小红书 9.58+ 首页/底栏液态玻璃要求 iOS 27.1 及以上；注入小红书绕过插件后可在本系统开启。"))
        }
        guard let jsonData = xhsReadFile(paths.json),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return ProbeResult(available: false, enabled: false, status: L("配置格式不兼容"),
                               detail: L("未找到小红书配置快照或 MMKV 文件"))
        }
        guard let kvData = xhsReadFile(paths.mmkv),
              let crcData = xhsReadFile(paths.crc) else {
            return ProbeResult(available: false, enabled: false, status: L("配置格式不兼容"),
                               detail: L(" · 未找到 MMKV"))
        }
        let map: [String: Data]
        do {
            map = try XHSConfigCodec.decodeMMKV(kvData, crc: crcData)
        } catch {
            return ProbeResult(available: false, enabled: false, status: L("配置格式不兼容"),
                               detail: L(" · MMKV 校验失败") + " · " + error.localizedDescription)
        }
        let machine = extraMachineModel() ?? ""
        let matchName = xhsDeviceNames[machine] ?? machine
        let state = xhsEvaluate(json: obj, map: map, matchName: matchName)
        var detail = L("配置快照 %@ 项", "\(obj.count)")
        detail += L(" · MMKV %@ 项 · 机型 %@ 项", "\(map.count)", "\(state.jsonModels.count)")
        if paths.pluginPatched {
            detail += L(" · 已识别绕过插件 %@", "\(paths.pluginPatchedCount)/\(paths.pluginExpectedCount)")
        }
        return ProbeResult(available: true, enabled: state.on,
                           status: state.on ? L("已开启") : L("未开启"), detail: detail)
    }

    static func xhsApply(_ enabled: Bool) throws {
        guard let paths = xhsPaths() else {
            throw XHSError.failed(L("未找到小红书配置目录"))
        }
        guard paths.patched || xhsSystemSupported() else {
            throw XHSError.failed(L("官方小红书液态玻璃要求 iOS 27.1 及以上，当前系统无法生效。"))
        }
        try xhsVerifyRecentLaunchVersion(paths.container)
        guard let originalJSON = xhsReadFile(paths.json),
              let originalKV = xhsReadFile(paths.mmkv),
              let originalCRC = xhsReadFile(paths.crc) else {
            throw XHSError.failed(L("未找到小红书配置快照或 MMKV 文件"))
        }
        guard let jsonObject = try JSONSerialization.jsonObject(with: originalJSON) as? [String: Any] else {
            throw XHSError.failed(L("小红书配置 JSON 结构异常"))
        }
        let decodedMap: [String: Data]
        do {
            decodedMap = try XHSConfigCodec.decodeMMKV(originalKV, crc: originalCRC)
        } catch {
            throw XHSError.failed(error.localizedDescription)
        }
        guard let machine = extraMachineModel() else {
            throw XHSError.failed(L("无法读取本机硬件型号"))
        }
        let matchName = xhsDeviceNames[machine] ?? machine
        let familyPrefix = xhsFamilyPrefix(machine)

        var json = jsonObject
        var map = decodedMap

        // 保留已有合法条目，合并 JSON 与 MMKV 中的机型名单。
        var models: [String] = []
        var seen = Set<String>()
        let existingJSON = xhsFilteredModels(json[xhsModelKey])
        let existingKV = map[xhsModelKey].flatMap {
            try? XHSConfigCodec.modelArray(fromArchive: $0)
        } ?? []
        for entry in existingJSON + existingKV where seen.insert(entry).inserted {
            models.append(entry)
        }

        if enabled {
            var desired: [String] = []
            for entry in [familyPrefix, matchName, machine]
                where !entry.isEmpty && entry.utf8.count < xhsMaxModelLength && !desired.contains(entry) {
                desired.append(entry)
            }
            for entry in desired {
                if models.contains(entry) { continue }
                while models.count >= 64 { models.removeLast() }
                models.append(entry)
            }
            if models.count > 64 { models.removeLast(models.count - 64) }

            for (key, profileValue) in xhsProfile {
                json[key] = profileValue
                map[key] = Data([profileValue ? 1 : 0])
            }
            json[xhsCacheKey] = true
            map[xhsCacheKey] = Data([1])
        } else {
            models = xhsFilteredModels(models, matchName: matchName)
            json[xhsMainKey] = false
            map[xhsMainKey] = Data([0])
        }
        json[xhsModelKey] = models
        map[xhsModelKey] = try XHSConfigCodec.archiveModelArray(models)

        let outputJSON: Data
        do {
            outputJSON = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        } catch {
            throw XHSError.failed(L("小红书配置编码失败：%@", error.localizedDescription))
        }
        let encoded = try XHSConfigCodec.encodeMMKV(map, oldData: originalKV, oldCRC: originalCRC)
        guard encoded.count == 2 else {
            throw XHSError.failed(L("MMKV 编码结果异常"))
        }
        let outputKV = encoded[0]
        let outputCRC = encoded[1]

        // 解除旧版本可能遗留的锁定；小红书需要以读写方式加载 JSON / MMKV，不能锁定。
        for path in [paths.json, paths.mmkv, paths.crc] where extraIsFrozen(path) {
            _ = extraSetFrozen(path, false)
        }
        guard xhsConfigStillMatches(paths, json: originalJSON, mmkv: originalKV, crc: originalCRC) else {
            throw XHSError.failed(L("小红书配置正在变化，请彻底退出小红书后重试"))
        }

        func rollback() {
            _ = extraWritePreservingMode(originalJSON, paths.json)
            _ = extraWritePreservingMode(originalKV, paths.mmkv)
            _ = extraWritePreservingMode(originalCRC, paths.crc)
        }
        guard extraWritePreservingMode(outputJSON, paths.json),
              extraWritePreservingMode(outputKV, paths.mmkv),
              extraWritePreservingMode(outputCRC, paths.crc) else {
            rollback()
            throw XHSError.failed(L("写入小红书配置失败（小红书可能正在运行或权限不足）"))
        }

        // 回读字节与语义校验：任何不一致都恢复写入前的三份文件。
        guard let readJSON = xhsReadFile(paths.json),
              let readKV = xhsReadFile(paths.mmkv),
              let readCRC = xhsReadFile(paths.crc),
              readJSON == outputJSON, readKV == outputKV, readCRC == outputCRC,
              let readObject = try? JSONSerialization.jsonObject(with: readJSON) as? [String: Any],
              let readMap = try? XHSConfigCodec.decodeMMKV(readKV, crc: readCRC) else {
            rollback()
            throw XHSError.failed(L("小红书配置回读校验失败，已恢复写入前的配置"))
        }
        let readState = xhsEvaluate(json: readObject, map: readMap, matchName: matchName)
        var semanticOK = readState.jsonModels == models && readState.mmkvModels == models
        if enabled {
            semanticOK = semanticOK && readState.on
            for (key, profileValue) in xhsProfile where semanticOK {
                let jsonValue = (readObject[key] as? NSNumber)?.boolValue
                if jsonValue != profileValue || readMap[key] != Data([profileValue ? 1 : 0]) {
                    semanticOK = false
                }
            }
            if semanticOK {
                semanticOK = (readObject[xhsCacheKey] as? NSNumber)?.boolValue == true &&
                    readMap[xhsCacheKey] == Data([1])
            }
        } else {
            semanticOK = semanticOK && !readState.on &&
                (readObject[xhsMainKey] as? NSNumber)?.boolValue == false &&
                readMap[xhsMainKey] == Data([0])
        }
        guard semanticOK else {
            rollback()
            throw XHSError.failed(L("小红书配置回读校验失败，已恢复写入前的配置"))
        }
    }
}
