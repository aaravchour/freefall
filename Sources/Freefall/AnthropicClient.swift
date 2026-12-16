import Foundation
import FreefallCore
import os

private let timingLog = Logger(subsystem: "dev.freefall.app", category: "timing")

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
                onText: (String) -> Void,
                onToolInput: (String, String) -> Void = { _, _ in }) async throws -> StreamAccumulator {
        var request = URLRequest(url: RequestBuilder.endpoint)
        request.httpMethod = "POST"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONCoding.data(body)
        let sent = Date()
        let ms = { Int(Date().timeIntervalSince(sent) * 1000) }

        let (bytes, response) = try await session.bytes(for: request)
        let headersAt = ms()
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
        var firstTextAt: Int?
        var firstBlockAt: Int?
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let event = parser.feed(line) else { continue }
            for output in try accumulator.handle(event.data) {
                switch output {
                case let .blockCompleted(_, block, valid):
                    if firstBlockAt == nil { firstBlockAt = ms() }
                    await onBlock(block, valid)
                case let .textDelta(_, text):
                    if firstTextAt == nil { firstTextAt = ms() }
                    onText(text)
                case let .toolInputDelta(_, name, partialJSON):
                    onToolInput(name, partialJSON)
                case .messageStopped:
                    break
                }
            }
        }
        try Task.checkCancellation()
        let types = accumulator.content.compactMap { $0["type"] as? String }.joined(separator: ",")
        let model = body["model"] as? String ?? "?"
        let thinking = (body["thinking"] as? JSONObject)?["type"] as? String ?? "default"
        timingLog.notice("model=\(model, privacy: .public) thinking=\(thinking, privacy: .public) upload=\(request.httpBody?.count ?? 0)B headers=\(headersAt)ms firstText=\(firstTextAt ?? -1)ms firstBlock=\(firstBlockAt ?? -1)ms done=\(ms())ms blocks=[\(types, privacy: .public)]")
        guard accumulator.stopped else {
            throw APIError(status: 0, type: "stream_ended", message: "The response stream ended early.")
        }
        return accumulator
    }
}
