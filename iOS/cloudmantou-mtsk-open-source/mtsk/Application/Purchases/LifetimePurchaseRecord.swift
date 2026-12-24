import Foundation

/// A snapshot produced at the StoreKit verification boundary. A saved JWS
/// describes what Apple signed at that time, including any known revocation.
struct LifetimePurchaseRecord: Codable, Sendable, Equatable {
    let productID: String
    let transactionID: UInt64
    let originalTransactionID: UInt64
    let appTransactionID: String?
    let purchaseDate: Date
    let signedDate: Date
    let revocationDate: Date?
    let environment: String
    let signedTransactionJWS: String

    func isValid(in environment: String) -> Bool {
        productID == PremiumProduct.proLifetime.rawValue && self.environment == environment &&
        transactionID != 0 && originalTransactionID != 0 && !signedTransactionJWS.isEmpty
    }

    func supersedes(_ previous: Self) -> Bool {
        signedDate > previous.signedDate ||
            (signedDate == previous.signedDate && revocationDate != nil && previous.revocationDate == nil)
    }
}
