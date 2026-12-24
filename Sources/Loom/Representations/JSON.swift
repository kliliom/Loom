import LoomCore

/// Stores a `Codable` value as JSON text through LoomCore's `JSONBindable`.
public struct JSON<T: Codable & Sendable>: ColumnRepresentation, JSONBindable {
  public var value: T
  public init(_ value: T) { self.value = value }

  /// Single-value coding: the stored text is exactly `T`'s JSON. Written by hand, because the
  /// synthesised conformance of a one-property struct encodes `{"value": …}`.
  public init(from decoder: any Decoder) throws {
    value = try decoder.singleValueContainer().decode(T.self)
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(value)
  }
}

extension JSON: Equatable where T: Equatable {}
extension JSON: Hashable where T: Hashable {}
