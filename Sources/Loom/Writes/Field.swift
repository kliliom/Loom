import LoomCore

/// One column of a `Patch`: either left alone or set to a value.
///
/// `.unset` means "do not touch this column". `.set(value)` writes `value`; for an optional
/// column `.set(nil)` writes `NULL`. The two are different states, which is why `Field` does
/// *not* conform to `ExpressibleByNilLiteral`: if `patch.deletedAt = nil` compiled, it would have
/// to mean either "clear the column" or "leave it alone", and whichever one the library picked,
/// half of all call sites would silently do the wrong thing (the zero-value pitfall known from GORM).
/// Both intents are spelled out instead:
///
/// ```swift
/// @Table
/// struct Entry {
///   typealias RawID = Int
///   var id: ID
///   var payload: String
///   var deletedAt: Date?
/// }
///
/// func restore(_ id: Entry.ID, in db: Database) async throws {
///   _ = try await db.update(id) { patch in
///     patch.deletedAt = .set(nil)  // writes NULL
///     patch.payload = .unset       // explicit no-op; same as not mentioning it
///   }
/// }
/// ```
public enum Field<Value: Sendable>: Sendable {
  /// The column is not part of the update.
  case unset
  /// The column is set to `value` (`NULL` when `value` is a `nil` optional).
  case set(Value)

  /// `true` for `.set`, including `.set(nil)`.
  public var isSet: Bool {
    if case .set = self { return true }
    return false
  }

  /// Applies `transform` to a set value; `.unset` stays `.unset`.
  public func map<U: Sendable>(_ transform: (Value) throws -> U) rethrows -> Field<U> {
    switch self {
    case .unset: return .unset
    case .set(let value): return .set(try transform(value))
    }
  }
}

extension Field: Equatable where Value: Equatable {}
extension Field: Hashable where Value: Hashable {}
