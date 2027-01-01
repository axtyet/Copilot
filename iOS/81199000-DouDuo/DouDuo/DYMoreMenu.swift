import SwiftUI

// MARK: - 「更多」面板显示哪些按钮

/// 用户自己勾选「更多」里显示哪些。只存改过的项（-id 藏起来，+id 加进来），没改过的按默认，以后新增按钮不受旧设置影响。
enum DYMoreMenuPrefs {
    static let key = "douyin_more_menu_v1"
    /// 一直显示：藏掉就找不回设置页了
    static let locked = "douyin.settings"
    /// 同一个功能在不同界面里的格子 id 不一样，勾选时算同一项
    static let aliases = [
        "douyin.quick.speed": "douyin.concept.speed",
        "douyin.immersive": "douyin.concept.immersive",
        "douyin.live.more.search": "douyin.concept.search",
        "douyin.live.more.fill": "douyin.quick.fit",
        "douyin.live.more.muted": "douyin.quick.muted",
    ]

    static func canonical(_ id: String) -> String { aliases[id] ?? id }

    static func decode(_ raw: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for part in raw.split(separator: ",") where part.count > 1 {
            if part.first == "-" { out[String(part.dropFirst())] = false }
            if part.first == "+" { out[String(part.dropFirst())] = true }
        }
        return out
    }

    static func isShown(_ id: String, raw: String, byDefault: Bool) -> Bool {
        let c = canonical(id)
        return c == locked || (decode(raw)[c] ?? byDefault)
    }

    static func setting(_ id: String, shown: Bool, raw: String, byDefault: Bool) -> String {
        let c = canonical(id)
        guard c != locked else { return raw }
        var map = decode(raw)
        map[c] = shown == byDefault ? nil : shown
        return map.keys.sorted().map { (map[$0] == true ? "+" : "-") + $0 }.joined(separator: ",")
    }
}

/// 从「更多」里改了设置：让正在显示的面板和推荐列表按新值重算
@MainActor @Observable final class DYMoreMenuState {
    static let shared = DYMoreMenuState()
    private(set) var tick = 0
    func changed() { tick &+= 1 }
}

@MainActor enum DYMoreMenu {
    struct Option: Identifiable { let id: String; let title: String; let icon: String; var note: String? = nil }

    /// 原本就在「更多」里的按钮（默认显示）
    static var buttons: [Option] {
        let all = [
            Option(id: "douyin.concept.follow", title: "关注", icon: "person.2", note: "概念模式"),
            Option(id: "douyin.concept.search", title: "搜索", icon: "magnifyingglass", note: "概念模式、直播"),
            Option(id: "douyin.concept.immersive", title: "沉浸", icon: "arrow.up.left.and.arrow.down.right"),
            Option(id: "douyin.concept.capsuleLeft", title: "胶囊靠左", icon: "arrow.left.arrow.right", note: "概念模式"),
            Option(id: DYVideoFit.moreIdentifier, title: "铺满", icon: "rectangle.expand.vertical"),
            Option(id: "douyin.quick.muted", title: "静音", icon: "speaker.wave.2"),
            Option(id: "douyin.quick.bgplay", title: "听书", icon: "headphones"),
            Option(id: "douyin.quick.autonext", title: "连播", icon: "play.square.stack"),
            Option(id: "douyin.quick.pip", title: "画中画", icon: "pip.enter", note: "打开后，退出 App 自动进小窗"),
            Option(id: DYOrientationLock.moreIdentifier, title: "锁横屏", icon: "lock.rotation"),
            Option(id: "douyin.concept.speed", title: "倍速", icon: "speedometer"),
            Option(id: "douyin.dislike", title: "不感兴趣", icon: "hand.thumbsdown"),
            Option(id: "douyin.save", title: "下载", icon: "arrow.down.to.line", note: "默认、简洁、极简模式"),
            Option(id: "douyin.watchlater.add", title: "稍后再看", icon: "clock", note: "默认、简洁、极简模式"),
            Option(id: "douyin.danmaku.open", title: "发弹幕", icon: "text.bubble", note: "默认、简洁、极简模式"),
            Option(id: "douyin.tvnow", title: "电视", icon: "tv"),
            Option(id: "douyin.plaza", title: "壁纸广场", icon: "photo.stack"),
        ]
        return DYTVKnown.shared.on ? all : all.filter { $0.id != "douyin.tvnow" }
    }

    /// 设置页里点一下就能切换的项，可以加进「更多」（默认不加）
    private struct Extra { let option: Option; let item: () -> DYConceptMoreItem }

    private static var extras: [Extra] {
        [
            quality,
            toggle("danmaku", "弹幕", "text.bubble.fill", "douyin_danmaku_v1", true, note: "显示或隐藏弹幕"),
            toggle("danmakuEntry", "弹按钮", "character.bubble", DYDanmakuEntry.key, DYDanmakuEntry.defaultOn, note: "博主名上方的发弹幕按钮"),
            toggle("letterbox", "黑边填充", "sun.max", DYLetterboxFill.key, DYLetterboxFill.defaultOn, note: "没铺满时用封面模糊铺底"),
            toggle("cap60", "省电帧率", "leaf", DDFrameRateCap.key, false, note: "划视频的动画最多 60 帧"),
            toggle("feedLive", "推荐直播", "dot.radiowaves.left.and.right", DYFeedExtras.liveKey, true, note: "推荐里插入直播间"),
            toggle("feedAds", "推荐广告", "megaphone", DYFeedExtras.adKey, true, note: "推荐里显示广告"),
            toggle("feedProduct", "视频商品", "cart", DYFeedExtras.productKey, true, note: "带货视频上的小黄车"),
            toggle("landscapeOnly", "只放横屏", "rectangle.landscape.rotate", "douyin_wide_landscape_v1", false, note: "横着拿或展开大屏时只放横屏内容"),
            toggle("portraitMix", "七成竖屏", "rectangle.portrait", "douyin_portrait_mix_v1", false, note: "竖屏时固定 70% 竖屏视频"),
            toggle("islandRing", "灵动岛圈", "circle.dashed", DYCameraCutout.key, true, note: "灵动岛 / 前摄外圈的播放进度"),
            DYDuoMetrics.isDuoHardware
                ? toggle("status", "外屏时间", "clock", DYDuoStatusPrefs.outerShowKey, false, note: "外屏播放时显示时间 / 电池")
                : toggle("status", "隐藏时间", "clock", DYDuoStatusPrefs.barImmersiveHideKey, false, note: "沉浸播放时隐藏时间 / 电池"),
            appearance,
        ]
    }
    static var extraOptions: [Option] { extras.map(\.option) }

    private static func toggle(_ id: String, _ title: String, _ icon: String, _ key: String, _ fallback: Bool, note: String) -> Extra {
        let full = "douyin.extra." + id
        return Extra(option: Option(id: full, title: title, icon: icon, note: note)) {
            let on = UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
            return DYConceptMoreItem(id: full, title: title, icon: icon, isOn: on, closes: false) {
                UserDefaults.standard.set(!on, forKey: key)
                DYMoreMenuState.shared.changed()
            }
        }
    }

    /// 清晰度：改的是当前网络（Wi-Fi / 蜂窝）那一项
    private static var quality: Extra {
        let id = "douyin.extra.quality"
        return Extra(option: Option(id: id, title: "清晰度", icon: "4k.tv", note: "点一下换一档，之后加载的视频生效")) {
            let cellular = DYNetPath.shared.cellular
            let now = DYVideoQuality.stored(cellular: cellular)
            return DYConceptMoreItem(id: id, title: now == .auto ? "清晰度" : now.title, icon: "4k.tv", closes: false) {
                let all = DYVideoQuality.allCases
                let next = all[((all.firstIndex(of: now) ?? 0) + 1) % all.count]
                UserDefaults.standard.set(next.rawValue, forKey: cellular ? DYVideoQuality.cellularKey : DYVideoQuality.wifiKey)
                DYActionHUD.show("\(cellular ? "蜂窝" : "Wi-Fi")清晰度 \(next.title) · 之后的视频生效", icon: "4k.tv")
                DYMoreMenuState.shared.changed()
            }
        }
    }

    private static var appearance: Extra {
        let id = "douyin.extra.appearance"
        return Extra(option: Option(id: id, title: "外观", icon: "circle.lefthalf.filled", note: "跟随系统、亮色、暗色轮换")) {
            let now = UserDefaults.standard.string(forKey: DDAppearance.key).flatMap(DDAppearance.init(rawValue:)) ?? .dark
            return DYConceptMoreItem(id: id, title: now.title, icon: "circle.lefthalf.filled", closes: false) {
                let all = DDAppearance.allCases
                let next = all[((all.firstIndex(of: now) ?? 0) + 1) % all.count]
                UserDefaults.standard.set(next.rawValue, forKey: DDAppearance.key)
                DYActionHUD.show("外观 \(next.title)", icon: "circle.lefthalf.filled")
                DYMoreMenuState.shared.changed()
            }
        }
    }

    /// 按用户的勾选整理一份面板清单。addsExtras：直播的「更多」只去掉藏起来的，不加设置项
    static func arrange(_ items: [DYConceptMoreItem], addsExtras: Bool = true) -> [DYConceptMoreItem] {
        _ = DYMoreMenuState.shared.tick
        let raw = UserDefaults.standard.string(forKey: DYMoreMenuPrefs.key) ?? ""
        var out = items.filter { DYMoreMenuPrefs.isShown($0.id, raw: raw, byDefault: true) }
        if addsExtras {
            let added = extras.filter { DYMoreMenuPrefs.isShown($0.option.id, raw: raw, byDefault: false) }.map { $0.item() }
            out.insert(contentsOf: added, at: out.firstIndex { $0.id == DYMoreMenuPrefs.locked } ?? out.count)
        }
        return out.isEmpty ? items : out   // 全藏了又没有「设置」的页面（离线库）：别弹空面板
    }
}

/// 设置 →「更多」菜单
struct DYMoreMenuScreen: View {
    @AppStorage(DYMoreMenuPrefs.key) private var raw = ""

    var body: some View {
        List {
            Section {
                ForEach(DYMoreMenu.buttons) { row($0, byDefault: true) }
                DDSettingRow(icon: "gearshape", tint: DDSettingTint.gray, title: "设置") {
                    Text("固定").font(.subheadline).foregroundStyle(.secondary)
                }
            } header: { Text("按钮") } footer: {
                Text("关掉的不在「更多」里显示。已经放到导航胶囊上的按钮不受影响。")
            }
            Section {
                ForEach(DYMoreMenu.extraOptions) { row($0, byDefault: false) }
            } header: { Text("把设置加进「更多」") } footer: {
                Text("打开后，不用进设置页，在「更多」里点一下就能切换。")
            }
            Section {
                Button("恢复默认") { raw = "" }
                    .disabled(raw.isEmpty)
                    .accessibilityIdentifier("settings.more.reset")
            }
        }
        .navigationTitle("「更多」菜单")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ o: DYMoreMenu.Option, byDefault: Bool) -> some View {
        DDSettingRow(icon: o.icon, tint: byDefault ? DDSettingTint.blue : DDSettingTint.orange, title: o.title, subtitle: o.note) {
            Toggle(o.title, isOn: Binding(
                get: { DYMoreMenuPrefs.isShown(o.id, raw: raw, byDefault: byDefault) },
                set: { raw = DYMoreMenuPrefs.setting(o.id, shown: $0, raw: raw, byDefault: byDefault) }))
                .labelsHidden().tint(Color(uiColor: .systemGreen))
                .accessibilityIdentifier("settings.more." + o.id)
        }
    }
}
