import Foundation

/// Request and response bodies are kept as plain JSON dictionaries so that every
/// block the API returns (thinking signatures, fallback markers, fields added in
/// later API versions) is echoed back byte-for-byte without a lossy model layer.
public typealias JSONObject = [String: Any]

public enum JSONCoding {
    public static func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [])
    }

    public static func object(_ data: Data) -> JSONObject? {
        (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
    }

    public static func object(_ string: String) -> JSONObject? {
        object(Data(string.utf8))
    }

    public static func string(_ object: Any) -> String {
        guard let data = try? data(object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
