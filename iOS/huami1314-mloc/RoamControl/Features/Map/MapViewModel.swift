import MapKit
import Observation
import SwiftUI

@MainActor
@Observable
final class MapViewModel: NSObject, MKLocalSearchCompleterDelegate {
    var searchQuery = ""
    var searchSuggestions: [MapSearchSuggestion] = []
    /// 「全球」搜索模式：开启后点搜索走中转 Worker（Nominatim），搜境外地点。
    var isGlobalSearch = false
    /// 等待系统翻译的中文词；HomeView 的 translationTask 监听它执行翻译。
    private(set) var pendingTranslationText: String?
    var selectedLocation: LocationTarget?
    var isSearching = false
    var isFindingRealLocation = false
    /// 最近一次定到的真实位置，已换成地图坐标；开始模拟时清空，免得把模拟位置当成真实位置。
    private(set) var realLocationCoordinate: CLLocationCoordinate2D?
    var errorMessage: String?
    var cameraPosition: MapCameraPosition

    @ObservationIgnored
    private let searchCompleter = MKLocalSearchCompleter()
    @ObservationIgnored
    private let locationManager = CLLocationManager()
    @ObservationIgnored
    private var recenterOnNextRealLocation = false
    @ObservationIgnored
    private var locationRequestStartedAt: Date?
    @ObservationIgnored
    private var locationTimeout: Task<Void, Never>?
    @ObservationIgnored
    private var shouldReportLocationErrors = false
    @ObservationIgnored
    private var lastRealLocation: CLLocation?
    @ObservationIgnored
    private var isRealLocationCacheTrusted = true
    @ObservationIgnored
    private var requiresFreshRealLocation = false
    @ObservationIgnored
    private var translationContinuation: CheckedContinuation<String?, Never>?

    override init() {
        cameraPosition = .automatic
        super.init()
        searchCompleter.delegate = self
        searchCompleter.resultTypes = [.address, .pointOfInterest, .query]
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
    }

    var isShowingSuggestions: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !searchSuggestions.isEmpty
    }

    func updateSearchQuery(_ query: String) {
        searchQuery = query
        errorMessage = nil

        // 全球模式不做实时补全：每次输入都请求 Worker 太频繁，改为点「搜索」时才查。
        if isGlobalSearch {
            searchSuggestions = []
            searchCompleter.queryFragment = ""
            return
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch coordinateInput(from: trimmedQuery) {
        case .coordinate, .invalid:
            searchSuggestions = []
            searchCompleter.queryFragment = ""
            return
        case .notCoordinates:
            break
        }

        guard trimmedQuery.count >= 2 else {
            searchSuggestions = []
            return
        }

        searchCompleter.queryFragment = trimmedQuery
    }

    /// 切换「全球」搜索模式。切换后清掉当前结果，避免国内外混在一起。
    func toggleGlobalSearch() {
        isGlobalSearch.toggle()
        searchSuggestions = []
        errorMessage = nil
        searchCompleter.queryFragment = ""
    }

    func selectDroppedPin(at coordinate: CLLocationCoordinate2D) async {
        await selectCoordinate(
            coordinate,
            // 查不到地名就退回坐标：比一个「地图图钉」占位名有用。
            fallbackName: Self.coordinateText(coordinate),
            fallbackDescription: "从地图选择",
            recenter: false
        )
    }

    func search() async {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return }

        switch coordinateInput(from: trimmedQuery) {
        case .coordinate(let coordinate):
            isSearching = true
            errorMessage = nil
            resetSearchField()
            await selectCoordinate(
                coordinate,
                fallbackName: "手动输入的位置",
                fallbackDescription: "通过坐标输入",
                recenter: true
            )
            isSearching = false
            return
        case .invalid:
            searchSuggestions = []
            errorMessage = "请输入 −90 到 90 之间的纬度，以及 −180 到 180 之间的经度。"
            return
        case .notCoordinates:
            break
        }

        if isGlobalSearch {
            await globalSearch(for: trimmedQuery)
        } else {
            await performSearch(for: trimmedQuery)
        }
    }

    func selectSuggestion(_ suggestion: MapSearchSuggestion) async {
        searchQuery = suggestion.title
        searchSuggestions = []

        // 全球结果已带坐标（搜索时已把 Nominatim 的 WGS-84 转为 GCJ-02），直接定位，
        // 不必再走 MKLocalSearch——那是高德数据，境外本来就查不到。
        if let coordinate = suggestion.coordinate {
            isSearching = true
            await selectCoordinate(
                coordinate,
                fallbackName: suggestion.title,
                fallbackDescription: suggestion.subtitle,
                recenter: true
            )
            isSearching = false
            return
        }

        let query = [suggestion.title, suggestion.subtitle]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        await performSearch(for: query)
    }

    func show(_ target: LocationTarget) {
        select(target)
        center(on: target)
    }

    /// 只选中、不动镜头。地球视图的飞行动画已经把镜头带到了这里，再居中会让镜头跳一下。
    func select(_ target: LocationTarget) {
        selectedLocation = target
        resetSearchField()
        errorMessage = nil
    }

    /// 收藏改了备注后，同步卡片上正选中的那个点（坐标相同即同一个点）。
    func renameSelectedLocation(id: String, to name: String) {
        guard let current = selectedLocation, current.id == id else { return }
        selectedLocation = LocationTarget(
            name: name,
            subtitle: current.subtitle,
            latitude: current.latitude,
            longitude: current.longitude
        )
    }

    func center(on target: LocationTarget) {
        cameraPosition = .region(
            MKCoordinateRegion(
                center: target.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.025, longitudeDelta: 0.025)
            )
        )
    }

    func show(_ route: MKRoute) {
        show([route])
    }

    /// 把几条路线一起框进视野，切换方案时就不必再挪镜头。
    ///
    /// 只有一条时与过去的单条取景完全相同：任何矩形与 `.null` 的并集都是它自己，
    /// 边距算法也没动；合并结果为 null 或面积为零时照样不取景，同旧逻辑。
    func show(_ routes: [MKRoute]) {
        let routeRect = routes
            .map(\.polyline.boundingMapRect)
            .filter { !$0.isNull }
            .reduce(MKMapRect.null) { $0.union($1) }
        guard !routeRect.isNull, !routeRect.isEmpty else { return }

        let horizontalPadding = max(routeRect.size.width * 0.24, 1_200)
        let verticalPadding = max(routeRect.size.height * 0.30, 1_200)
        cameraPosition = .rect(
            routeRect.insetBy(dx: -horizontalPadding, dy: -verticalPadding)
        )
    }

    /// 把一串点位框进视野里「卡片上方的那条空地」（环线预览用）。
    ///
    /// 底部卡片盖住屏幕下半部分，顶部还有搜索栏，真正看得见的是中间偏上的一条。
    /// `.rect` 取景会把整个矩形缩放进整张地图：矩形一宽就按宽度缩，只在下边加边距
    /// 形同虚设。所以这里按手机屏幕的比例造一个又高又窄的矩形，保证按高度缩放，
    /// 再让环线正好落在那一条里。比例是估的，卡片更高或更矮时可以拖卡片、捏合地图调整。
    func frame(_ points: [MKMapPoint]) {
        guard let first = points.first else { return }

        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for point in points {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }

        let width = maxX - minX
        let height = maxY - minY
        guard width > 0 || height > 0 else { return }

        // 环线（取长的那一边）在屏幕高度上占的比例，以及它的中心落在从上数的哪个位置。
        let visibleFraction = 0.21
        let centreFraction = 0.335
        // 比常见手机屏幕（宽高比约 0.46）更窄，才会按高度缩放。
        let aspect = 0.40

        // 环线再小也别缩到看不清路：下限约 260 米见方
        let span = max(max(width, height), 2_000)
        let rectHeight = span / visibleFraction
        let rectWidth = rectHeight * aspect
        cameraPosition = .rect(
            MKMapRect(
                x: minX + width / 2 - rectWidth / 2,
                y: minY + height / 2 - rectHeight * centreFraction,
                width: rectWidth,
                height: rectHeight
            )
        )
    }

    func prepareCurrentLocation(recenter: Bool = false) {
        requestCurrentLocation(
            recenter: recenter,
            reportErrors: false,
            requireFreshLocation: false
        )
    }

    func showRealLocationAfterSession() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            // 会话结束后的自动回中不报错：找不到就算了，只有用户点定位按钮时才提示。
            self?.requestCurrentLocation(
                recenter: true,
                reportErrors: false,
                requireFreshLocation: true
            )
        }
    }

    func showCurrentLocation() {
        if let cachedLocation = cachedRealLocation() {
            center(on: cachedLocation)
            errorMessage = nil
            isFindingRealLocation = false
            requestCurrentLocation(
                recenter: false,
                reportErrors: false,
                requireFreshLocation: false
            )
            return
        }

        requestCurrentLocation(
            recenter: true,
            reportErrors: true,
            requireFreshLocation: !isRealLocationCacheTrusted
        )
    }

    func invalidateRealLocationCache() {
        lastRealLocation = nil
        if realLocationCoordinate != nil { realLocationCoordinate = nil }
        isRealLocationCacheTrusted = false
    }

    /// 真实位置缓存不可用时先在后台定一次，等用户点预览时多半已经有了。
    func refreshRealLocationIfNeeded() {
        guard cachedRealLocation() == nil, locationRequestStartedAt == nil else { return }
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            requestCurrentLocation(recenter: false, reportErrors: false, requireFreshLocation: true)
        default:
            break
        }
    }

    /// 给路线起点用的真实位置（地图坐标）：缓存够新直接用，否则现定，最多等 `timeout` 秒。
    func realLocationForRoute(timeout: TimeInterval = 10) async -> CLLocationCoordinate2D? {
        switch locationManager.authorizationStatus {
        case .denied, .restricted:
            return nil
        default:
            break
        }

        var didRequest = false
        let deadline = Date().addingTimeInterval(timeout)
        while cachedRealLocation() == nil, Date() < deadline {
            // 已有定位请求在跑就等它，不抢着改它的「回中」等设置。
            if !didRequest, locationRequestStartedAt == nil {
                requestCurrentLocation(recenter: false, reportErrors: false, requireFreshLocation: true)
                didRequest = true
            }
            // 被取消就别等了。已取消的任务里 sleep 会立刻抛错，用 try? 吞掉的话循环不再有
            // 任何停顿，主线程会空转到拿到定位或超时为止。
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return nil
            }
        }

        guard let location = cachedRealLocation() else { return nil }
        return Self.mapCoordinate(of: location)
    }

    /// 中文境外地名 OpenStreetMap 基本没收录，交给系统翻译转成英文再搜。
    /// 翻译只能在视图里通过 TranslationSession 做，所以这里挂起、由 HomeView 接手。
    private func translateToEnglish(_ text: String) async -> String? {
        await withCheckedContinuation { continuation in
            translationContinuation = continuation
            pendingTranslationText = text
            // 兜底：语言包没装、用户拒绝下载等导致迟迟不回时，超时用原文继续。
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard let self, self.translationContinuation != nil else { return }
                self.finishTranslation(nil)
            }
        }
    }

    /// 由 HomeView 在翻译完成（或失败）时调用，把结果交回正在等待的搜索。
    func finishTranslation(_ englishText: String?) {
        pendingTranslationText = nil
        translationContinuation?.resume(returning: englishText)
        translationContinuation = nil
    }

    private static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 「全球」模式的搜索：请求中转 Worker（Nominatim），结果带坐标、选中即定位。
    private func globalSearch(for query: String) async {
        isSearching = true
        errorMessage = nil
        searchSuggestions = []
        defer { isSearching = false }

        // 含中文先翻成英文再搜；境外地点的中文名 OSM 基本查不到。
        var effectiveQuery = query
        if Self.containsChinese(query),
           let english = await translateToEnglish(query),
           !english.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveQuery = english
        }

        do {
            let places = try await GlobalPlaceSearch.search(effectiveQuery)
            guard !places.isEmpty else {
                errorMessage = "未找到境外地点。换更具体的地名或英文名再试。"
                return
            }
            searchSuggestions = places.map { place in
                // Nominatim 返回 WGS-84；应用内坐标统一按 GCJ-02 存，境外 wgs84ToGcj02 恒等、
                // 境内正确换算，下发时 coordinateForDevice 再转回 WGS-84 就一致。
                let gcj = CoordinateConverter.wgs84ToGcj02(
                    latitude: place.coordinate.latitude,
                    longitude: place.coordinate.longitude
                )
                return MapSearchSuggestion(
                    title: place.name,
                    subtitle: place.detail,
                    latitude: gcj.latitude,
                    longitude: gcj.longitude
                )
            }
        } catch is GlobalPlaceSearch.ServiceNotConfigured {
            errorMessage = "全球搜索尚未配置（需填入你的 Worker 搜索地址）。"
        } catch {
            errorMessage = "全球搜索失败，请检查网络后重试。"
        }
    }

    private func performSearch(for query: String) async {

        isSearching = true
        errorMessage = nil
        searchSuggestions = []
        defer { isSearching = false }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query

        do {
            let response = try await MKLocalSearch(request: request).start()
            guard let item = response.mapItems.first else {
                errorMessage = "未找到匹配的地点。"
                return
            }

            let coordinate = item.location.coordinate
            let target = LocationTarget(
                name: item.name ?? searchQuery,
                subtitle: placeDescription(for: item),
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )

            selectedLocation = target
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.025, longitudeDelta: 0.025)
                )
            )
            resetSearchField()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "搜索当前不可用。"
        }
    }

    private func selectCoordinate(
        _ coordinate: CLLocationCoordinate2D,
        fallbackName: String,
        fallbackDescription: String,
        recenter: Bool
    ) async {
        errorMessage = nil
        let pendingTarget = LocationTarget(
            name: fallbackName,
            subtitle: "正在查找附近地址…",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        selectedLocation = pendingTarget

        if recenter {
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.025, longitudeDelta: 0.025)
                )
            )
        }

        let resolved = await resolvePlace(at: coordinate)
        guard selectedLocation?.id == pendingTarget.id else { return }

        selectedLocation = LocationTarget(
            name: resolved?.name ?? fallbackName,
            subtitle: resolved?.subtitle ?? fallbackDescription,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
    }

    /// 反查地名。系统有结果（名字、地址、城市任一）就用系统的，不转 Worker；系统完全没结果才转 Worker。
    /// Worker 只是境外兜底：大陆的点系统基本都有结果，实际只会接到境外点。两路都没有返回 nil。
    private func resolvePlace(at coordinate: CLLocationCoordinate2D) async -> (name: String, subtitle: String?)? {
        if let systemResult = await systemPlace(at: coordinate) {
            return systemResult
        }
        // Worker 收的是 WGS-84；地图坐标是 GCJ-02。境外两者相同，境内需要换算。
        let wgs = CoordinateConverter.coordinateForDevice(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        guard let found = try? await GlobalPlaceSearch.reversePlace(
            latitude: wgs.latitude,
            longitude: wgs.longitude
        ) else { return nil }
        let detail: String? = found.detail.isEmpty ? nil : found.detail
        return (found.name, detail)
    }

    /// 系统反查（MapKit）。有 POI 名就用名字，副标题用地址或城市；没有名字时用门牌或街道地址当名字、
    /// 城市当副标题。地址和城市都没有才返回 nil。
    private func systemPlace(at coordinate: CLLocationCoordinate2D) async -> (name: String, subtitle: String?)? {
        guard let request = MKReverseGeocodingRequest(
            location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        ) else { return nil }
        let items = try? await request.mapItems
        guard let item = items?.first else { return nil }

        if let name = item.name, !name.isEmpty {
            return (name, placeDescription(for: item))
        }
        let address = item.address?.shortAddress ?? ""
        let city = item.addressRepresentations?.cityWithContext ?? ""
        if !address.isEmpty {
            let subtitle: String? = city.isEmpty ? nil : city
            return (address, subtitle)
        }
        if !city.isEmpty {
            return (city, nil)
        }
        return nil
    }

    /// 坐标的文字形式，与其他地方显示坐标的格式一致。地名查不到时卡片上退回显示它。
    private static func coordinateText(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
    }

    private func coordinateInput(from query: String) -> CoordinateInput {
        let trimmed = query.trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]"))
        )
        let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .notCoordinates }

        let latitudeText = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let longitudeText = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let latitude = Double(latitudeText),
            let longitude = Double(longitudeText)
        else { return .notCoordinates }

        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            return .invalid
        }

        return .coordinate(
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        )
    }

    func clearSearch() {
        resetSearchField()
        errorMessage = nil
    }

    func clearSelectedLocation() {
        selectedLocation = nil
        errorMessage = nil
    }

    private func resetSearchField() {
        searchQuery = ""
        searchSuggestions = []
        searchCompleter.queryFragment = ""
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let suggestions = completer.results.prefix(6).map {
            MapSearchSuggestion(title: $0.title, subtitle: $0.subtitle)
        }

        Task { @MainActor [weak self] in
            self?.searchSuggestions = suggestions
        }
    }

    nonisolated func completer(
        _ completer: MKLocalSearchCompleter,
        didFailWithError error: any Error
    ) {
        Task { @MainActor [weak self] in
            self?.searchSuggestions = []
        }
    }

    private func placeDescription(for item: MKMapItem) -> String {
        if let shortAddress = item.address?.shortAddress, !shortAddress.isEmpty {
            return shortAddress
        }
        if let city = item.addressRepresentations?.cityWithContext, !city.isEmpty {
            return city
        }
        return "地图搜索结果"
    }

    private func requestCurrentLocation(
        recenter: Bool,
        reportErrors: Bool,
        requireFreshLocation: Bool
    ) {
        shouldReportLocationErrors = reportErrors
        requiresFreshRealLocation = requireFreshLocation
        switch locationManager.authorizationStatus {
        case .notDetermined:
            recenterOnNextRealLocation = recenter
            isFindingRealLocation = recenter
            locationManager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            recenterOnNextRealLocation = recenter
            isFindingRealLocation = recenter
            locationRequestStartedAt = Date()
            locationManager.startUpdatingLocation()
            locationTimeout?.cancel()
            locationTimeout = Task { @MainActor [weak self] in
                do {
                    // 模拟刚结束或刚切回前台时，真实 GPS 重新定位可能要十几秒，给足时间。
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    return
                }

                guard let self, self.locationRequestStartedAt != nil else { return }
                self.locationManager.stopUpdatingLocation()
                self.locationRequestStartedAt = nil
                self.isFindingRealLocation = false
                if self.recenterOnNextRealLocation {
                    self.recenterOnNextRealLocation = false
                    // 超时就用最近的定位回中；有就不报错，实在没有才提示（且只有手动触发时提示）。
                    if let fallback = self.fallbackRealLocation() {
                        self.center(on: fallback)
                    } else if self.shouldReportLocationErrors {
                        self.errorMessage = "仍在查找你的真实位置。点按定位按钮可重试。"
                    }
                }
            }
        case .denied, .restricted:
            isFindingRealLocation = false
            if recenter && shouldReportLocationErrors {
                errorMessage = "请在“设置”中允许定位权限，以显示你的真实位置。"
            }
        @unknown default:
            break
        }
    }

    private func receiveLocations(_ locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        if requiresFreshRealLocation,
           let locationRequestStartedAt,
           location.timestamp < locationRequestStartedAt.addingTimeInterval(-0.5) {
            return
        }

        lastRealLocation = location
        realLocationCoordinate = Self.mapCoordinate(of: location)
        isRealLocationCacheTrusted = true
        requiresFreshRealLocation = false
        locationManager.stopUpdatingLocation()
        locationTimeout?.cancel()
        locationTimeout = nil
        self.locationRequestStartedAt = nil
        isFindingRealLocation = false

        guard recenterOnNextRealLocation else { return }
        recenterOnNextRealLocation = false
        errorMessage = nil
        center(on: location)
    }

    private func center(on location: CLLocation) {
        cameraPosition = .region(
            MKCoordinateRegion(
                center: location.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.025, longitudeDelta: 0.025)
            )
        )
    }

    /// 定位给的是 WGS-84，地图和终点用的是 GCJ-02，起点要先换过去，否则国内会偏几百米。
    private static func mapCoordinate(of location: CLLocation) -> CLLocationCoordinate2D {
        let converted = CoordinateConverter.wgs84ToGcj02(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude
        )
        return CLLocationCoordinate2D(latitude: converted.latitude, longitude: converted.longitude)
    }

    /// 超时后回中用的定位：不看缓存是否「可信」，只要精度和时效够用（1 公里内、5 分钟内）。
    private func fallbackRealLocation() -> CLLocation? {
        [lastRealLocation, locationManager.location]
            .compactMap { $0 }
            .filter {
                $0.horizontalAccuracy >= 0
                    && $0.horizontalAccuracy <= 1_000
                    && Date().timeIntervalSince($0.timestamp) <= 300
            }
            .max { $0.timestamp < $1.timestamp }
    }

    private func cachedRealLocation() -> CLLocation? {
        guard isRealLocationCacheTrusted else { return nil }

        let candidates = [lastRealLocation, locationManager.location]
            .compactMap { $0 }
            .filter {
                $0.horizontalAccuracy >= 0
                    && $0.horizontalAccuracy <= 1_000
                    && Date().timeIntervalSince($0.timestamp) <= 300
            }

        return candidates.max { $0.timestamp < $1.timestamp }
    }
}

private enum CoordinateInput {
    case notCoordinates
    case invalid
    case coordinate(CLLocationCoordinate2D)
}

extension MapViewModel: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            switch manager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse:
                requestCurrentLocation(
                    recenter: recenterOnNextRealLocation,
                    reportErrors: shouldReportLocationErrors,
                    requireFreshLocation: requiresFreshRealLocation
                )
            case .denied, .restricted:
                isFindingRealLocation = false
                if recenterOnNextRealLocation {
                    recenterOnNextRealLocation = false
                    if shouldReportLocationErrors {
                        errorMessage = "请在“设置”中允许定位权限，以显示你的真实位置。"
                    }
                }
            case .notDetermined:
                break
            @unknown default:
                break
            }
        }
    }

    nonisolated func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        MainActor.assumeIsolated {
            receiveLocations(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        MainActor.assumeIsolated {
            let locationError = error as NSError
            if locationError.domain == kCLErrorDomain,
               locationError.code == CLError.Code.locationUnknown.rawValue {
                return
            }

            locationManager.stopUpdatingLocation()
            locationTimeout?.cancel()
            locationTimeout = nil
            locationRequestStartedAt = nil
            isFindingRealLocation = false
            if recenterOnNextRealLocation {
                recenterOnNextRealLocation = false
                if shouldReportLocationErrors {
                    errorMessage = "尚未获取到你的真实位置。"
                }
            }
        }
    }
}

struct MapSearchSuggestion: Identifiable, Sendable {
    let title: String
    let subtitle: String
    /// 全球搜索结果直接带坐标（已转为 GCJ-02）；MapKit 补全建议为 nil，选中后再查。
    var latitude: Double? = nil
    var longitude: Double? = nil

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var id: String {
        if let latitude, let longitude {
            return "\(title)|\(subtitle)|\(latitude),\(longitude)"
        }
        return "\(title)|\(subtitle)"
    }
}
