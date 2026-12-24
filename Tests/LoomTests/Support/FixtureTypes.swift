import Foundation
import Loom

// Column types the fixture models use, shared by the hand-written expansions and the macro models.

/// A column type that is `Equatable` and not `Hashable` (`05` §11, `recordsNeedNotBeHashable`).
struct Mood: Codable, Equatable, Sendable, JSONBindable {
  var level: Int
}

/// A `String`-backed enum column.
enum Status: String, Bindable, Codable, Sendable {
  case draft
  case published
}

/// Constants referenced by `default: .value(…)` (`01` §6.9 rule 1).
enum DefaultValues {
  static let bytes = Data([0xDE, 0xAD])
  static let uuid = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
  static let epoch = Date(timeIntervalSince1970: 0)
  static let noTags: [String] = []
  static let counts: [String: Int] = ["a": 1]
}

/// A custom `Bindable` whose storage spelling SQLite's STRICT tables do not know: `.any`.
struct Opaque: Bindable, Hashable {
  var text: String
  static var defaultSQLStorageType: String { "OPAQUE" }
  @DatabaseActor
  static func bind(to stmt: borrowing StatementHandle, value: Opaque, at index: Int32) throws {
    try String.bind(to: stmt, value: value.text, at: index)
  }
  @DatabaseActor
  static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> Opaque {
    Opaque(text: try String.column(of: stmt, at: index))
  }
  func asSQLLiteral() throws -> String { try text.asSQLLiteral() }
}
