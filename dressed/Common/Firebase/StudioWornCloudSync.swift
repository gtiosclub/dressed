import FirebaseAuth
import FirebaseFirestore
import Foundation

/// Pushes and pulls the owner's currently worn avatar outfit (`users/{uid}/tryOn/worn`).
enum StudioWornCloudSync {
    private static var pushTasks: [String: Task<Void, Never>] = [:]
    private static let pushDebounce: Duration = .seconds(2)

    private static func document(ownerId: String) -> DocumentReference {
        Firestore.firestore()
            .collection("users").document(ownerId)
            .collection("tryOn").document(StudioWornRecord.documentId)
    }

    /// Best-effort; a newer pick within the debounce window replaces this one.
    nonisolated static func schedulePush(_ record: StudioWornRecord) {
        Task { @MainActor in
            pushTasks[record.ownerId]?.cancel()
            pushTasks[record.ownerId] = Task {
                try? await Task.sleep(for: pushDebounce)
                guard !Task.isCancelled else { return }
                await push(record)
            }
        }
    }

    static func push(_ record: StudioWornRecord) async {
        guard Auth.auth().currentUser?.uid == record.ownerId else {
            DebugLog.log("[StudioWornCloudSync] push skipped — not signed in as owner=\(record.ownerId)")
            return
        }
        do {
            // Full overwrite so categories taken off on this device are removed remotely too.
            try await document(ownerId: record.ownerId).setData([
                "schemaVersion": record.schemaVersion,
                "ownerId": record.ownerId,
                "itemIdsByCategory": record.itemIdsByCategory,
                "updatedAt": Timestamp(date: record.updatedAt)
            ])
            DebugLog.log(
                "[StudioWornCloudSync] pushed worn owner=\(record.ownerId) items=\(record.itemIdsByCategory.count) updatedAt=\(record.updatedAt)"
            )
        } catch {
            DebugLog.log("[StudioWornCloudSync] push failed owner=\(record.ownerId) \(error.localizedDescription)")
        }
    }

    /// `nil` when signed out, the document is missing or malformed, or the read fails.
    static func fetch(ownerId: String) async -> StudioWornRecord? {
        guard Auth.auth().currentUser?.uid == ownerId else {
            DebugLog.log("[StudioWornCloudSync] pull skipped — not signed in as owner=\(ownerId)")
            return nil
        }
        do {
            let snapshot = try await document(ownerId: ownerId).getDocument()
            guard snapshot.exists, let data = snapshot.data() else {
                DebugLog.log("[StudioWornCloudSync] pulled worn owner=\(ownerId) — no remote document")
                return nil
            }
            guard let ids = data["itemIdsByCategory"] as? [String: String],
                  let updatedAt = (data["updatedAt"] as? Timestamp)?.dateValue() else {
                DebugLog.log("[StudioWornCloudSync] pulled worn owner=\(ownerId) — malformed document ignored")
                return nil
            }
            DebugLog.log("[StudioWornCloudSync] pulled worn owner=\(ownerId) items=\(ids.count) updatedAt=\(updatedAt)")
            return StudioWornRecord(ownerId: ownerId, itemIdsByCategory: ids, updatedAt: updatedAt)
        } catch {
            DebugLog.log("[StudioWornCloudSync] pull failed owner=\(ownerId) \(error.localizedDescription)")
            return nil
        }
    }
}
