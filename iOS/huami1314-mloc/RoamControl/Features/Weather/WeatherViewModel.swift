import CoreLocation
import MapKit
import Observation

/// 天气相关的设置。
enum WeatherSettings {
    /// 「天气角标」开关。关掉就不显示角标，也不会发出任何天气请求。
    static let enabledKey = "weather.enabled"
}

/// 天气角标与天气卡的数据，跟着用户当前的定位走。
///
/// 位置由 `HomeView` 喂进来：模拟时是模拟的那个位置，空闲时是真实位置。
/// 这里自己记着最近一次的位置当锚点——正在连接、停止中这类暂时没有定位的时候，天气仍按它显示，
/// 卡片上注明是上次定位处的。一次定位都没拿到过就没有锚点，也就没有角标。
@MainActor
@Observable
final class WeatherViewModel {
    private(set) var snapshot: WeatherSnapshot?
    /// 锚点所在的城市名，反查不到时是 nil，界面退回显示「当前位置」。
    private(set) var placeName: String?
    private(set) var isLoading = false
    /// 最近一次刷新失败了；旧的快照还留着，卡片里提一句。
    private(set) var lastRefreshFailed = false

    /// 最近一次的定位（地图坐标：国内是 GCJ-02，请求时再转成 WGS-84）。
    @ObservationIgnored
    private var anchor: CLLocationCoordinate2D?
    /// 当前快照是在哪个位置查的。
    @ObservationIgnored
    private var snapshotAnchor: CLLocationCoordinate2D?
    /// 当前地名是在哪个位置反查的。
    @ObservationIgnored
    private var nameAnchor: CLLocationCoordinate2D?

    /// 数据多久算新：天气一刻钟里变不了多少，不必每次碰一下都重查。
    private static let freshness: TimeInterval = 15 * 60
    /// 位置挪动超过这么远（米）就重查，也重新反查地名。
    private static let moveThreshold: CLLocationDistance = 5_000

    /// 有了新的定位（地图坐标）。位置没怎么变、数据还新就不会重查。
    func updateAnchor(_ coordinate: CLLocationCoordinate2D) {
        anchor = coordinate
        Task { await refreshIfNeeded() }
    }

    func refreshIfNeeded() async {
        guard let anchor, !isLoading else { return }
        if
            let snapshot, let snapshotAnchor,
            Date.now.timeIntervalSince(snapshot.fetchedAt) < Self.freshness,
            Self.distance(anchor, snapshotAnchor) < Self.moveThreshold
        {
            // 天气还新，不重查；但上次没反查到地名的话，趁这次补一下
            if placeName == nil { await resolveNameIfNeeded(for: snapshotAnchor) }
            return
        }

        isLoading = true
        defer { isLoading = false }

        // 接口要 WGS-84；地图坐标在国内是 GCJ-02，境外两者相同
        let wgs = CoordinateConverter.coordinateForDevice(latitude: anchor.latitude, longitude: anchor.longitude)
        do {
            snapshot = try await OpenMeteoClient.fetch(latitude: wgs.latitude, longitude: wgs.longitude)
        } catch {
            // 失败就整个保持原样：旧快照与旧地名一起留着，地名始终对得上快照所在的位置。
            // 任务被取消（开关关了、界面走了）不算失败，别留下假的提示
            if !Task.isCancelled { lastRefreshFailed = true }
            return
        }
        snapshotAnchor = anchor
        lastRefreshFailed = false
        await resolveNameIfNeeded(for: anchor)
    }

    /// 反查城市名。用的是和选点卡片同一路 MapKit 反查；只在第一次、或位置挪远了才查。
    private func resolveNameIfNeeded(for coordinate: CLLocationCoordinate2D) async {
        if
            placeName != nil, let nameAnchor,
            Self.distance(coordinate, nameAnchor) < Self.moveThreshold
        {
            return
        }
        // 位置挪远了，旧地名不再适用：反查到新的之前先退回「当前位置」，免得旧城市名配着新位置的天气
        placeName = nil
        nameAnchor = nil

        guard let request = MKReverseGeocodingRequest(
            location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        ) else { return }
        let items = try? await request.mapItems
        // 优先用单独的城市名：`cityWithContext` 会按设备地区带上国家、省份前缀
        // （「中国湖北省恩施土家族苗族自治州」），放在卡片标题里太长
        let names = items?.first?.addressRepresentations
        let candidates: [String?] = [names?.cityName, names?.cityWithContext]
        guard let city = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return }
        placeName = city
        nameAnchor = coordinate
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
