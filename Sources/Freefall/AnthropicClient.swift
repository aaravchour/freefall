import Foundation
import FreefallCore

struct APIError: LocalizedError {
    let status: Int
    let type: String
    let message: String
    var errorDescription: String? { "\(status) \(type): \(message)" }
}

/// Streams a Messages API request over plain HTTPS (there is no official Swift
/// SDK) and hands each finished content block to the caller as it arrives.
@MainActor
final class AnthropicClient {
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config)
    }()

    func stream(body: JSONObject,
                headers: [String: String],
                onBlock: (JSONObject, Bool) async -> Void,
                onText: (String) -> Void) async throws -> StreamAccumulator {
        var request = URLRequest(url: RequestBuilder.endpoint)
        request.httpMethod = "POST"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONCoding.data(body)

        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            let error = JSONCoding.object(data)?["error"] as? JSONObject
            throw APIError(status: status,
                           type: error?["type"] as? String ?? "http_error",
                           message: error?["message"] as? String ?? String(decoding: data.prefix(500), as: UTF8.self))
        }

        var parser = SSEParser()
        let accumulator = StreamAccumulator()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let event = parser.feed(line) else { continue }
            for output in try accumulator.handle(event.data) {
                switch output {
                case let .blockCompleted(_, block, valid):
                    await onBlock(block, valid)
                case let .textDelta(_, text):
                    onText(text)
                case .messageStopped:
                    break
                }
            }
        }
        try Task.checkCancellation()
        guard accumulator.stopped else {
            throw APIError(status: 0, type: "stream_ended", message: "The response stream ended early.")
        }
        return accumulator
    }
}
