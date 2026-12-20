import Foundation
import LabCore

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum LocalRanker {
    enum Failure: Error { case invalid }
    static func rank(_ goal: String) async throws -> Target? {
        let environment = ProcessInfo.processInfo.environment
        guard (1...256).contains(goal.count),
              let file = environment["IRIS_KEY_FILE"] ?? environment["KAIDIVE_KEY_FILE"] else { throw Failure.invalid }
        let key = try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw Failure.invalid }
        let ids = [""] + Target.allCases.map { $0.id }
        let schema: [String: Any] = ["type": "object", "properties": ["target": ["type": "string", "enum": ids] as [String: Any]],
                                     "required": ["target"], "additionalProperties": false]
        let body: [String: Any] = [
            "model": "iris", "temperature": 0, "max_tokens": 32, "stream": false,
            "messages": [
                ["role": "system", "content": "Match one practice control. n1 Grid, n2 List, n3 Cards, n4 Send. Return JSON with target equal to its ID or empty string for unclear or negative requests."],
                ["role": "user", "content": goal]],
            "response_format": ["type": "json_object", "schema": schema] as [String: Any]]
        var request = URLRequest(url: URL(string: "http://127.0.0.1:18374/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 9
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 65536,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first,
              choice["finish_reason"] as? String == "stop",
              let message = choice["message"] as? [String: Any],
              let raw = message["content"] as? String, raw.utf8.count <= 128,
              raw.range(of: #"^\s*\{\s*"target"\s*:\s*"(n[1-4])?"\s*\}\s*$"#, options: .regularExpression) != nil,
              let id = try JSONDecoder().decode([String: String].self, from: Data(raw.utf8))["target"]
        else { throw Failure.invalid }
        return Target(rawValue: id)
    }
}
