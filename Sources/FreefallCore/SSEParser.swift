import Foundation

public struct SSEEvent: Equatable, Sendable {
    public var event: String
    public var data: String

    public init(event: String, data: String) {
        self.event = event
        self.data = data
    }
}

/// Minimal server-sent-events parser for the Messages API stream.
///
/// `URLSession.AsyncBytes.lines` drops blank lines, so event boundaries can't be
/// detected the usual way. The Messages API sends every event's payload as a
/// single `data:` line, so each `data:` line is emitted as a complete event,
/// tagged with the most recent `event:` name.
public struct SSEParser: Sendable {
    private var currentEvent = ""

    public init() {}

    public mutating func feed(_ rawLine: String) -> SSEEvent? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            currentEvent = ""
            return nil
        }
        if line.hasPrefix(":") { return nil } // comment / keep-alive
        let (field, value) = Self.split(line)
        switch field {
        case "event":
            currentEvent = value
            return nil
        case "data":
            let event = SSEEvent(event: currentEvent.isEmpty ? "message" : currentEvent, data: value)
            currentEvent = ""
            return event
        default:
            return nil
        }
    }

    private static func split(_ line: String) -> (String, String) {
        guard let colon = line.firstIndex(of: ":") else { return (line, "") }
        var value = String(line[line.index(after: colon)...])
        if value.hasPrefix(" ") { value.removeFirst() }
        return (String(line[..<colon]), value)
    }
}
