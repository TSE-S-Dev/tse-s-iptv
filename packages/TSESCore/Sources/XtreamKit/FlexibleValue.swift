import Foundation

/// A JSON value decoded without assumptions about its type.
///
/// Xtream Codes panels are inconsistent: numbers arrive as strings, `null` arrives as `""`,
/// and objects sometimes arrive as empty arrays. `FlexibleValue` accepts anything, and the
/// helpers on `KeyedDecodingContainer` below turn it into the type the model wants.
public enum FlexibleValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([FlexibleValue])
    case object([String: FlexibleValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([FlexibleValue].self) { self = .array(v); return }
        if let v = try? c.decode([String: FlexibleValue].self) { self = .object(v); return }
        self = .null
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return v.isFinite ? Int(v) : nil
        case .bool(let v): return v ? 1 : 0
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespaces)
            if let v = Int(t) { return v }
            if let d = Double(t), d.isFinite { return Int(d) }
            return nil
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    /// A non-empty string. Empty strings are treated as missing, as providers use them for null.
    public var stringValue: String? {
        switch self {
        case .string(let s): return s.isEmpty ? nil : s
        case .int(let v): return String(v)
        case .double(let v): return v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(v)
        case .bool(let v): return v ? "1" : "0"
        default: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let v): return v
        case .int(let v): return v != 0
        case .double(let v): return v != 0
        case .string(let s):
            switch s.lowercased().trimmingCharacters(in: .whitespaces) {
            case "1", "true", "yes", "active": return true
            case "0", "false", "no", "": return false
            default: return nil
            }
        default: return nil
        }
    }

    public var arrayValue: [FlexibleValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: FlexibleValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public subscript(key: String) -> FlexibleValue? { objectValue?[key] }
}

/// Lenient helpers used by every model's `init(from:)`.
public extension KeyedDecodingContainer {
    func flexible(_ key: Key) -> FlexibleValue? {
        (try? decodeIfPresent(FlexibleValue.self, forKey: key)) ?? nil
    }
    func flexInt(_ key: Key) -> Int? { flexible(key)?.intValue }
    func flexDouble(_ key: Key) -> Double? { flexible(key)?.doubleValue }
    func flexString(_ key: Key) -> String? { flexible(key)?.stringValue }
    func flexBool(_ key: Key) -> Bool { flexible(key)?.boolValue ?? false }
    /// A string list that may arrive as a JSON array, a comma-separated string, or nothing.
    func flexStringArray(_ key: Key) -> [String] {
        switch flexible(key) {
        case .array(let a)?: return a.compactMap(\.stringValue)
        case .string(let s)?: return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        default: return []
        }
    }
    /// A Unix timestamp that may be a number or numeric string.
    func flexDate(_ key: Key) -> Date? {
        guard let t = flexDouble(key), t > 0 else { return nil }
        return Date(timeIntervalSince1970: t)
    }
}

/// Coding key that accepts any string, for models whose keys vary between panels.
public struct AnyKey: CodingKey, Hashable, Sendable {
    public var stringValue: String
    public var intValue: Int?
    public init(_ s: String) { stringValue = s; intValue = nil }
    public init?(stringValue: String) { self.stringValue = stringValue; intValue = nil }
    public init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

extension String {
    /// Decodes Base64 (as used by `get_short_epg`), returning the original text if it isn't Base64.
    var base64DecodedOrSelf: String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        var padded = trimmed
        let rem = padded.count % 4
        if rem > 0 { padded += String(repeating: "=", count: 4 - rem) }
        if let data = Data(base64Encoded: padded), let s = String(data: data, encoding: .utf8), !s.isEmpty {
            return s
        }
        return self
    }
}
