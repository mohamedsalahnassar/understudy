// Any JSON value. Protocol messages are open-ended, so they are kept as values instead of one Swift type each.
import Engine
import Foundation

public enum JSONValue: Codable, Hashable, Sendable {
  case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let v = try? c.decode(Bool.self) { self = .bool(v) }
    else if let v = try? c.decode(Int.self) { self = .int(v) }
    else if let v = try? c.decode(Double.self) { self = .double(v) }
    else if let v = try? c.decode(String.self) { self = .string(v) }
    else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
    else { self = .object(try c.decode([String: JSONValue].self)) }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case let .bool(v): try c.encode(v)
    case let .int(v): try c.encode(v)
    case let .double(v): try c.encode(v)
    case let .string(v): try c.encode(v)
    case let .array(v): try c.encode(v)
    case let .object(v): try c.encode(v)
    }
  }

  public static func parse(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
  public init<T: Encodable>(encoding value: T) throws { self = try Self.parse(EngineJSON.encoder().encode(value)) }

  /// One line: the encoder escapes line breaks inside strings.
  public var line: Data { (try? EngineJSON.encoder().encode(self)) ?? Data("null".utf8) }
  public var text: String { String(decoding: line, as: UTF8.self) }

  public subscript(_ key: String) -> JSONValue? { if case let .object(o) = self { return o[key] } else { return nil } }
  public var string: String? { if case let .string(s) = self { return s } else { return nil } }
  public var int: Int? { if case let .int(i) = self { return i } else { return nil } }
  public var bool: Bool? { if case let .bool(b) = self { return b } else { return nil } }
  public var array: [JSONValue]? { if case let .array(a) = self { return a } else { return nil } }

  func mapStrings(_ f: (String) -> String) -> JSONValue {
    // The letters of an encoded picture mean nothing; changing them would break it.
    if case let .object(o) = self, o["type"] == "image", o["mimeType"] != nil { return self }
    switch self {
    case let .string(s): return .string(f(s))
    case let .array(a): return .array(a.map { $0.mapStrings(f) })
    case let .object(o): return .object(o.mapValues { $0.mapStrings(f) })
    default: return self
    }
  }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral,
  ExpressibleByDictionaryLiteral {
  public init(stringLiteral v: String) { self = .string(v) }
  public init(integerLiteral v: Int) { self = .int(v) }
  public init(booleanLiteral v: Bool) { self = .bool(v) }
  public init(arrayLiteral v: JSONValue...) { self = .array(v) }
  public init(dictionaryLiteral v: (String, JSONValue)...) { self = .object(Dictionary(v, uniquingKeysWith: { $1 })) }
}
