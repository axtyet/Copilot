import CoreLocation
import Foundation

public struct LiveLocationTelemetry: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double
    public let horizontalAccuracy: Double
    public let isSimulatedBySoftware: Bool?
    public let isProducedByAccessory: Bool?
    public let timestamp: Date
}

/// Lightweight CoreLocation observer used for "fly to current location" and live
/// inspection of iOS CLLocationSourceInformation flags (isSimulatedBySoftware / isProducedByAccessory).
@MainActor
public final class LiveCoreLocationMonitor: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published public private(set) var latest: LiveLocationTelemetry?
    @Published public private(set) var isMonitoring = false
    @Published public private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published public private(set) var accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy
    /// 可选回调：供 WLOC 监控器等外部消费者直接接收更新，不必订阅 Combine。
    public var onTelemetry: ((LiveLocationTelemetry) -> Void)?
    public var onAuthorizationChange: ((CLAuthorizationStatus) -> Void)?
    public var onFailure: ((CLError.Code) -> Void)?

    private let manager = CLLocationManager()

    public var isReducedAccuracy: Bool {
        (authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse)
            && accuracyAuthorization == .reducedAccuracy
    }

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
    }

    public func requestAndStart() {
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
        if manager.authorizationStatus == .notDetermined {
            manager.requestAlwaysAuthorization()
        }
        // 后台也要保持订阅，与保活一致（location 后台模式已在 Info.plist 声明）
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.startUpdatingLocation()
        isMonitoring = true
    }

    /// Gently nudges `locationd` to re-evaluate the navigation accuracy tier without dropping
    /// the active CoreLocation subscription without waiting for the next scheduled update.
    public func nudgeForAccessoryLock() {
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
        guard isMonitoring else { return }
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isMonitoring else { return }
            self.manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.manager.startUpdatingLocation()
        }
    }

    public func pulseForAccessoryLock(requestSingleFix: Bool = false) {
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
        manager.stopUpdatingLocation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isMonitoring else { return }
            self.manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.manager.startUpdatingLocation()
            if requestSingleFix {
                self.manager.requestLocation()
            }
        }
    }

    public func requestOneShot() {
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.requestLocation()
    }

    public func stop() {
        manager.stopUpdatingLocation()
        isMonitoring = false
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let accuracy = manager.accuracyAuthorization
        Task { @MainActor in
            self.authorizationStatus = status
            self.accuracyAuthorization = accuracy
            self.onAuthorizationChange?(status)
            if self.isMonitoring, status == .authorizedAlways || status == .authorizedWhenInUse {
                self.manager.startUpdatingLocation()
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let snap = LiveLocationTelemetry(
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            altitude: loc.altitude,
            horizontalAccuracy: loc.horizontalAccuracy,
            isSimulatedBySoftware: loc.sourceInformation?.isSimulatedBySoftware,
            isProducedByAccessory: loc.sourceInformation?.isProducedByAccessory,
            timestamp: loc.timestamp
        )
        Task { @MainActor in
            self.latest = snap
            self.onTelemetry?(snap)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .denied {
            Task { @MainActor in
                self.onFailure?(clError.code)
            }
        }
    }
}
