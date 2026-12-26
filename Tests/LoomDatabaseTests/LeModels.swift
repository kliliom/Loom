// swift-format-ignore-file
//
// Models of `LiveErrorTests`, `LiveMarkingTests`, `LiveReplaceTests`, `LiveRelationshipPrecisionTests` and
// `LiveViewTests` (`08-live-objects.md` §11): the tables the running example lacks a column, a constraint or a
// shape for.

import Foundation
import Loom

// MARK: One type fails, the others refresh (§6.3 rule 16)

/// The `User` of the running example.
@Table("le_user")
struct LeUser {
  typealias RawID = Int
  var id: ID
  var name: String
}

/// The `UserFile` of the running example with a `String`-backed enum column, which the running example lacks.
/// Its key is not the rowid, so the type is refreshed at table level.
@Table("le_user_file")
struct LeUserFile {
  typealias RawID = UUID
  var id: ID
  var userID: LeUser.ID
  var status: Status
  var size: Int
}

// MARK: JSON-valued columns (`11-errors.md` §11)

/// A JSON document with an enum one key below its root.
struct LeProfile: Codable, Equatable, Sendable, JSONBindable {
  var status: Status
}

@Table("le_doc")
struct LeDoc {
  typealias RawID = Int
  var id: ID
  var title: String
  var profile: LeProfile
  @Column var statuses: [String: Status]
}

// MARK: Relationships that read the type's own table (§6.8 rule 32)

@Table("le_node")
struct LeNode {
  typealias RawID = Int
  var id: LeNode.ID
  var parentID: LeNode.ID?
  var name: String
  var children: [LeNode]
}

@Table("le_order")
struct LeOrder {
  typealias RawID = Int
  var id: ID
  var note: String
  var items: [LeOrderItem]
}

@Table("le_order_item")
struct LeOrderItem {
  typealias RawID = Int
  var id: ID
  var orderID: LeOrder.ID
  var label: String
}

// MARK: `REPLACE` conflicts (§6.8 rule 33)

/// The `account` table of `07-observation.md` §11: the key is the rowid.
@Table("le_account")
struct LeAccount {
  typealias RawID = Int
  var id: ID
  @Column(unique: true) var email: String
  var name: String
}

/// The same table with a `UUID` key, which is refreshed at table level.
@Table("le_uuid_account")
struct LeUUIDAccount {
  typealias RawID = UUID
  var id: ID
  @Column(unique: true) var email: String
  var name: String
}

// MARK: Views (§6.8 rule 30)

/// An identified view over `le_user` that does not yield a user named `hidden`.
@View("le_v_user")
struct LeUserView {
  var id: LeUser.ID
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "id", "name" FROM "le_user" WHERE "name" <> 'hidden'"#)
}

/// An identified view whose statement runs for as long as `le_knob` says: it counts to the knob's number for
/// every row it yields.
@View("le_v_slow")
struct LeSlowView {
  var id: LeUser.ID
  var name: String
  var work: Int
  static let definition: ViewDefinition = .sql(
    """
    SELECT "id", "name", (
      WITH RECURSIVE "c"("x") AS (
        SELECT 1 UNION ALL SELECT "x" + 1 FROM "c" WHERE "x" < (SELECT max("n") FROM "le_knob")
      )
      SELECT count(*) FROM "c"
    ) AS "work"
    FROM "le_user"
    """
  )
}

@Table("le_knob")
struct LeKnob {
  typealias RawID = Int
  var id: ID
  var n: Int
}

/// An identified view that reads the FTS5 table `le_note_fts`; both are created with raw DDL (`LeSupport.ftsDDL`).
/// Its one row holds the number of notes that match `hello`.
@View("le_v_note_matches")
struct LeNoteMatches {
  var id: Int
  var matches: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT 1 AS "id", count(*) AS "matches" FROM "le_note_fts" WHERE "le_note_fts" MATCH 'hello'"#
  )
}
