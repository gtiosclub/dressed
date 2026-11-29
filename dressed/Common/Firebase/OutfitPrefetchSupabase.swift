import FirebaseAuth
import Foundation

/// Invokes the Supabase Edge Function after a closet item lands in Firestore.
/// PNG bytes go to Firebase Storage; metadata to Firestore (`outfitComposites` / `outfitCacheIndex`).
enum OutfitPrefetchSupabase {
    private struct RequestBody: Encodable {
        let itemId: String
    }

    private struct ResponseBody: Decodable {
        let ok: Bool?
        let combos: Int?
        let rendered: Int?
        let error: String?
    }

    /// Full URL, e.g. `https://<ref>.supabase.co/functions/v1/prefetch-outfits`
  static var functionURL: URL? {
        guard let raw = ProcessInfo.processInfo.environment["OUTFIT_PREFETCH_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    static var isConfigured: Bool { functionURL != nil }

    static func triggerPrefetch(ownerId: String, itemId: String) async {
        guard let url = functionURL else { return }
        guard Auth.auth().currentUser?.uid == ownerId else { return }
        guard let user = Auth.auth().currentUser else { return }

        let body = RequestBody(itemId: itemId)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let anon = ProcessInfo.processInfo.environment["SUPABASE_ANON_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !anon.isEmpty {
            request.setValue(anon, forHTTPHeaderField: "apikey")
        }
        do {
            request.httpBody = try JSONEncoder().encode(body)
            let token = try await user.getIDToken()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return }
            if http.statusCode >= 400 {
                #if DEBUG
                let detail = (try? JSONDecoder().decode(ResponseBody.self, from: data))?.error
                    ?? String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                NSLog("[OutfitPrefetchSupabase] failed %@", detail)
                #endif
            } else {
                #if DEBUG
                if let decoded = try? JSONDecoder().decode(ResponseBody.self, from: data) {
                    NSLog(
                        "[OutfitPrefetchSupabase] combos=%d rendered=%d",
                        decoded.combos ?? 0,
                        decoded.rendered ?? 0
                    )
                }
                #endif
            }
        } catch {
            #if DEBUG
            NSLog("[OutfitPrefetchSupabase] request error %@", error.localizedDescription)
            #endif
        }
    }
}