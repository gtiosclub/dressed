import FirebaseAuth
import Foundation

/// Invokes the Supabase Edge Function after a closet item lands in Firestore.
/// PNG bytes go to Firebase Storage; metadata to Firestore (`outfitComposites` / `outfitCacheIndex`).
enum OutfitPrefetchSupabase {
    private struct RequestBody: Encodable {
        let itemId: String
        let wornGarmentIds: [String]?
    }

    private struct ResponseBody: Decodable {
        let ok: Bool?
        let combos: Int?
        let rendered: Int?
        let skipped: Int?
        let errors: Int?
        let error: String?
    }

    /// Full URL, e.g. `https://<ref>.supabase.co/functions/v1/prefetch-outfits`
  static var functionURL: URL? {
        guard let raw = ProcessInfo.processInfo.environment["OUTFIT_PREFETCH_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    static var isConfigured: Bool { functionURL != nil }

    /// Fire-and-forget from closet sync so import UI teardown cannot cancel the HTTP call.
    static func schedulePrefetch(ownerId: String, itemId: String) {
        guard isConfigured else {
            #if DEBUG
            NSLog("[OutfitPrefetchSupabase] skip — OUTFIT_PREFETCH_URL not set")
            #endif
            return
        }
        Task.detached(priority: .utility) {
            await triggerPrefetch(ownerId: ownerId, itemId: itemId)
        }
    }

    static func triggerPrefetch(ownerId: String, itemId: String) async {
        guard let url = functionURL else {
            #if DEBUG
            NSLog("[OutfitPrefetchSupabase] skip — invalid OUTFIT_PREFETCH_URL")
            #endif
            return
        }
        guard let user = Auth.auth().currentUser else {
            #if DEBUG
            NSLog("[OutfitPrefetchSupabase] skip — not signed in")
            #endif
            return
        }
        guard user.uid == ownerId else {
            #if DEBUG
            NSLog(
                "[OutfitPrefetchSupabase] skip — owner mismatch firebase=%@ item=%@",
                user.uid,
                ownerId
            )
            #endif
            return
        }

        #if DEBUG
        NSLog("[OutfitPrefetchSupabase] POST %@ item=%@", url.absoluteString, itemId)
        #endif

        let wornIds = await currentVisibleWornIds(ownerId: ownerId)
        let body = RequestBody(itemId: itemId, wornGarmentIds: wornIds?.isEmpty == true ? nil : wornIds)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 400
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let anon = ProcessInfo.processInfo.environment["SUPABASE_ANON_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !anon.isEmpty {
            request.setValue(anon, forHTTPHeaderField: "apikey")
        } else {
            #if DEBUG
            NSLog("[OutfitPrefetchSupabase] warning — SUPABASE_ANON_KEY missing (gateway may reject)")
            #endif
        }
        do {
            request.httpBody = try JSONEncoder().encode(body)
            let token = try await user.getIDToken()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                #if DEBUG
                NSLog("[OutfitPrefetchSupabase] skip — non-HTTP response")
                #endif
                return
            }
            if http.statusCode >= 400 {
                #if DEBUG
                let detail = (try? JSONDecoder().decode(ResponseBody.self, from: data))?.error
                    ?? String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                NSLog("[OutfitPrefetchSupabase] failed HTTP %ld %@", http.statusCode, detail)
                #endif
            } else {
                #if DEBUG
                if let decoded = try? JSONDecoder().decode(ResponseBody.self, from: data) {
                    NSLog(
                        "[OutfitPrefetchSupabase] ok combos=%d rendered=%d skipped=%d errors=%d",
                        decoded.combos ?? 0,
                        decoded.rendered ?? 0,
                        decoded.skipped ?? 0,
                        decoded.errors ?? 0
                    )
                } else {
                    NSLog("[OutfitPrefetchSupabase] ok HTTP %ld", http.statusCode)
                }
                #endif
            }
        } catch {
            #if DEBUG
            NSLog("[OutfitPrefetchSupabase] request error %@", error.localizedDescription)
            #endif
        }
    }

    private static func currentVisibleWornIds(ownerId: String) async -> [String]? {
        let library = TryOnLibrary(ownerId: ownerId)
        let snap = await library.snapshot()
        guard let draft = snap.draft else { return nil }
        return draft.selectedGarmentIDs.filter { draft.placement(for: $0).visible }
    }
}