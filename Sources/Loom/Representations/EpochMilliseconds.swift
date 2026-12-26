import Foundation
import LoomCore

/// Stores a `Date` as whole milliseconds since 1970-01-01 00:00:00 UTC in an `INTEGER` column.
public struct EpochMilliseconds: ColumnRepresentation, Hashable, Comparable {
  /// The stored integer. Equality, hashing and order are those of this value.
  public var milliseconds: Int64
  /// Creates the representation from a stored integer: milliseconds since 1970-01-01 00:00:00 UTC.
  public init(milliseconds: Int64) { self.milliseconds = milliseconds }

  /// Rounds to the nearest millisecond, a tie away from zero. A date that has no `Int64`
  /// millisecond value is clamped to `Int64.min` or `Int64.max`.
  public init(_ value: Date) {
    let scaled = (value.timeIntervalSince1970 * 1000).rounded()
    self.milliseconds = Int64(exactly: scaled) ?? (scaled < 0 ? .min : .max)
  }

  /// The date `milliseconds` after 1970-01-01 00:00:00 UTC.
  public var value: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

  /// `Int64`'s storage type, `INTEGER`.
  public static var defaultSQLStorageType: String { Int64.defaultSQLStorageType }

  /// Binds `milliseconds` as an integer.
  @DatabaseActor
  public static func bind(to stmt: borrowing StatementHandle, value: EpochMilliseconds, at index: Int32) throws {
    try Int64.bind(to: stmt, value: value.milliseconds, at: index)
  }

  /// Reads the column as `Int64`, with the errors `Int64.column(of:at:)` throws.
  @DatabaseActor
  public static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> EpochMilliseconds {
    EpochMilliseconds(milliseconds: try Int64.column(of: stmt, at: index))
  }

  /// The integer in decimal: `1700000000123`.
  public func asSQLLiteral() throws -> String { try milliseconds.asSQLLiteral() }

  /// Orders by `milliseconds`.
  public static func < (lhs: EpochMilliseconds, rhs: EpochMilliseconds) -> Bool {
    lhs.milliseconds < rhs.milliseconds
  }
}
