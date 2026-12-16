import Foundation

/// Reads values out of JSON that is still streaming in, so text can be shown
/// while the model is writing it.
public enum PartialJSON {
    /// The value of a top-level string field, decoded as far as it has arrived.
    /// Returns nil until the opening quote of the value has streamed in.
    public static func string(_ key: String, in json: String) -> String? {
        guard let keyRange = json.range(of: "\"\(key)\"") else { return nil }
        var index = keyRange.upperBound
        func skipSpaces() { while index < json.endIndex, json[index].isWhitespace { index = json.index(after: index) } }
        skipSpaces()
        guard index < json.endIndex, json[index] == ":" else { return nil }
        index = json.index(after: index)
        skipSpaces()
        guard index < json.endIndex, json[index] == "\"" else { return nil }
        index = json.index(after: index)

        var result = ""
        while index < json.endIndex {
            let character = json[index]
            if character == "\"" { return result }
            if character != "\\" {
                result.append(character)
                index = json.index(after: index)
                continue
            }
            // An escape sequence; stop if it hasn't fully arrived yet.
            let next = json.index(after: index)
            guard next < json.endIndex else { return result }
            switch json[next] {
            case "n": result.append("\n")
            case "t": result.append("\t")
            case "r": result.append("\r")
            case "b", "f": break
            case "u":
                let start = json.index(after: next)
                guard let end = json.index(start, offsetBy: 4, limitedBy: json.endIndex),
                      let code = UInt32(json[start..<end], radix: 16) else { return result }
                if let scalar = Unicode.Scalar(code) { result.unicodeScalars.append(scalar) }
                index = end
                continue
            default: result.append(json[next]) // \" \\ \/
            }
            index = json.index(after: next)
        }
        return result
    }
}
