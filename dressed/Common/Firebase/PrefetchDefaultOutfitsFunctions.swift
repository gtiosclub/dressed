import FirebaseAuth
import FirebaseFunctions
import Foundation

/// Blaze callable `prefetchDefaultOutfits` — server OpenAI + Firestore/Storage cache.
enum PrefetchDefaultOutfitsFunctions {
    private static let envFlag = "FIREBASE_BLAZE_PREFETCH"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[envFlag] == "1"
    }

    static func isOwnerSignedIn(_ ownerId: String) -> Bool {
        Auth.auth().currentUser?.uid == ownerId
    }

  struct PrefetchStats: Equatable {
    var rendered: Int = 0
    var skipped: Int = 0
    var errors: Int = 0
    var errorMessages: [String] = []
  }

  @discardableResult
  static func prefetch(ownerId: String, combos: [[String]]) async -> PrefetchStats {
    guard isEnabled, isOwnerSignedIn(ownerId) else { return PrefetchStats() }
    let normalized = combos
      .map { Array(Set($0)).sorted() }
      .filter { $0.count >= 2 }
    guard !normalized.isEmpty else { return PrefetchStats() }

    let chunkSize = TryOnVersions.cloudDefaultOutfitPrefetchMaxCombos
    let parallelCalls = max(1, TryOnVersions.outfitPrefetchParallelLimit)
    let chunks: [[ [String] ]] = stride(from: 0, to: normalized.count, by: chunkSize).map { start in
      Array(normalized[start..<min(start + chunkSize, normalized.count)])
    }

    var total = PrefetchStats()
    await withTaskGroup(of: PrefetchStats.self) { group in
      var nextChunk = chunks.makeIterator()
      for _ in 0 ..< min(parallelCalls, chunks.count) {
        guard let chunk = nextChunk.next() else { break }
        group.addTask { await Self.invokeCallable(combos: chunk) }
      }
      while let stats = await group.next() {
        total.rendered += stats.rendered
        total.skipped += stats.skipped
        total.errors += stats.errors
        total.errorMessages.append(contentsOf: stats.errorMessages)
        guard let chunk = nextChunk.next() else { break }
        group.addTask { await Self.invokeCallable(combos: chunk) }
      }
    }
    return total
  }

  private static func invokeCallable(combos: [[String]]) async -> PrefetchStats {
    let payload: [String: Any] = ["combos": combos]
    let callable = Functions.functions().httpsCallable("prefetchDefaultOutfits")
    callable.timeoutInterval = 540
    do {
      let result = try await callable.call(payload)
      guard let dict = result.data as? [String: Any] else {
        #if DEBUG
        NSLog("[PrefetchDefaultOutfits] ok %@", "\(result.data)")
        #endif
        return PrefetchStats()
      }
      var stats = PrefetchStats(
        rendered: dict["rendered"] as? Int ?? Int("\(dict["rendered"] ?? "")") ?? 0,
        skipped: dict["skipped"] as? Int ?? Int("\(dict["skipped"] ?? "")") ?? 0,
        errors: dict["errors"] as? Int ?? Int("\(dict["errors"] ?? "")") ?? 0,
        errorMessages: dict["errorMessages"] as? [String] ?? []
      )
      if stats.errors > 0, !stats.errorMessages.isEmpty {
        DebugLog.log(
          "[PrefetchDefaultOutfits] errors=\(stats.errors) reasons=\(stats.errorMessages.joined(separator: " | "))"
        )
      } else {
        DebugLog.log(
          "[PrefetchDefaultOutfits] ok rendered=\(stats.rendered) skipped=\(stats.skipped) errors=\(stats.errors)"
        )
      }
      return stats
    } catch {
      let nsError = error as NSError
      var reason = error.localizedDescription
      if let details = nsError.userInfo[FunctionsErrorDetailsKey] as? [String: Any],
         let detail = details["reason"] as? String, !reason.contains(detail) {
        reason += " (\(detail))"
      }
      DebugLog.log("[PrefetchDefaultOutfits] call failed code=\(nsError.code) reason=\(reason)")
      return PrefetchStats(errors: 1, errorMessages: [reason])
    }
  }
}