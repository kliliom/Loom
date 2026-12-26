import LoomCore

/// Stores a `Codable` value as JSON text through LoomCore's `JSONBindable`.
public struct JSON<T: Codable & Sendable>: ColumnRepresentation, JSONBindable {
  /// The model value.
  public var value: T
  /// Wraps a model value for binding.
  public init(_ value: T) { self.value = value }

  /// Single-value coding: the stored text is exactly `T`'s JSON. Written by hand, because the
  /// synthesised conformance of a one-property struct encodes `{"value": …}`.
  public init(from decoder: any Decoder) throws {
    value = try decoder.singleValueContainer().decode(T.self)
  }
  /// Encodes `value` alone, as a single value.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(value)
  }
}

extension JSON: Equatable where T: Equatable {}
extension JSON: Hashable where T: Hashable {}
