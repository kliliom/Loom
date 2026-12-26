import Foundation
import LoomCore

/// Stores a `UUID` as its 36-character text form in upper case
/// (`E621E1F8-C36C-495A-93FC-0C247A3E6E5F`), for schemas that keep UUIDs as strings.
public struct UUIDText: ColumnRepresentation, Hashable {
  /// The model value.
  public var value: UUID
  /// Wraps a model value for binding.
  public init(_ value: UUID) { self.value = value }

  /// `TEXT`.
  public static var defaultSQLStorageType: String { "TEXT" }

  /// Binds `value.uuidString`, which is upper case.
  @DatabaseActor
  public static func bind(to stmt: borrowing StatementHandle, value: UUIDText, at index: Int32) throws {
    try String.bind(to: stmt, value: value.value.uuidString, at: index)
  }

  /// Reads `TEXT` in either letter case. Text that is not a UUID string throws
  /// `LoomError.core(.typeMappingFailed, …)` with a message that holds no part of the text.
  @DatabaseActor
  public static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> UUIDText {
    let text = try String.column(of: stmt, at: index)
    guard let uuid = UUID(uuidString: text) else {
      throw LoomError.core(
        .typeMappingFailed,
        message: "Column at index \(index) holds text that is not a UUID string, cannot return UUIDText."
      )
    }
    return UUIDText(uuid)
  }

  /// The upper-case text as a string literal: `'E621E1F8-C36C-495A-93FC-0C247A3E6E5F'`.
  public func asSQLLiteral() throws -> String { try value.uuidString.asSQLLiteral() }
}
