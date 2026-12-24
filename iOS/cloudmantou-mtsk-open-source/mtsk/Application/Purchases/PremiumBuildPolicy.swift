import Foundation

/// TestFlight and App Store use the same purchase policy. Only their audit markers differ.
enum PremiumBuildPolicy: Sendable, Equatable {
    case storeKit
    case selfSigned

    #if TESTFLIGHT_PRO
    #error("Automatic TestFlight Pro access is no longer supported")
    #endif

    #if SELF_SIGNED_FULL_ACCESS
    static let current: Self = .selfSigned
    static let archiveMarker = "MTSK_SELF_SIGNED_FULL_ACCESS_V1"
    #else
    static let current: Self = .storeKit
    #if TESTFLIGHT_STOREKIT
    static let archiveMarker = "MTSK_TESTFLIGHT_STOREKIT_PURCHASE_ONLY_V2"
    #else
    static let archiveMarker = "MTSK_STOREKIT_PURCHASE_ONLY_V1"
    #endif
    #endif
}

enum ProAccessSource: Equatable {
    case none
    case purchase
    case selfSigned
}
