// JS 取源核心热更新（不发新 App 就能换取源逻辑）。
//
// 为什么只热更 JS：绿果核心是编译进 App 的原生静态库，iOS 不允许运行时下载执行新的原生代码；
// JavaScriptCore 里跑的脚本属于「解释执行的代码」，苹果允许下载（审核指南 3.3.2 / 2.5.2 的例外），
// 越狱机以外也只有这条路。红果改签名 / 改接口时，把修好的 hgcore.js 发到 dl.oneduo.app，
// 用户下次打开 App 就换上，不用等新版。
//
// 安全：清单和脚本都要过 Ed25519 验签（私钥只在发布机 ~/.config/oneduo/guoduo_core_ed25519.pem），
// 再核 SHA-256；任何一步不对就继续用 App 自带的那份。minBuild 挡住需要新原生接口的脚本，
// maxBuild 让新版 App 自带的更新核心优先。
//
// 布局（scripts/publish_core.py 生成）：
//   guoduo/core/manifest.json   {"version":N,"minBuild":B,"maxBuild":B2,"sha256":"…","url":"…/hgcore-N.js","sig":"base64(ed25519(sha256 hex))"}
//   guoduo/core/hgcore-N.js
import CryptoKit
import Foundation

enum HGCoreUpdater {
    static let manifestURL = URL(string: "https://dl.oneduo.app/guoduo/core/manifest.json")!
    /// 发布机私钥对应的公钥（Ed25519，原始 32 字节 base64）
    private static let publicKey = "eOvsNOINwkAuQTRcVv/0ZunjBB1L8XRWrgDihNl1Wb8="
    private static let versionKey = "hg.core.hot.version"

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("hgcore", isDirectory: true)
    }
    private static var scriptFile: URL { dir.appendingPathComponent("hgcore.js") }
    private static var metaFile: URL { dir.appendingPathComponent("manifest.json") }

    static var appBuild: Int { Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0") ?? 0 }
    /// App 自带核心已经包含到第几版热更（打包时 project.yml 的 HGCoreHotBase，publish_core.py 发热更时自动 +1）。
    /// 热更版本 ≤ 它 = 比自带的旧，不用——否则 12-02 的 v2（maxBuild 空）会一直压着之后所有版本自带的新核心。
    static var bundledBase: Int { Int((Bundle.main.infoDictionary?["HGCoreHotBase"] as? String) ?? "0") ?? 0 }

    struct Manifest: Codable {
        let version: Int
        let minBuild: Int
        let maxBuild: Int?
        let sha256: String
        let url: String
        let sig: String
        var notes: String?

        func fits(build: Int) -> Bool { version > HGCoreUpdater.bundledBase && build >= minBuild && (maxBuild.map { build <= $0 } ?? true) }
    }

    /// 当前生效的热更版本；0 = 用 App 自带核心
    static var activeVersion: Int {
        guard let m = loadLocalManifest(), m.fits(build: appBuild), verifiedScript(m) != nil else { return 0 }
        return m.version
    }

    /// 启动时用：本地已下载且验签通过、适配本 build 的热更脚本，没有就返回 nil（走 Bundle）
    static func localScript() -> (url: URL, text: String, version: Int)? {
        guard let m = loadLocalManifest(), m.fits(build: appBuild), let text = verifiedScript(m) else { return nil }
        return (scriptFile, text, m.version)
    }

    private static func loadLocalManifest() -> Manifest? {
        guard let data = try? Data(contentsOf: metaFile) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    private static func signatureOK(_ m: Manifest) -> Bool {
        guard let keyData = Data(base64Encoded: publicKey), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let sig = Data(base64Encoded: m.sig) else { return false }
        // 签的是「版本|minBuild|maxBuild|sha256」，防止有人拿旧脚本配新清单降级
        let payload = "\(m.version)|\(m.minBuild)|\(m.maxBuild.map(String.init) ?? "")|\(m.sha256.lowercased())"
        return key.isValidSignature(sig, for: Data(payload.utf8))
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func verifiedScript(_ m: Manifest) -> String? {
        guard signatureOK(m), let data = try? Data(contentsOf: scriptFile), sha256Hex(data) == m.sha256.lowercased() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 后台查一次更新；下到了新版本返回 true（调用方决定什么时候重载 JS 核心）
    @discardableResult
    static func checkForUpdate() async -> Bool {
        var req = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("GuoDuo/\(appBuild)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let m = try? JSONDecoder().decode(Manifest.self, from: data) else {
            HGTrace.log("core hot: 清单取不到"); return false
        }
        guard signatureOK(m) else { HGTrace.log("core hot: 清单验签失败 v\(m.version)"); return false }
        guard m.fits(build: appBuild) else { HGTrace.log("core hot: v\(m.version) 不适配 build \(appBuild)"); return false }
        if let local = loadLocalManifest(), local.version >= m.version, verifiedScript(local) != nil { return false }
        // 线上那份跟 App 自带的一模一样（刚发版时常见）：不下载、不重载
        if let bundled = Bundle.main.url(forResource: "hgcore", withExtension: "js"), let data = try? Data(contentsOf: bundled),
           sha256Hex(data) == m.sha256.lowercased() {
            HGTrace.log("core hot: v\(m.version) 与自带核心相同，跳过"); return false
        }
        guard let url = URL(string: m.url), url.scheme == "https", url.host == manifestURL.host,
              let (js, r2) = try? await URLSession.shared.data(from: url), (r2 as? HTTPURLResponse)?.statusCode == 200,
              sha256Hex(js) == m.sha256.lowercased() else {
            HGTrace.log("core hot: v\(m.version) 下载或校验失败"); return false
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try js.write(to: scriptFile, options: .atomic)
            try data.write(to: metaFile, options: .atomic)
        } catch { HGTrace.log("core hot: 写入失败 \(error.localizedDescription)"); return false }
        HGTrace.log("core hot: 已下载 v\(m.version)")
        return true
    }

    /// 热更脚本跑挂了（启动后核心没就绪）时调用：删掉，下次启动回到 App 自带核心
    static func discardLocal() {
        try? FileManager.default.removeItem(at: dir)
    }
}
