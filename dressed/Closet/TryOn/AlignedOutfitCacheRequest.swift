import Foundation

/// Raised when an on-demand aligned outfit finishes writing to L1 (and optionally L2).
enum AlignedOutfitCacheRequest {
    static let garmentIdsKey = "garmentIds"
    static let ownerIdKey = "ownerId"

    static func postReady(ownerId: String, garmentIds: [String]) {
        NotificationCenter.default.post(
            name: .alignedOutfitCacheReady,
            object: nil,
            userInfo: [
                ownerIdKey: ownerId,
                garmentIdsKey: Array(Set(garmentIds)).sorted()
            ]
        )
    }
}