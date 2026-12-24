import Foundation

struct SessionRecoveryRecord: Codable, Equatable {
    enum Kind: String, Codable {
        case fixedLocation
        case walkingRoute
    }

    var kind: Kind
    var lastReportedLocation: LocationTarget
    var destination: LocationTarget?
    var walkingPaceMetresPerSecond: Double?
    /// 中断时所选的移动方式。加入多种方式之前写下的记录没有这一项，解码为 nil。
    var movementMode: MovementMode?
    let startedAt: Date
    var updatedAt: Date

    var isWalkingRoute: Bool {
        kind == .walkingRoute && destination != nil
    }

    /// 缺少方式的旧记录按步行处理——那时步行是唯一的选项。
    /// 不能退回界面当前的方式：应用重启后它已被重置，会用错速度档位。
    var resolvedMode: MovementMode {
        movementMode ?? .walking
    }

    static func fixed(at target: LocationTarget) -> SessionRecoveryRecord {
        SessionRecoveryRecord(
            kind: .fixedLocation,
            lastReportedLocation: target,
            destination: nil,
            walkingPaceMetresPerSecond: nil,
            movementMode: nil,
            startedAt: .now,
            updatedAt: .now
        )
    }

    static func walking(
        from start: LocationTarget,
        to destination: LocationTarget,
        paceMetresPerSecond: Double,
        mode: MovementMode
    ) -> SessionRecoveryRecord {
        SessionRecoveryRecord(
            kind: .walkingRoute,
            lastReportedLocation: start,
            destination: destination,
            walkingPaceMetresPerSecond: paceMetresPerSecond,
            movementMode: mode,
            startedAt: .now,
            updatedAt: .now
        )
    }
}
