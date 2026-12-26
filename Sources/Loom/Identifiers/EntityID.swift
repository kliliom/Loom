import Foundation
import LoomCore

/// A primary-key value tagged with the entity it identifies.
///
/// `User.ID` and `File.ID` are different types even when both wrap `Int`, so a
/// `File.ID` cannot be passed where a `User.ID` is expected and a query predicate
/// cannot compare the two columns by accident.
///
/// Storage is the raw value's storage: `EntityID<User, Int>` is an `INTEGER`,
/// `EntityID<File, UUID>` a 16-byte `BLOB`. The type adds no bytes and no indirection.
///
/// ```swift
/// let userID = User.ID(rawValue: 7)
/// let fileID = File.ID(UUID())
/// let rows = try await db.from(UserFile.self)
///   .where { $0.userID == userID && $0.fileID == fileID }
///   .fetch()
/// // `$0.userID == fileID` does not compile: `User.ID` and `File.ID` are different types.
/// ```
public struct EntityID<Entity: Record, RawValue: Bindable & Hashable>:
  RawRepresentable, Hashable, Sendable, Bindable, EntityIdentifier, CustomStringConvertible
{
  /// The stored key value.
  public var rawValue: RawValue

  /// Creates an identifier from a raw key value. Never fails.
  public init(rawValue: RawValue) { self.rawValue = rawValue }

  /// Creates an identifier from a raw key value. Unlabelled form of `init(rawValue:)`.
  public init(_ rawValue: RawValue) { self.rawValue = rawValue }

  /// `"User#42"`, `"UserFile#3B2C…"`. Used in `LoomORMError.notFound` and `.staleEntity` messages.
  public var description: String { "\(Entity.self)#\(rawValue)" }
}

// `Bindable` witnesses (`bind`, `column`, `asSQLLiteral`, `defaultSQLStorageType`) come from
// LoomCore's `extension Bindable where Self: RawRepresentable, RawValue: Bindable`
// (Bindable+RawRepresentable.swift). `defaultSQLStorageType` is `RawValue.defaultSQLStorageType`.
// `EntityIdentifier` witnesses come from `extension EntityIdentifier where Self: Bindable`.

// Coding is written out. The compiler would otherwise synthesise keyed coding from the stored
// property and produce `{"rawValue": 42}`; the standard library's single-value defaults exist
// only for concrete raw types (`RawValue == Int`, `== String`, …), not for a generic `RawValue`.

extension EntityID: Encodable where RawValue: Encodable {
  /// Encodes exactly as `rawValue` does: `42`, `"3B2C1A00-…"`.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

extension EntityID: Decodable where RawValue: Decodable {
  /// Decodes a single value of `RawValue`, the form `encode(to:)` writes.
  public init(from decoder: any Decoder) throws {
    self.init(rawValue: try decoder.singleValueContainer().decode(RawValue.self))
  }
}

/// Lets `[User.ID: T]` encode as a JSON object (`{"42": …}`) when the raw value is `Int` or
/// `String`. `UUID` is not `CodingKeyRepresentable`, so `[UserFile.ID: T]` encodes as
/// `[UUID: T]` does: a flat array of alternating keys and values.
extension EntityID: CodingKeyRepresentable where RawValue: CodingKeyRepresentable {
  /// The raw value's coding key.
  public var codingKey: any CodingKey { rawValue.codingKey }
  /// Creates an identifier from the coding key of its raw value; `nil` when `RawValue` rejects the key.
  public init?<T: CodingKey>(codingKey: T) {
    guard let rawValue = RawValue(codingKey: codingKey) else { return nil }
    self.init(rawValue: rawValue)
  }
}

extension EntityID: Comparable where RawValue: Comparable {
  /// Orders by raw value.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension EntityID: ExpressibleByIntegerLiteral where RawValue == Int {
  /// Allows `let id: User.ID = 42` in fixtures and tests.
  public init(integerLiteral value: Int) { self.init(rawValue: value) }
}

extension EntityID where RawValue == UUID {
  /// Creates an identifier with a fresh random UUID. Same as `ID(UUID())`.
  public init() { self.init(rawValue: UUID()) }
}
