import Foundation
import Network
import SwiftUI
import WidgetKit

/// The app's state: what the daemon reports, refreshed while the app is in
/// the foreground, and the actions the screens take.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var status: Status?
    @Published private(set) var traffic: Traffic?
    @Published private(set) var requests: [RequestEntry] = []
    @Published private(set) var delays: [String: Delay] = [:]
    /// The lines (and groups) a speed test is measuring now; their rows show
    /// a spinner in place of the last result, and the test buttons wait.
    @Published private(set) var testing: Set<String> = []
    /// An action runs (adding a line, updating a subscription, ...).
    @Published private(set) var busy = false
    private var actions = 0 { didSet { busy = actions > 0 } }
    /// Linker is being turned on or off. It has its own mark, so it works
    /// while another action runs, and only its own button spins.
    @Published private(set) var switching = false
    @Published var errorMessage: String?
    @Published private(set) var subscriptions: [SubscriptionInfo]? {
        // Overrides name subscriptions: read them again with the list.
        didSet {
            loadOverrides()
            noteTroubles()
        }
    }
    /// The subscription troubles seen in Settings (SubscriptionTroubles).
    @Published private var seenTroubles = Set(UserDefaults.standard.stringArray(forKey: SubscriptionTroubles.key) ?? [])
    /// Where they are kept; nil keeps nothing (the screenshot tests).
    private var defaults: UserDefaults? = .standard
    /// Nodes by name, for the policy groups' member subtitles.
    @Published private(set) var nodes: [String: NodeBrief] = [:]
    /// Where each line's real exit is, as Linker measured it.
    @Published private(set) var regions: [String: RegionInfo] = [:]
    @Published private(set) var rules: [RuleInfo]?
    /// Rules overrides add, with where they go (GET /v1/rules).
    @Published private(set) var ruleOverrides: [OverrideRuleInfo] = []
    /// The overrides, read only (edited in Linker on a computer).
    @Published private(set) var overrides: [OverrideInfo]?
    @Published private(set) var modules: [ModuleInfo]?
    /// Modules being switched, and to what: their switch shows it already.
    @Published private(set) var switchingModules: [String: Bool] = [:]
    /// Whether Linker tells about subscriptions with a problem; nil until
    /// read (SubscriptionNotesToggle).
    @Published private(set) var subscriptionNotes: Bool?
    /// Routing by site and service (Sites & services).
    @Published private(set) var sites: SitesInfo?
    /// The rules that end by themselves, for a request's details.
    @Published private(set) var temporary: [TempRuleInfo] = []
    /// Data usage: per day and month, and the series of the chosen range.
    @Published private(set) var usage: UsageInfo?
    @Published private(set) var usageSeries: UsageSeries?
    /// A short confirmation, shown for a moment (ContentView).
    @Published var notice: String? {
        // A new text drops the button of the one before.
        didSet { if noticeAction?.text != notice { noticeAction = nil } }
    }
    /// The notice's button (Undo), while that notice shows.
    @Published private(set) var noticeAction: NoticeAction?
    /// Why a page's data did not load, by page (sites, subscriptions,
    /// rules, modules): the page shows it with Try again (PageLoad).
    @Published private(set) var loadErrors: [String: String] = [:]
    /// The tab on screen (Home's line card opens Lines).
    @Published var tab: AppTab = .home {
        didSet { noteTroubles() }
    }
    /// An accent colour chosen here, shown while it is saved and until the
    /// status says the same (the desktop's chooseAccent does the same).
    @Published private var pendingAccent: AccentChoice?
    private var savingAccent = false

    private var client: LinkerClient?
    private var timer: Timer?
    private var ticks = 0
    /// Tells Linker when the network changes (it does not poll on phones).
    private let pathMonitor = NWPathMonitor()

    /// The group a beginner's "line" choice controls: the first select
    /// group that is not an app's own (web/src/simple.ts mainGroup).
    var mainGroup: GroupState? { Self.mainGroup(in: status) }

    nonisolated static func mainGroup(in status: Status?) -> GroupState? {
        status?.groups?.first { $0.type == "select" && !$0.name.hasPrefix("App: ") }
    }

    /// A group that picks its line by itself: url-test, or smart (Linker's
    /// "Auto" that picks per destination). simple.ts isAutoGroup.
    nonisolated static func isAutoGroup(_ name: String, in status: Status?) -> Bool {
        guard let g = status?.groups?.first(where: { $0.name == name }) else { return false }
        return g.type == "url-test" || g.type == "smart"
    }

    /// The main group's automatic member ("Auto"), if it has one.
    var autoMember: String? {
        guard let g = mainGroup else { return nil }
        return g.members.first { Self.isAutoGroup($0, in: status) }
    }

    /// There are groups, but none to choose a line in: the main group was
    /// made automatic. Adding an automatic group brings it back
    /// (simple.ts lostMainGroup).
    var lostMainGroup: Bool {
        guard mainGroup == nil, let groups = status?.groups else { return false }
        return groups.contains { g in
            !g.name.hasPrefix("App: ") && g.members.contains { $0 != "DIRECT" && $0 != "REJECT" }
        }
    }

    /// Subscriptions that need a look, as the desktop's dot in the sidebar
    /// (web/src/subs.ts): a plan alert, or updates that keep failing.
    var subscriptionTroubles: Int {
        (subscriptions ?? []).filter { !SubscriptionTroubles.of($0).isEmpty }.count
    }

    /// Those not seen yet: the Settings tab's badge.
    var unseenTroubles: Int {
        SubscriptionTroubles.unseen(in: subscriptions ?? [], seen: seenTroubles)
    }

    /// Settings open: every trouble is seen. Else forgets those that are gone.
    private func noteTroubles() {
        guard let subscriptions else { return }
        let seen = SubscriptionTroubles.seen(seenTroubles, in: subscriptions, looking: tab == .settings)
        guard seen != seenTroubles else { return }
        seenTroubles = seen
        defaults?.set(seen.sorted(), forKey: SubscriptionTroubles.key)
    }

    var running: Bool { status?.running ?? false }

    /// UserDefaults key: the last accent Linker reported, only to paint
    /// the right colour before the first status arrives.
    static let accentKey = "linker.accent"

    /// The accent colour: Linker's setting (status.accent), shared with
    /// the desktop app; until the first status, the one seen last time.
    var accent: AccentChoice {
        if let pendingAccent { return pendingAccent }
        if let a = status?.accent, let choice = AccentChoice(rawValue: a) { return choice }
        return AccentChoice(rawValue: UserDefaults.standard.string(forKey: Self.accentKey) ?? "") ?? .mist
    }

    /// Paints the accent at once and saves it in Linker's settings; on
    /// failure the colour Linker has comes back.
    func setAccent(_ choice: AccentChoice) {
        guard let client, choice != accent else { return }
        pendingAccent = choice
        savingAccent = true
        Task {
            do {
                _ = try await Task.detached { try client.patch("/v1/settings", AccentPatch(accent: choice.rawValue)) }.value
                UserDefaults.standard.set(choice.rawValue, forKey: Self.accentKey)
            } catch {
                pendingAccent = nil
                errorMessage = error.localizedDescription
            }
            savingAccent = false
            refresh()
        }
    }

    func open() {
        guard client == nil else { return }
        Task {
            do {
                let opened = try await Task.detached { try LinkerClient.shared() }.value
                client = opened
                pathMonitor.pathUpdateHandler = { _ in opened.networkChanged() }
                pathMonitor.start(queue: DispatchQueue(label: "dev.linker.ios.path"))
                refresh()
                // For the Settings tab's badge (unseenTroubles).
                loadSubscriptions()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Polls status and traffic once a second while the app is active, and
    /// the subscriptions every 30 seconds: Linker updates them by itself, so
    /// a trouble can come or go while the app is open.
    func setActive(_ active: Bool) {
        timer?.invalidate()
        timer = nil
        guard active else { return }
        open()
        // Coming back: plans and failed updates may have changed meanwhile.
        if client != nil { loadSubscriptions() }
        ticks = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        refresh()
        ticks += 1
        // Not during an action: it brings the list itself.
        if ticks % 30 == 0, !busy { loadSubscriptions() }
    }

    func refresh() {
        guard let client else { return }
        Task {
            let result: (Status, Traffic)? = await background {
                (try client.get("/v1/status", as: Status.self), try client.get("/v1/traffic", as: Traffic.self))
            }
            if let result {
                status = result.0
                traffic = result.1
                if let a = result.0.accent, AccentChoice(rawValue: a) != nil {
                    if !savingAccent, pendingAccent?.rawValue == a { pendingAccent = nil }
                    if pendingAccent == nil { UserDefaults.standard.set(a, forKey: Self.accentKey) }
                }
                publishWidgetState()
            }
        }
    }

    private var widgetState: WidgetState?

    /// Tells the widgets and the Control Center control what changed: on or
    /// off, the line Home shows, the mode.
    private func publishWidgetState() {
        guard let status else { return }
        let state = WidgetState(status: status)
        guard state != widgetState else { return }
        widgetState = state
        state.publish()
    }

    /// The open and recent closed requests (the last 1000, as on the
    /// desktop). Polled by the Requests page, so it does not mark the app
    /// busy or report errors.
    func loadRequests() {
        guard let client else { return }
        Task {
            if let list: RequestList = await background({ try client.get("/v1/requests?limit=1000", as: RequestList.self) }) {
                requests = list.requests
            }
        }
    }

    // MARK: Rules (web/src/pages/Rules.tsx)

    func loadRules() {
        load("rules", "/v1/rules", as: RuleList.self) { model, list in model.show(list) }
    }

    private func show(_ list: RuleList) {
        rules = list.rules
        ruleOverrides = list.overrides ?? []
    }

    func ruleTypes() async -> RuleTypes? {
        guard let client else { return nil }
        return await background { try client.get("/v1/rules/types", as: RuleTypes.self) }
    }

    /// Whether a rule is valid; not when Linker cannot say, with the reason.
    func checkRule(_ line: String, at index: Int?) async -> RuleCheckResult {
        guard let client else { return RuleCheckResult(ok: false) }
        do {
            return try await Task.detached {
                try client.post("/v1/rules/check", RuleCheckRequest(rule: line, index: index), as: RuleCheckResult.self)
            }.value
        } catch {
            return RuleCheckResult(ok: false, error: error.localizedDescription)
        }
    }

    /// Replaces the rule at index, or adds a new one (index nil) at the top
    /// or before the final rule.
    func saveRule(_ line: String, at index: Int?, top: Bool, done: @escaping @MainActor () -> Void) {
        changeRules({ client in
            if let index { return try client.post("/v1/rules/update", RuleUpdateRequest(index: index, rule: line)) }
            return try client.post("/v1/rules/add", RuleAddRequest(rule: line, position: top ? 0 : -1))
        }, done: done)
    }

    /// The list shows the new order at once.
    func moveRule(from: Int, to: Int) {
        guard !busy, var moved = rules, moved.indices.contains(from), moved.indices.contains(to) else { return }
        moved.insert(moved.remove(at: from), at: to)
        rules = moved
        changeRules { client in try client.post("/v1/rules/move", RuleMoveRequest(from: from, to: to)) }
    }

    func removeRule(at index: Int) {
        guard !busy else { return }
        changeRules { client in try client.post("/v1/rules/remove", RuleRemoveRequest(index: index)) }
    }

    /// Changes the rules and reads them again, also after a failure: the
    /// next change goes by their places.
    private func changeRules(_ work: @escaping (LinkerClient) throws -> Change, done: @escaping @MainActor () -> Void = {}) {
        guard let client else { return }
        perform({
            let ch = try work(client)
            let list = try client.get("/v1/rules", as: RuleList.self)
            return { model in
                model.show(list)
                model.notice = ch.text
                done()
            }
        }, after: { model in
            if model.errorMessage != nil { model.loadRules() }
        })
    }

    /// The overrides, with the subscriptions (Subscriptions screen).
    func loadOverrides() {
        guard let client else { return }
        Task {
            if let list: OverrideList = await background({ try client.get("/v1/overrides", as: OverrideList.self) }) {
                overrides = list.overrides
            }
        }
    }

    func loadModules() {
        load("modules", "/v1/modules", as: ModuleList.self) { model, list in model.modules = list.modules }
    }

    /// Turns a module on or off; one that cannot be switched goes back.
    func setModule(_ name: String, on: Bool) {
        guard let client, switchingModules[name] == nil else { return }
        switchingModules[name] = on
        perform({
            let ch = try client.post(on ? "/v1/modules/enable" : "/v1/modules/disable", NameRequest(name: name))
            let list = try client.get("/v1/modules", as: ModuleList.self)
            return { model in
                model.modules = list.modules
                model.notice = ch.text
            }
        }, after: { $0.switchingModules[name] = nil })
    }

    func closeConnection(_ id: String) {
        perform { client in
            let ch = try client.post("/v1/connections/close", CloseRequest(id: id))
            return { model in
                model.notice = ch.text
                model.loadRequests()
            }
        }
    }

    // MARK: Actions

    /// Turns Linker on or off. A second tap while it does so is ignored.
    @discardableResult
    func toggle(post: ((String) throws -> Void)? = nil) -> Task<Void, Never>? {
        guard !switching else { return nil }
        let path = running ? "/v1/core/stop" : "/v1/core/start"
        let send: () throws -> Void
        if let post {
            send = { try post(path) }
        } else if let client {
            send = { try client.post(path, Empty()) }
        } else {
            return nil
        }
        switching = true
        return perform({ try send(); return nil }, after: { $0.switching = false })
    }

    func setMode(_ mode: String) {
        perform { client in
            try client.post("/v1/mode", ModeRequest(mode: mode))
            return nil
        }
    }

    func select(group: String, member: String) {
        perform { client in
            try client.post("/v1/groups/select", SelectRequest(group: group, member: member))
            return nil
        }
    }

    func loadNodes() {
        guard let client else { return }
        Task {
            if let list: NodeList = await background({ try client.get("/v1/nodes", as: NodeList.self) }) {
                nodes = Dictionary(list.nodes.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            }
        }
    }

    @discardableResult
    func test(group: String) -> Task<Void, Never>? {
        let members = status?.groups?.first(where: { $0.name == group })?.members ?? []
        return runTest(TestRequest(group: group), marking: [group] + members)
    }

    /// Tests these lines (the ones the Lines page shows).
    @discardableResult
    func test(names: [String]) -> Task<Void, Never>? {
        guard !names.isEmpty else { return nil }
        return runTest(TestRequest(names: names), marking: names)
    }

    /// Whether a test is measuring any of these lines now.
    func isTesting(_ names: [String]) -> Bool {
        names.contains { testing.contains($0) }
    }

    /// Runs a speed test without marking the whole app busy: the lines it
    /// measures are marked until the answer comes (the API answers once,
    /// with every result), then their results replace the old ones. A
    /// failure is shown, and the marks are cleared either way.
    @discardableResult
    func runTest(_ request: TestRequest, marking names: [String], post: ((TestRequest) throws -> TestResult)? = nil) -> Task<Void, Never>? {
        let client = client
        let send: (TestRequest) throws -> TestResult
        if let post {
            send = post
        } else if let client {
            send = { try client.post("/v1/test", $0, as: TestResult.self) }
        } else {
            return nil
        }
        let names = names.filter { !testing.contains($0) }
        guard !names.isEmpty else { return nil }
        testing.formUnion(names)
        return Task {
            do {
                let result = try await Task.detached { try send(request) }.value
                let now = ISO8601DateFormatter().string(from: .now)
                for var d in result.results {
                    d.at = d.at ?? now
                    delays[d.name] = d
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            testing.subtract(names)
            // Groups may choose again from the results (as after any action).
            if client != nil { refresh() }
        }
    }

    /// The last test of every line, kept across restarts; results already
    /// here (from tests this session) stay.
    func loadDelays() {
        guard let client else { return }
        Task {
            if let cache: DelayCache = await background({ try client.get("/v1/delays?max_age=0", as: DelayCache.self) }) {
                for (name, c) in cache.delays where delays[name] == nil {
                    delays[name] = Delay(name: name, ms: c.ms, error: c.error, at: c.at, errorCode: c.errorCode)
                }
            }
        }
    }

    func loadRegions() {
        guard let client else { return }
        Task {
            if let r: [String: RegionInfo] = await background({ try client.get("/v1/regions", as: [String: RegionInfo].self) }) {
                regions = r
            }
        }
    }

    /// Chooses a line in the main group: "Now using Japan", with Undo
    /// back to the line before (the desktop's Lines page does the same).
    func choose(_ member: String) {
        guard let group = mainGroup, group.selected != member else { return }
        let name = group.name
        let before = group.selected
        let canUndo = !before.isEmpty && group.members.contains(before)
        let text = Words.ui("loc.switched", ["place": placeName(member)])
        perform { client in
            try client.post("/v1/groups/select", SelectRequest(group: name, member: member))
            return { model in
                guard canUndo else {
                    model.notice = text
                    return
                }
                model.announce(text, action: Words.ui("ovr.undo")) { [weak model] in
                    model?.undoChoice(group: name, chosen: member, before: before)
                }
            }
        }
    }

    /// Back to the line chosen before, unless the group has moved on since
    /// (another choice here, a widget, Shortcuts): then that one stands.
    private func undoChoice(group: String, chosen: String, before: String) {
        let back = Words.ui("loc.undone", ["place": placeName(before)])
        let stale = Words.ui("loc.undoStale")
        perform { client in
            let now = try client.get("/v1/status", as: Status.self)
            let selected = now.groups?.first { $0.name == group }?.selected
            if selected != chosen {
                return { model in model.notice = stale }
            }
            try client.post("/v1/groups/select", SelectRequest(group: group, member: before))
            return { model in model.notice = back }
        }
    }

    /// A member as a place: Auto, or where the line is ("Japan").
    private func placeName(_ member: String) -> String {
        if Self.isAutoGroup(member, in: status) { return Words.ui("home.auto") }
        let r = regions[member]
        return placeOf(member, country: r?.country, city: r?.city).place
    }

    /// Which rule and line a site would use, worked out from the rules as
    /// they are now (the desktop's "Where does it go?").
    func explain(_ host: String, then show: @escaping @MainActor (Explanation) -> Void) {
        let request = ExplainRequest(host: host)
        perform { client in
            let ex = try client.post("/v1/route/explain", request, as: Explanation.self)
            return { _ in show(ex) }
        }
    }

    /// Adds an automatic group (fastest line) to the main group; when the
    /// main group was made automatic itself, this brings it and the lines
    /// back (POST /v1/groups/add-auto, as the desktop's Lines page).
    func addAutoGroup() {
        let lost = lostMainGroup
        let request = AddAutoRequest(name: Words.ui("loc.autoName"))
        let added = Words.ui("phone.autoAdded")
        perform { client in
            let ch = try client.post("/v1/groups/add-auto", request)
            return { model in model.notice = lost ? ch.text : added }
        }
    }

    /// Names a line; an empty name removes the nickname.
    func setNickname(_ name: String, _ nickname: String) {
        perform { client in
            let ch = try client.post("/v1/nodes/nickname", NicknameRequest(name: name, nickname: nickname))
            return { model in model.notice = ch.text }
        }
    }

    /// Share links, a base64 list or a Clash/Surge config pasted as text;
    /// says how many lines came in and which one Linker chose, as the
    /// desktop's import dialog does.
    func importText(_ text: String, done: @escaping @MainActor () -> Void = {}) {
        perform { client in
            let result = try client.post("/v1/nodes/import", ImportRequest(text: text), as: ImportResult.self)
            return { model in
                let n = String(result.imported.count)
                if let sel = result.selected {
                    model.notice = Words.ui("imp.doneSelected", ["n": n, "line": model.lineName(sel.member)])
                } else {
                    model.notice = Words.ui("imp.done", ["n": n])
                }
                done()
            }
        }
    }

    /// What the person copied: a subscription address becomes a
    /// subscription, anything else is imported as lines.
    func addFromClipboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            errorMessage = Words.ui("phone.clipboardEmpty")
        } else {
            addText(trimmed)
        }
    }

    /// Copied or scanned text (ScanQRView): a subscription address becomes
    /// a subscription, anything else is imported as lines. done runs once
    /// it worked.
    func addText(_ text: String, name: String = "", done: @escaping @MainActor () -> Void = {}) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = Self.subscriptionURL(trimmed) {
            addSubscription(name: name, url: url, done: done)
        } else {
            importText(trimmed, done: done)
        }
    }

    /// A member as a beginner reads it: an automatic group is "Auto".
    func lineName(_ member: String) -> String {
        Self.lineName(member, in: status)
    }

    nonisolated static func lineName(_ member: String, in status: Status?) -> String {
        isAutoGroup(member, in: status) ? Words.ui("home.auto") : member
    }

    // MARK: Data usage (web/src/pages/Stats.tsx)

    /// The days (for the totals) and months; the series of range (today,
    /// 7d, 30d) by site or line. iOS does not say which app made a connection,
    /// so the site stands in for the desktop's By app.
    func loadUsage(range: String, by: String) {
        load("usage", "/v1/stats?days=31", as: UsageInfo.self) { model, u in model.usage = u }
        load("usageSeries", "/v1/stats/series?by=\(by)&range=\(range)&top=\(by == "site" ? 20 : 10)", as: UsageSeries.self) { model, s in model.usageSeries = s }
    }

    /// Forgets which sites used data, on every day; the page then shows the
    /// range again.
    func clearSiteHistory(range: String) {
        perform { client in
            let ch = try client.post("/v1/stats/sites/clear", ClearSitesRequest())
            return { model in
                model.notice = ch.text
                model.loadUsage(range: range, by: "site")
            }
        }
    }

    // MARK: Sites & services (web/src/pages/Sites.tsx)

    func loadSites() {
        load("sites", "/v1/sites", as: SitesInfo.self) { model, s in model.sites = s }
    }

    /// Routes a kind of site, a site, a rule list or everything else; says
    /// what changed ("AI tools: Fastest"), or done is the message.
    func routeSite(_ request: SiteRouteRequest, notice: String) {
        perform { client in
            try client.post("/v1/sites/route", request)
            let s = try client.get("/v1/sites", as: SitesInfo.self)
            return { model in
                model.sites = s
                model.notice = notice
            }
        }
    }

    func loadTemporary() {
        load("temporary", "/v1/temporary", as: TempRuleList.self) { model, list in model.temporary = list.rules }
    }

    /// Sends one site another way, from a request's details: for good, or
    /// for a while. A choice for good also ends a temporary one, which
    /// would go before it.
    func routeRequestSite(_ site: String, via: String, lasting duration: RouteDuration) {
        let limits = duration.limits()
        let notice = Words.ui("sites.set", ["what": site, "how": routeLabel(via)])
        perform { client in
            try client.post("/v1/sites/route", SiteRouteRequest(domain: site, via: via, for: limits.for, until: limits.until))
            if duration == .always {
                let old = try client.get("/v1/temporary", as: TempRuleList.self).rules
                for r in old where r.subject == "site:\(site)" {
                    try client.post("/v1/temporary/remove", TempChange(id: r.id))
                }
            }
            return try Self.routesRead(client, notice: notice)
        }
    }

    /// Ends a temporary rule now.
    func endTemporary(_ rule: TempRuleInfo) {
        perform { client in
            let ch = try client.post("/v1/temporary/remove", TempChange(id: rule.id))
            return try Self.routesRead(client, notice: ch.text)
        }
    }

    /// Lets a temporary rule last an hour longer.
    func extendTemporary(_ rule: TempRuleInfo) {
        guard let ends = rule.ends else { return }
        let until = ISO8601DateFormatter().string(from: ends.addingTimeInterval(3600))
        perform { client in
            try client.post("/v1/temporary/extend", TempChange(id: rule.id, until: until))
            return try Self.routesRead(client, notice: nil)
        }
    }

    /// The sites and temporary rules as they are after a change.
    nonisolated private static func routesRead(_ client: LinkerClient, notice: String?) throws -> Apply {
        let s = try client.get("/v1/sites", as: SitesInfo.self)
        let t = try client.get("/v1/temporary", as: TempRuleList.self).rules
        return { model in
            model.sites = s
            model.temporary = t
            if let notice { model.notice = notice }
        }
    }

    /// Subscribes to a rule list (Surge, Clash or sing-box); it goes
    /// through the Home choice until routed otherwise, as on the desktop.
    func addRuleList(_ url: String, done: @escaping @MainActor () -> Void) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        perform { client in
            try client.post("/v1/rulelists", RuleListAdd(url: u, via: "proxy"))
            let s = try client.get("/v1/sites", as: SitesInfo.self)
            return { model in
                model.sites = s
                model.notice = Words.ui("sites.listAdded")
                done()
            }
        }
    }

    func updateRuleList(_ name: String) {
        perform { client in
            let results = try client.post("/v1/rulelists/update", NamesRequest(names: [name]), as: [RuleListUpdateResult].self)
            let s = try client.get("/v1/sites", as: SitesInfo.self)
            return { model in
                model.sites = s
                if let error = results.first?.error, !error.isEmpty {
                    model.errorMessage = Words.ui("sites.listError", ["error": error])
                } else {
                    model.notice = Words.ui("sites.listUpdated", ["what": name])
                }
            }
        }
    }

    func removeRuleList(_ name: String) {
        perform { client in
            try client.post("/v1/rulelists/remove", NamesRequest(names: [name]))
            let s = try client.get("/v1/sites", as: SitesInfo.self)
            return { model in
                model.sites = s
                model.notice = Words.ui("sites.removed", ["what": name])
            }
        }
    }

    // MARK: Subscriptions (web/src/pages/Subscriptions.tsx)

    func loadSubscriptions() {
        load("subscriptions", "/v1/subscriptions", as: [SubscriptionInfo].self) { model, list in model.subscriptions = list }
    }

    func loadSubscriptionNotes() {
        load("notifications", "/v1/notifications", as: NotificationSwitches.self) { model, n in
            model.subscriptionNotes = n.settings["subscription"] ?? true
        }
    }

    /// The switch moves at once and goes back when the change fails.
    func setSubscriptionNotes(_ on: Bool) {
        guard let client else { return }
        subscriptionNotes = on
        perform({
            let body = NotificationSwitches(settings: ["subscription": on])
            _ = try client.patch("/v1/notifications", body, as: NotificationSwitches.self)
            return nil
        }, after: { $0.loadSubscriptionNotes() })
    }

    /// Adds and fetches a subscription. Its lines join the main group, it
    /// updates every 12 hours, and it is named after its host by default:
    /// as on the desktop.
    func addSubscription(name: String, url: String, done: @escaping @MainActor () -> Void) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = name.trimmingCharacters(in: .whitespaces)
        let n = named.isEmpty ? Self.subscriptionName(trimmed) ?? Words.ui("sub.defaultName") : named
        let group = mainGroup?.name ?? "Proxy"
        perform { client in
            let ch = try client.post("/v1/subscriptions/add", SubscriptionAdd(name: n, url: trimmed, group: group, interval: "12h", update: true))
            let list = try client.get("/v1/subscriptions", as: [SubscriptionInfo].self)
            return { model in
                model.subscriptions = list
                if let sel = ch.selected {
                    model.notice = Words.ui("sub.addedSelected", ["name": n, "line": model.lineName(sel.member)])
                } else {
                    model.notice = Words.ui("sub.addedToast", ["name": n])
                }
                done()
            }
        }
    }

    /// Updates the named subscriptions, or all; says how each went.
    func updateSubscriptions(_ name: String? = nil) {
        perform { client in
            let results = try client.post("/v1/subscriptions/update", NamesRequest(names: name.map { [$0] }), as: [SubscriptionUpdateResult].self)
            let list = try client.get("/v1/subscriptions", as: [SubscriptionInfo].self)
            return { model in
                model.subscriptions = list
                let lines = results.map { r -> String in
                    if let error = r.error, !error.isEmpty {
                        // The reason and its next step, as a failed add shows them.
                        guard let known = Words.reason(r.errorCode, r.errorArgs) else { return "\(r.name): \(error)" }
                        let hint = known.hint.map { $0.isEmpty ? "" : "\n\($0)" } ?? ""
                        return "\(r.name): \(known.text)\(hint)"
                    }
                    return Words.ui("sub.nodesResult", ["name": r.name, "n": String(r.nodes)])
                }
                if results.contains(where: { !($0.error ?? "").isEmpty }) {
                    model.errorMessage = lines.joined(separator: "\n")
                } else {
                    model.notice = lines.joined(separator: "\n")
                }
            }
        }
    }

    /// Deletes a subscription (asked first: SubscriptionsView), with Undo.
    func removeSubscription(_ name: String) {
        perform { client in
            let ch = try client.post("/v1/subscriptions/remove", NamesRequest(names: [name]))
            let list = try client.get("/v1/subscriptions", as: [SubscriptionInfo].self)
            return { model in
                model.subscriptions = list
                model.offerUndo(ch, back: Words.ui("phone.subBack", ["name": name]))
            }
        }
    }

    /// The change's text, with Undo when Linker saved a recovery point just
    /// before it. Undo restores that point only while nothing changed since,
    /// so it never also undoes a later change (the desktop's useUndoToast).
    func offerUndo(_ ch: Change, back: String) {
        guard let id = ch.backupId, !id.isEmpty else {
            notice = ch.text
            return
        }
        let revision = ch.revision
        announce(ch.text, action: Words.ui("ovr.undo")) { [weak self] in
            self?.restore(id, revision: revision, back: back)
        }
    }

    private func restore(_ id: String, revision: String?, back: String) {
        let changed = Words.ui("phone.undoChanged")
        let failed = Words.ui("phone.subUndoFailed")
        perform { client in
            let source = RestoreSource(backupId: id, expectRevision: revision)
            let preview: RestorePreview
            do {
                preview = try client.post("/v1/profile/restore/preview", source, as: RestorePreview.self)
            } catch let e as APIError where e.error == "conflict" {
                throw APIError(error: e.error, message: changed)
            }
            guard preview.canApply else { throw APIError(error: "invalid", message: failed) }
            try client.post("/v1/profile/restore", RestoreApply(previewId: preview.previewId))
            let list = try client.get("/v1/subscriptions", as: [SubscriptionInfo].self)
            return { model in
                model.subscriptions = list
                model.notice = back
            }
        }
    }

    /// Shows text with a button (Undo) for a few seconds.
    func announce(_ text: String, action label: String, run: @escaping @MainActor () -> Void) {
        notice = text
        noticeAction = NoticeAction(text: text, label: label, run: run)
    }

    /// text when it is one http(s) address without a password in it: a
    /// subscription, not a line (web/src/components/dialogs.tsx).
    static func subscriptionURL(_ text: String) -> String? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.range(of: #"^https?://\S+$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              s.range(of: #"^https?://[^/@\s]+:[^/@\s]+@"#, options: [.regularExpression, .caseInsensitive]) == nil
        else { return nil }
        return s
    }

    /// The host of a subscription URL, without www.: its default name.
    static func subscriptionName(_ url: String) -> String? {
        guard let host = URL(string: url)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Plumbing

    /// An update to the model, made on the main thread.
    typealias Apply = @MainActor (AppModel) -> Void

    /// Runs work off the main thread; its result (an update to apply on the
    /// main thread) or error lands on the model, then status refreshes.
    private func perform(_ work: @escaping (LinkerClient) throws -> Apply?) {
        guard let client else { return }
        perform({ try work(client) })
    }

    /// The same for work that has what it needs; after runs either way.
    @discardableResult
    private func perform(_ work: @escaping () throws -> Apply?, after: Apply? = nil) -> Task<Void, Never> {
        actions += 1
        return Task {
            do {
                let apply = try await Task.detached { try work() }.value
                apply?(self)
            } catch {
                errorMessage = error.localizedDescription
            }
            actions -= 1
            after?(self)
            refresh()
        }
    }

    /// Reads a page's data without marking the app busy; a failure is kept
    /// in loadErrors for the page to show, and cleared by the next success.
    private func load<T: Decodable>(_ key: String, _ path: String, as type: T.Type, apply: @escaping @MainActor (AppModel, T) -> Void) {
        guard let client else { return }
        Task {
            do {
                let value = try await Task.detached { try client.get(path, as: T.self) }.value
                loadErrors[key] = nil
                apply(self, value)
            } catch {
                loadErrors[key] = error.localizedDescription
            }
        }
    }

    private func background<T>(_ work: @escaping () throws -> T) async -> T? {
        try? await Task.detached { try work() }.value
    }
}

#if DEBUG
extension AppModel {
    /// For the screenshot tests (ios/Screenshots): shows fixture data as if
    /// Linker had reported it. No Linker is opened, so the screens' loads
    /// do nothing and the fixture stays.
    func useFixture(status: Status?, traffic: Traffic? = nil, delays: [String: Delay] = [:], regions: [String: RegionInfo] = [:],
                    nodes: [String: NodeBrief] = [:], subscriptions: [SubscriptionInfo]? = nil, requests: [RequestEntry] = [],
                    sites: SitesInfo? = nil, temporary: [TempRuleInfo] = [], rules: [RuleInfo]? = nil, modules: [ModuleInfo]? = nil,
                    usage: UsageInfo? = nil, usageSeries: UsageSeries? = nil, tab: AppTab = .home, testing: Set<String> = [],
                    defaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.seenTroubles = Set(defaults?.stringArray(forKey: SubscriptionTroubles.key) ?? [])
        self.status = status
        self.testing = testing
        self.traffic = traffic
        self.delays = delays
        self.regions = regions
        self.nodes = nodes
        self.subscriptions = subscriptions
        self.overrides = []
        self.requests = requests
        self.sites = sites
        self.temporary = temporary
        self.rules = rules
        self.modules = modules
        self.usage = usage
        self.usageSeries = usageSeries
        self.tab = tab
        self.notice = nil
        self.errorMessage = nil
    }

    /// As if another action were running.
    func useBusyFixture() { actions += 1 }
}
#endif

/// A toast's button, such as Undo, for the notice text it came with.
struct NoticeAction {
    let text: String
    let label: String
    let run: @MainActor () -> Void
}

/// The tabs (ContentView).
enum AppTab: Hashable {
    case home, lines, sites, settings
}

extension WidgetState {
    /// What the widgets show for this status: on or off, the line Home
    /// shows (the main group's), the mode.
    init(status: Status) {
        let main = AppModel.mainGroup(in: status)
        self.init(on: status.running, line: main.map { AppModel.lineName($0.now ?? $0.selected, in: status) }, mode: status.mode)
    }

    /// Writes widget.json and has the widgets and controls read it again.
    func publish() {
        write()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
    }
}
