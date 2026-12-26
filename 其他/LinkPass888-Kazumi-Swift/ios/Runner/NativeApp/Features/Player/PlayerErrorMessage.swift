import Foundation

enum PlayerErrorMessage {
    static func friendly(core: String?, detail: String? = nil) -> String {
        let raw = [core, detail]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()

        if raw.contains("could not resolve host")
            || raw.contains("name or service not known")
            || raw.contains("getaddrinfo")
            || raw.contains("resolve") {
            return String(localized: "连不上这个源的服务器（域名解析不了），可能是源挂了或者网络有问题")
        }
        if raw.contains("timed out") || raw.contains("timeout") {
            return String(localized: "连接超时了，源太慢或者网络断了")
        }
        if raw.contains("connection refused") || raw.contains("connection reset")
            || raw.contains("network is unreachable") || raw.contains("network unreachable") {
            return String(localized: "连不上这个源，网络断了或者源挂了")
        }
        if raw.contains("404") || raw.contains("not found") {
            return String(localized: "这个源的播放地址已经失效了（404），换一个源试试")
        }
        if raw.contains("403") || raw.contains("forbidden")
            || raw.contains("401") || raw.contains("unauthorized") {
            return String(localized: "这个源拒绝了请求（可能要登录或者有防盗链），换一个源试试")
        }
        if raw.contains("could not open codec") || raw.contains("failed to initialize a decoder")
            || raw.contains("unrecognized file format") || raw.contains("unsupported")
            || raw.contains("no video or audio streams") {
            return String(localized: "这个格式内核解不了，换一个源或者换一集试试")
        }
        if raw.contains("failed to open") || raw.contains("loading failed") {
            return String(localized: "打不开这个播放地址，源可能已经失效了")
        }
        return String(localized: "播放失败了，换一个源或者重新加载试试")
    }
}
