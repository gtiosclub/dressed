import Foundation

/// ImgBB API key for Debug closet uploads. Never commit the key; set `IMGBB_API_KEY` in the Run scheme (like `OPENAI_API_KEY`).
enum ImgBBAPIKey {
    static var apiKey: String {
        ProcessInfo.processInfo.environment["IMGBB_API_KEY"] ?? ""
    }

    static var isConfigured: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum ImgBBError: LocalizedError {
    case missingAPIKey
    case uploadFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "IMGBB_API_KEY is not set in the Run scheme's environment."
        case .uploadFailed(let message):
            return message
        }
    }
}

/// Uploads closet JPEGs to ImgBB. Returned URLs are typically **public** (unlike private Firebase Storage paths).
enum ImgBBClient {
    private struct UploadResponse: Decodable {
        let success: Bool?
        let data: DataPayload?
        let error: ErrorPayload?

        struct DataPayload: Decodable {
            let url: String
            let display_url: String?
        }

        struct ErrorPayload: Decodable {
            let message: String?
        }
    }

    static func uploadJPEG(_ jpeg: Data) async throws -> String {
        try await uploadImageData(jpeg)
    }

    static func uploadPNG(_ png: Data) async throws -> String {
        try await uploadImageData(png)
    }

    /// POST `image` as base64; returns `data.url` for Firestore `imagePath`.
    private static func uploadImageData(_ imageData: Data) async throws -> String {
        guard ImgBBAPIKey.isConfigured else {
            throw ImgBBError.missingAPIKey
        }
        let key = ImgBBAPIKey.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(string: "https://api.imgbb.com/1/upload")!
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = components.url else {
            throw ImgBBError.uploadFailed("Invalid ImgBB endpoint")
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let b64 = imageData.base64EncodedString()
        var body = Data()
        body.appendFormField(name: "image", value: b64, boundary: boundary)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ImgBBError.uploadFailed("No HTTP response")
        }
        let decoded = try? JSONDecoder().decode(UploadResponse.self, from: data)
        if http.statusCode >= 400 || decoded?.success == false {
            let message = decoded?.error?.message
                ?? String(data: data, encoding: .utf8)
                ?? "HTTP \(http.statusCode)"
            #if DEBUG
            NSLog("[ImgBB] upload failed %@", message)
            #endif
            throw ImgBBError.uploadFailed(message)
        }
        guard let imageURL = decoded?.data?.url.trimmingCharacters(in: .whitespacesAndNewlines),
              imageURL.hasPrefix("https://") else {
            throw ImgBBError.uploadFailed("ImgBB response missing data.url")
        }
        #if DEBUG
        NSLog("[ImgBB] upload ok url=%@", imageURL)
        #endif
        return imageURL
    }
}

private extension Data {
    mutating func appendFormField(name: String, value: String, boundary: String) {
        append("--\(boundary)\r\n".data(using: .utf8)!)
        append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
        append(value.data(using: .utf8)!)
        append("\r\n".data(using: .utf8)!)
    }
}