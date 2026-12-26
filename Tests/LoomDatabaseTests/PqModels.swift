// swift-format-ignore-file
//
// Models and support of the Phase 4 suites `ProjectionTests`, `NullSemanticsTests`, `NamedComparisonTests`,
// `QuerySendabilityTests` (`03-query-dsl.md` §11) and `ModelQueryTests` (the `Query` halves of `01` §11 and
// `02` §11).

import Foundation
import Loom

/// An application enum whose only stated conformance is `Bindable` (`03` §10, "a raw-value enum … needs nothing"):
/// the raw type supplies `bind` and `column`, and `NonNull` is the default.
enum PqKind: String, Bindable {
  case active
  case archived
}

/// A table with a nullable text column, a nullable integer column and two integer columns to compare with each other.
@Table("pq_item")
struct PqItem {
  typealias RawID = Int
  var id: ID
  var name: String
  var nick: String?
  var size: Int
  var rank: Int
  var score: Int?
  var kind: PqKind
  var flag: Bool?
}

/// A class that is not `Sendable`, for closures to capture (`03` §6.1 rule 2, §6.8 rule 38).
final class PqBox {
  var threshold: Int
  var prefix: String
  var descending: Bool

  init(threshold: Int, prefix: String = "/", descending: Bool = false) {
    self.threshold = threshold
    self.prefix = prefix
    self.descending = descending
  }
}

@DatabaseActor
enum PqSupport {
  /// The running example's tables, the representation and initial-value fixtures, and `PqItem`.
  static let schema = Schema(tables: [
    User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Represented.self, InitialValues.self,
    PqItem.self,
  ])

  /// `UserFile.selectList`, written out as `03` §5 does.
  nonisolated static let uf =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

  /// `PqItem.selectList`, written out.
  nonisolated static let item =
    #""pq_item"."id", "pq_item"."name", "pq_item"."nick", "pq_item"."size", "pq_item"."rank", "pq_item"."score", "#
    + #""pq_item"."kind", "pq_item"."flag""#

  /// An in-memory database opened by Loom with every table of `schema`.
  static func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  /// Five items with the keys 1 to 5:
  ///
  /// | id | name | nick | size | rank | score | kind     | flag  |
  /// |----|------|------|------|------|-------|----------|-------|
  /// | 1  | a    | x    | 5    | 5    | 5     | active   | true  |
  /// | 2  | b    | NULL | 10   | 3    | NULL  | archived | NULL  |
  /// | 3  | c    | z    | 15   | 20   | 20    | active   | false |
  /// | 4  | d    | NULL | 20   | 8    | 10    | archived | NULL  |
  /// | 5  | e    | x    | 10   | 12   | 10    | active   | true  |
  static func insertItems(on db: Database) async throws -> [PqItem] {
    try await db.insert(contentsOf: [
      PqItem.Draft(name: "a", nick: "x", size: 5, rank: 5, score: 5, kind: .active, flag: true),
      PqItem.Draft(name: "b", nick: nil, size: 10, rank: 3, score: nil, kind: .archived, flag: nil),
      PqItem.Draft(name: "c", nick: "z", size: 15, rank: 20, score: 20, kind: .active, flag: false),
      PqItem.Draft(name: "d", nick: nil, size: 20, rank: 8, score: 10, kind: .archived, flag: nil),
      PqItem.Draft(name: "e", nick: "x", size: 10, rank: 12, score: 10, kind: .active, flag: true),
    ])
  }
}
