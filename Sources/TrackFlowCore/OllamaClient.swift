import Foundation

public enum OllamaError: Error, LocalizedError {
    case http(Int, String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .http(let code, let body): "Ollama HTTP \(code): \(body)"
        case .badResponse: L("Ollama の応答を読めませんでした", "Could not read Ollama's response")
        }
    }
}

/// Thin client for the local Ollama server (embeddings + one-shot generation).
public struct OllamaClient: Sendable {
    public var baseURL: URL
    public init(baseURL: URL = URL(string: "http://127.0.0.1:11434")!) { self.baseURL = baseURL }

    public func embed(model: String, inputs: [String]) async throws -> [[Float]] {
        try await embedItems(model: model, items: inputs)
    }

    /// `input` items are strings or media objects such as `["audio": base64]` (multimodal tags only).
    func embedItems(model: String, items: [Any]) async throws -> [[Float]] {
        let json = try await post("api/embed", ["model": model, "input": items], timeout: 600)
        guard let rows = json["embeddings"] as? [[Double]] else { throw OllamaError.badResponse }
        return rows.map { $0.map(Float.init) }
    }

    /// Downloads a model, reporting (completed, total) bytes as Ollama streams progress.
    public func pull(model: String, progress: @escaping @Sendable (Int64, Int64, String) -> Void) async throws {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/pull"))
        req.httpMethod = "POST"
        req.timeoutInterval = 3600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw OllamaError.http((resp as? HTTPURLResponse)?.statusCode ?? 0, "pull") }
        for try await line in bytes.lines {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let err = json["error"] as? String { throw OllamaError.http(500, err) }
            let total = (json["total"] as? NSNumber)?.int64Value ?? 0
            let done = (json["completed"] as? NSNumber)?.int64Value ?? 0
            progress(done, total, json["status"] as? String ?? "")
        }
    }

    public func installedModels() async throws -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        req.timeoutInterval = 3
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["models"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    }

    private func post(_ path: String, _ body: [String: Any], timeout: TimeInterval = 120) async throws -> [String: Any] {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw OllamaError.http(code, String(decoding: data.prefix(500), as: UTF8.self)) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw OllamaError.badResponse }
        return json
    }
}
