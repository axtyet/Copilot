import Foundation

/// 一次版本更新的说明。
struct ReleaseNote {
    struct Highlight: Identifiable {
        let symbol: String
        let title: String
        let detail: String

        var id: String { title }
    }

    let version: String
    let build: String
    let summary: String
    let highlights: [Highlight]

    /// 用于判断用户是否已经看过该版本的说明。
    var identifier: String {
        version + "(" + build + ")"
    }
}

/// 版本更新说明。
///
/// 每次发版时替换 `current`，并同步递增工程里的版本号与构建号——
/// 标识符由两者拼成，版本号不变则升级后不会再次弹出。
/// 用户升级后首次打开应用会自动看到一次，之后不再打扰。
enum ReleaseNotes {
    static let current = ReleaseNote(
        version: "1.4",
        build: "43",
        summary: "这版只保留本机隧道 + WLOC MITM（CVE-2026-114015），新增灵动岛刷新引导与系统版本限制。",
        highlights: [
            ReleaseNote.Highlight(
                symbol: "location.fill",
                title: "只走本机隧道 MITM",
                detail: "移除了配对与虚拟外设路径；固定位置、路线、跑步环线和摇杆全部通过 WlocTunnel 扩展内的 Go 代理改写 WLOC 响应。"
            ),
            ReleaseNote.Highlight(
                symbol: "waveform.path.ecg.rectangle",
                title: "灵动岛刷新定位",
                detail: "模拟位置长时间未生效时，灵动岛/锁屏会引导关闭「定位服务」10 秒再打开，并自动确认结果。"
            ),
            ReleaseNote.Highlight(
                symbol: "location.slash.circle",
                title: "停止后检测真实定位",
                detail: "停止模拟后检测系统是否仍缓存模拟位置；若未恢复，同样用灵动岛引导刷新，并在生效前持续提示。"
            ),
            ReleaseNote.Highlight(
                symbol: "lock.shield",
                title: "跟随 CVE 上游限制版本",
                detail: "仅支持 iOS/iPadOS 27.3.1、18.7.13、17.7.12 之前的系统；修复版本会拒绝畸形证书链。"
            ),
            ReleaseNote.Highlight(
                symbol: "text.book.closed.fill",
                title: "致谢与说明更新",
                detail: "设置 → 关于新增 CVE-2026-114015 开源地址 credit，README 补充构建、使用与日志排查说明。"
            ),
        ]
    )
}
