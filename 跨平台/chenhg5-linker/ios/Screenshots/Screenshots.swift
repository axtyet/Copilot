import SwiftUI
import UIKit
import XCTest
@testable import Linker

/// Renders every screen with fixture data at iPhone 16 size (393 × 852 pt,
/// the simulator's scale), light and dark, and writes PNGs: the design is
/// checked by looking at them (ios/README.md, Screenshots). No UI
/// automation: each screen is hosted in a window and drawn.
///
/// The PNGs go to $SCREENSHOTS_DIR (xcodebuild passes
/// TEST_RUNNER_SCREENSHOTS_DIR), else to a temporary folder, and are also
/// attached to the test result.
@MainActor
final class Screenshots: XCTestCase {
    private let size = CGSize(width: 393, height: 852)
    /// The narrowest iPhone (SE).
    private let small = CGSize(width: 375, height: 667)

    private var outDir: URL {
        let env = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"]
        let url = env.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("linker-screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private enum Fixture {
        case connected, usageByLine, untested, off, alert, noLines, direct, global, switched, noAuto, longNames, testing
    }

    private func model(_ f: Fixture, tab: AppTab = .home) -> AppModel {
        let m = AppModel()
        switch f {
        case .connected, .usageByLine:
            m.useFixture(status: Fixtures.status(running: true), traffic: Fixtures.traffic(running: true), delays: Fixtures.delays,
                         regions: Fixtures.regions, nodes: Fixtures.nodes, subscriptions: Fixtures.subscriptions, requests: Fixtures.requests,
                         sites: Fixtures.sites, temporary: Fixtures.temporary, rules: Fixtures.rules, modules: Fixtures.modules, usage: Fixtures.usage,
                         usageSeries: f == .usageByLine ? Fixtures.usageSeries : Fixtures.usageSites, tab: tab)
        // A speed test under way: the first lines and the Auto group are
        // being measured (a spinner in place of their old results).
        case .testing:
            m.useFixture(status: Fixtures.status(running: true), traffic: Fixtures.traffic(running: true), delays: Fixtures.delays,
                         regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab,
                         testing: Set(Fixtures.lines.prefix(3)).union(["Auto"]))
        case .untested:
            m.useFixture(status: Fixtures.status(running: true), traffic: Fixtures.traffic(running: true), regions: Fixtures.regions,
                         nodes: Fixtures.nodes, tab: tab)
        case .direct:
            m.useFixture(status: Fixtures.status(running: true, mode: "direct"), traffic: Fixtures.traffic(running: true),
                         delays: Fixtures.delays, regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab)
        // Wide speeds too: the narrowest phone must still fit them.
        case .global:
            m.useFixture(status: Fixtures.switched(mode: "global"), traffic: Fixtures.traffic(running: true, up: 12_400_000, down: 118_600_000),
                         delays: Fixtures.delays, regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab)
        case .switched:
            m.useFixture(status: Fixtures.switched(), traffic: Fixtures.traffic(running: true, up: 12_400_000, down: 118_600_000),
                         delays: Fixtures.delays, regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab)
        case .off:
            m.useFixture(status: Fixtures.status(running: false), traffic: Fixtures.traffic(running: false), delays: Fixtures.delays,
                         regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab)
        case .alert:
            m.useFixture(status: Fixtures.status(running: false, error: "listen tcp 127.0.0.1:17890: bind: address already in use"),
                         traffic: Fixtures.traffic(running: false), delays: Fixtures.delays, regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab)
        case .noAuto:
            m.useFixture(status: Fixtures.status(running: true, auto: false), traffic: Fixtures.traffic(running: true), delays: Fixtures.delays,
                         regions: Fixtures.regions, nodes: Fixtures.nodes, tab: tab)
        case .longNames:
            m.useFixture(status: Fixtures.status(running: true, auto: false, lines: Fixtures.longLines), traffic: Fixtures.traffic(running: true),
                         delays: Fixtures.delaysFor(Fixtures.longLines), tab: tab)
        case .noLines:
            m.useFixture(status: Fixtures.noLines, traffic: Fixtures.traffic(running: false), tab: tab)
        }
        return m
    }

    /// The AI assistant's state: settings only (the setup card), or a chat
    /// with a pending or an applied card.
    private func chat(ready: Bool, applied: Bool = false) -> AssistantChat {
        let c = AssistantChat()
        c.useFixture(info: Fixtures.assistantInfo(ready: ready), events: ready ? Fixtures.assistantChat(applied: applied) : [])
        return c
    }

    /// The details of the fixtures' first request to site.
    private func request(_ site: String?) -> some View {
        RequestDetail(r: Fixtures.requests.first { $0.site == site }!)
    }

    /// Draws content in a window of the screen's size and writes name-light.png
    /// and name-dark.png.
    private func shoot<V: View>(_ name: String, guide: String = "done", size: CGSize? = nil, _ content: @escaping (AppModel) -> V, model makeModel: @escaping () -> AppModel) async throws {
        UserDefaults.standard.set(guide, forKey: OnboardingView.key)
        UserDefaults.standard.set(ThemeChoice.system.rawValue, forKey: ThemeChoice.key)
        for dark in [false, true] {
            let m = makeModel()
            let root = content(m)
                .environmentObject(m)
                .environment(\.linkerAccent, m.accent)
                .tint(m.accent.color)
            let host = UIHostingController(rootView: root)
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
                throw XCTSkip("no window scene")
            }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size ?? self.size)
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            if size == small {
                // The SE's status bar, not this simulator's Dynamic Island.
                host.additionalSafeAreaInsets.top = 20 - window.safeAreaInsets.top
            }
            // Layout, onAppear and first animations.
            try await Task.sleep(for: .milliseconds(900))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            let file = "\(name)-\(dark ? "dark" : "light").png"
            if let data = image.pngData() {
                try data.write(to: outDir.appendingPathComponent(file))
                let a = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                a.name = file
                a.lifetime = .keepAlways
                add(a)
            }
        }
    }

    func testAppVersion() {
        XCTAssertEqual(AppVersion.text(["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "202612280300"]), "0.2.0 (202612280300)")
        XCTAssertEqual(AppVersion.text(["CFBundleShortVersionString": "0.2.0"]), "0.2.0")
    }

    /// Russian counts take one of three forms, and place names are Russian.
    func testRussian() {
        Words.useLanguage("ru")
        defer { Words.useLanguage(nil) }
        let t = "{n, plural, one {# сервер} few {# сервера} many {# серверов} other {# сервера}}"
        for (n, want) in [("1", "1 сервер"), ("2", "2 сервера"), ("5", "5 серверов"), ("0", "0 серверов"), ("11", "11 серверов"),
                          ("12", "12 серверов"), ("21", "21 сервер"), ("24", "24 сервера"), ("111", "111 серверов"), ("1.5", "1.5 сервера")] {
            XCTAssertEqual(Words.fill(t, ["n": n]), want)
        }
        XCTAssertEqual(Words.ui("home.connected"), "Подключено")
        XCTAssertEqual(placeOf("vless-jp-03", country: "US", city: "Seattle").place, "США · Сиэтл")
        XCTAssertEqual(placeOf("vless-jp-03").place, "Япония")
        XCTAssertEqual(PlaceLanguage.of("ru"), "ru")
        XCTAssertEqual(PlaceLanguage.of("zh-Hant"), "zh-TW")
        // The English form with "one" alone still works.
        XCTAssertEqual(Words.pluralForm("1", lang: "en"), "one")
        XCTAssertEqual(Words.pluralForm("21", lang: "en"), "other")
    }

    func testScreens() async throws {
        try await shoot("01-home-connected", { _ in ContentView() }, model: { self.model(.connected) })
        try await shoot("02-home-untested", { _ in ContentView() }, model: { self.model(.untested) })
        try await shoot("03-home-off", { _ in ContentView() }, model: { self.model(.off) })
        try await shoot("04-home-alert", { _ in ContentView() }, model: { self.model(.alert) })
        try await shoot("05-home-direct", { _ in ContentView() }, model: { self.model(.direct) })
        try await shoot("06-home-no-lines", guide: "", { _ in ContentView() }, model: { self.model(.noLines) })
        try await shoot("07-lines", { _ in ContentView() }, model: { self.model(.connected, tab: .lines) })
        try await shoot("07-lines-testing", { _ in ContentView() }, model: { self.model(.testing, tab: .lines) })
        try await shoot("13-group-testing", { _ in NavigationStack { GroupView(name: "Auto") } }, model: { self.model(.testing) })
        try await shoot("07-lines-add-auto", { _ in ContentView() }, model: { self.model(.noAuto, tab: .lines) })
        try await shoot("08-sites", { _ in ContentView() }, model: { self.model(.connected, tab: .sites) })
        try await shoot("09-settings", { _ in ContentView() }, model: { self.model(.connected, tab: .settings) })
        // The whole page, down to About.
        try await shoot("09-settings-about", size: CGSize(width: 393, height: 2000), { _ in ContentView() }, model: { self.model(.connected, tab: .settings) })
        // The Wi-Fi networks where Linker is off: none yet; two, on one of them.
        try await shoot("09-wifi-off-empty", { _ in NavigationStack { WiFiOffView() } }, model: { self.model(.connected) })
        WiFiOff.names = ["Home 5G", "Office"]
        try await shoot("09-wifi-off", { _ in NavigationStack { WiFiOffView(waiting: true) } }, model: { self.model(.off) })
        UserDefaults.standard.removeObject(forKey: WiFiOff.key)
        // Is Linker slowing me down: before, while it runs, and answers.
        try await shoot("09-check", { _ in NavigationStack { LinkerCheckView() } }, model: { self.model(.connected) })
        try await shoot("09-check-off", { _ in NavigationStack { LinkerCheckView(result: Fixtures.check("off")) } }, model: { self.model(.off) })
        try await shoot("09-check-running", { _ in NavigationStack { LinkerCheckView(running: true) } }, model: { self.model(.connected) })
        for verdict in ["ok", "linker", "line", "network"] {
            try await shoot("09-check-\(verdict)", { _ in NavigationStack { LinkerCheckView(result: Fixtures.check(verdict)) } }, model: { self.model(.connected) })
        }
        try await shoot("10-subscriptions", { _ in NavigationStack { SubscriptionsView() } }, model: { self.model(.connected) })
        try await shoot("11-requests", { _ in NavigationStack { RequestsView() } }, model: { self.model(.connected) })
        // A request's details: a site with a rule of its own; one that goes
        // direct for a while; an address, which has no site to route.
        try await shoot("11-request-site", { _ in self.request("openai.com") }, model: { self.model(.connected) })
        try await shoot("11-request-temporary", { _ in self.request("github.com") }, model: { self.model(.connected) })
        try await shoot("11-request-address", { _ in self.request(nil) }, model: { self.model(.connected) })
        // By site, in place of the desktop's By app.
        UserDefaults.standard.set("sites", forKey: "linker.req.view")
        try await shoot("11-requests-by-site", { _ in NavigationStack { RequestsView() } }, model: { self.model(.connected) })
        UserDefaults.standard.removeObject(forKey: "linker.req.view")
        try await shoot("12-policy-groups", { _ in NavigationStack { PolicyGroupsView() } }, model: { self.model(.connected) })
        try await shoot("13-group", { _ in NavigationStack { GroupView(name: "Auto") } }, model: { self.model(.connected) })
        try await shoot("14-rules", { _ in NavigationStack { RulesView() } }, model: { self.model(.connected) })
        // The editor: a new rule, a rule in the form, one that stays text.
        try await shoot("14-rule-new", { _ in RuleEditorView(types: Fixtures.ruleTypes) }, model: { self.model(.connected) })
        try await shoot("14-rule-edit", { _ in RuleEditorView(rule: Fixtures.rules[0], index: 0, types: Fixtures.ruleTypes) }, model: { self.model(.connected) })
        let and: RuleInfo = Fixtures.decode(#"{"type": "AND", "policy": "REJECT", "line": "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT", "conditions": [{}, {}]}"#)
        try await shoot("14-rule-text", { _ in RuleEditorView(rule: and, index: 1, types: Fixtures.ruleTypes) }, model: { self.model(.connected) })
        try await shoot("15-modules", { _ in NavigationStack { ModulesView() } }, model: { self.model(.connected) })
        try await shoot("15-module", { _ in NavigationStack { ModuleDetail(name: "Work") } }, model: { self.model(.connected) })
        try await shoot("18-data-usage", { _ in NavigationStack { DataUsageView() } }, model: { self.model(.connected) })
        try await shoot("18-data-usage-by-line", { _ in NavigationStack { DataUsageView(by: "line") } }, model: { self.model(.usageByLine) })
        // Long names that differ only at the end (V2EX #346): whole in the
        // lists; Home's card cuts the middle.
        try await shoot("21-long-names-home", { _ in ContentView() }, model: { self.model(.longNames) })
        try await shoot("22-long-names-lines", { _ in ContentView() }, model: { self.model(.longNames, tab: .lines) })
        UserDefaults.standard.set("card", forKey: "linker.loc.view")
        try await shoot("23-long-names-cards", { _ in ContentView() }, model: { self.model(.longNames, tab: .lines) })
        UserDefaults.standard.removeObject(forKey: "linker.loc.view")
        try await shoot("24-long-names-group", { _ in NavigationStack { GroupView(name: "Proxy") } }, model: { self.model(.longNames) })
        // The README hero's Chinese phones (scripts/readme-hero.py).
        Words.useLanguage("zh-Hans")
        try await shoot("31-zh-home-connected", { _ in ContentView() }, model: { self.model(.connected) })
        try await shoot("32-zh-check", { _ in NavigationStack { LinkerCheckView(result: Fixtures.check("network")) } }, model: { self.model(.connected) })
        try await shoot("32-zh-data-usage", { _ in NavigationStack { DataUsageView() } }, model: { self.model(.connected) })
        // Text must fit in every language, on the SE and on a normal phone.
        for (lang, tag) in [(nil, "en"), ("zh-Hans", "zh"), ("ru", "ru")] as [(String?, String)] {
            Words.useLanguage(lang)
            try await shoot("41-se-home-rule-\(tag)", size: small, { _ in ContentView() }, model: { self.model(.switched) })
            try await shoot("42-se-home-global-\(tag)", size: small, { _ in ContentView() }, model: { self.model(.global) })
            try await shoot("43-se-home-direct-\(tag)", size: small, { _ in ContentView() }, model: { self.model(.direct) })
            try await shoot("44-se-home-off-\(tag)", size: small, { _ in ContentView() }, model: { self.model(.off) })
            try await shoot("45-se-group-switched-\(tag)", size: small, { _ in NavigationStack { GroupView(name: "Auto") } }, model: { self.model(.switched) })
            try await shoot("46-home-rule-\(tag)", { _ in ContentView() }, model: { self.model(.switched) })
            try await shoot("47-home-global-\(tag)", { _ in ContentView() }, model: { self.model(.global) })
            try await shoot("48-home-direct-\(tag)", { _ in ContentView() }, model: { self.model(.direct) })
            try await shoot("49-group-switched-\(tag)", { _ in NavigationStack { GroupView(name: "Auto") } }, model: { self.model(.switched) })
        }
        // Russian words are the longest: the other main screens too.
        Words.useLanguage("ru")
        try await shoot("51-se-lines-ru", size: small, { _ in ContentView() }, model: { self.model(.connected, tab: .lines) })
        try await shoot("52-se-sites-ru", size: small, { _ in ContentView() }, model: { self.model(.connected, tab: .sites) })
        try await shoot("53-se-settings-ru", size: small, { _ in ContentView() }, model: { self.model(.connected, tab: .settings) })
        try await shoot("54-se-subscriptions-ru", size: small, { _ in NavigationStack { SubscriptionsView() } }, model: { self.model(.connected) })
        try await shoot("55-se-policy-groups-ru", size: small, { _ in NavigationStack { PolicyGroupsView() } }, model: { self.model(.connected) })
        try await shoot("56-se-check-ru", size: small, { _ in NavigationStack { LinkerCheckView(result: Fixtures.check("line")) } }, model: { self.model(.connected) })
        try await shoot("56-se-data-usage-ru", size: small, { _ in NavigationStack { DataUsageView() } }, model: { self.model(.connected) })
        try await shoot("57-se-home-alert-ru", size: small, { _ in ContentView() }, model: { self.model(.alert) })
        try await shoot("58-se-requests-ru", size: small, { _ in NavigationStack { RequestsView() } }, model: { self.model(.connected) })
        UserDefaults.standard.set("sites", forKey: "linker.req.view")
        try await shoot("58-se-requests-by-site-ru", size: small, { _ in NavigationStack { RequestsView() } }, model: { self.model(.connected) })
        UserDefaults.standard.removeObject(forKey: "linker.req.view")
        try await shoot("58-se-request-temporary-ru", size: small, { _ in self.request("github.com") }, model: { self.model(.connected) })
        try await shoot("59-se-add-subscription-ru", size: small, { _ in AddSubscriptionView() }, model: { self.model(.connected) })
        try await shoot("60-se-assistant-setup-ru", size: small, { _ in NavigationStack { AssistantView(chat: self.chat(ready: false)) } }, model: { self.model(.connected) })
        Words.useLanguage(nil)
        try await shoot("15-add-subscription", { _ in AddSubscriptionView() }, model: { self.model(.connected) })
        try await shoot("16-add-lines", { _ in PasteLinesView() }, model: { self.model(.connected) })
        try await shoot("17-scan-qr", { _ in ScanQRView { _ in } }, model: { self.model(.connected) })
        try await shoot("18-assistant-setup", { _ in NavigationStack { AssistantView(chat: self.chat(ready: false)) } }, model: { self.model(.connected) })
        try await shoot("19-assistant-chat", { _ in NavigationStack { AssistantView(chat: self.chat(ready: true)) } }, model: { self.model(.connected) })
        try await shoot("20-assistant-applied", { _ in NavigationStack { AssistantView(chat: self.chat(ready: true, applied: true)) } }, model: { self.model(.connected) })
    }
}
