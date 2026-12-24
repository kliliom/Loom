// swift-format-ignore-file
//
// Hand-written macro expansions (`13-roadmap.md` Phase 1): what `@Table` and `@View` generate for the
// inputs shown, written out as `01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.3
// and `05-relationships.md` §4 print it. The macro attributes are not applied here; each input is quoted
// in a comment above its expansion.
//
// Two expansions with lines changed by hand, which the macros never produce; both test targets compile this
// file. `Keyless` (`keylessTargetThrowsUnsupported`, `02-identifiers.md` §11) is the expansion of a keyed model
// whose schema lists no primary key while the type stays `Identified`. `MembershipNote` (`05-relationships.md`
// §5.4) carries a two-column foreign key and descriptor; the macros emit single-column keys only.

import Foundation
import Loom

/* Input:

@Table
struct Keyless {
  var id: Int
  var name: String
  var children: [KeylessChild]
}
*/
struct Keyless {
  var id: Int
  var name: String
  var children: [KeylessChild]

  // Member expansion:

  typealias ID = Int
  typealias Live = Loom.Live<Keyless>

  init(id: Int, name: String, children: [KeylessChild] = []) {
    self.id = id
    self.name = name
    self.children = children
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<Int>
    let name: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.name = LoomCore.ColumnExpression("name", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Keyless
    var id: Int?
    var name: String
    init(id: Int? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: Keyless) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Keyless
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Keyless: Loom.Record {
  static let tableName: String = "keyless"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "keyless")
  static let selectList: String = #""keyless"."id", "keyless"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Keyless {
    Keyless(
      id: try Int.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index),
      children: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Keyless], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.children, child: KeylessChild.self, inverse: nil, property: "children", on: database)
  }
}

extension Keyless: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""keyless"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id) }
  static let selectByIDSQL: String =
    #"SELECT "keyless"."id", "keyless"."name" FROM "keyless" WHERE "keyless"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "keyless" WHERE "keyless"."id" = ?"#
}

extension Keyless: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "keyless",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "name", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    // Hand-written, not macro output: the schema declares no primary key.
    primaryKey: [],
    autoincrement: false,
    foreignKeys: [],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

  static let insertSQL: String =
    #"INSERT INTO "keyless" ("id", "name") VALUES (?, ?) RETURNING "keyless"."id", "keyless"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "keyless" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "keyless"."id", "keyless"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Keyless) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Keyless: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "keyless" WHERE "keyless"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "keyless" SET "name" = ? WHERE "keyless"."id" = ? RETURNING "keyless"."id", "keyless"."name""#
  static func updateBinder(_ row: Keyless) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try Int.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "keyless" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "keyless"."id", "keyless"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Keyless: Equatable {}

/* Input:

@Table
struct MembershipNote {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var userID: User.ID
  @Column(references: .none) var groupID: Group.ID
  var text: String
  var squadID: Squad.ID { Squad.ID(userID: userID, groupID: groupID) }
}
*/
struct MembershipNote {
  typealias RawID = Int
  var id: ID
  var userID: User.ID
  var groupID: Group.ID
  var text: String
  var squadID: Squad.ID { Squad.ID(userID: userID, groupID: groupID) }

  // Member expansion:

  typealias ID = Loom.EntityID<MembershipNote, Int>
  typealias Live = Loom.Live<MembershipNote>

  init(id: ID, userID: User.ID, groupID: Group.ID, text: String) {
    self.id = id
    self.userID = userID
    self.groupID = groupID
    self.text = text
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let userID: LoomCore.ColumnExpression<User.ID>
    let groupID: LoomCore.ColumnExpression<Group.ID>
    let text: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.groupID = LoomCore.ColumnExpression("group_id", of: qualifier)
      self.text = LoomCore.ColumnExpression("text", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = MembershipNote
    var id: ID?
    var userID: User.ID
    var groupID: Group.ID
    var text: String
    init(id: ID? = nil, userID: User.ID, groupID: Group.ID, text: String) {
      self.id = id
      self.userID = userID
      self.groupID = groupID
      self.text = text
    }
    init(_ row: MembershipNote) {
      self.init(id: row.id, userID: row.userID, groupID: row.groupID, text: row.text)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = MembershipNote
    var userID: Loom.Field<User.ID> = .unset
    var groupID: Loom.Field<Group.ID> = .unset
    var text: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.userID { result.append(("\"user_id\"", value.managedBinder)) }
      if case .set(let value) = self.groupID { result.append(("\"group_id\"", value.managedBinder)) }
      if case .set(let value) = self.text { result.append(("\"text\"", value.managedBinder)) }
      return result
    }
  }
}

extension MembershipNote: Loom.Record {
  static let tableName: String = "membership_note"
  static let columnNames: [String] = ["id", "user_id", "group_id", "text"]
  static let columns: Columns = Columns(qualifier: "membership_note")
  static let selectList: String =
    #""membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> MembershipNote {
    MembershipNote(
      id: try ID.column(of: stmt, at: &index),
      userID: try User.ID.column(of: stmt, at: &index),
      groupID: try Group.ID.column(of: stmt, at: &index),
      text: try String.column(of: stmt, at: &index)
    )
  }
}

extension MembershipNote: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""membership_note"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text" FROM "membership_note" WHERE "membership_note"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "membership_note" WHERE "membership_note"."id" = ?"#
}

extension MembershipNote: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "membership_note",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "group_id", storage: .strict(Group.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "text", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    // Hand-written, not macro output: a two-column foreign key (`05-relationships.md` §5.4).
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["user_id", "group_id"], target: Squad.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(columns: ["user_id", "group_id"], target: Squad.self, keyPath: \MembershipNote.squadID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "membership_note" ("id", "user_id", "group_id", "text") VALUES (?, ?, ?, ?) RETURNING "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "membership_note" ("id", "user_id", "group_id", "text") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try Group.ID.bind(to: stmt, value: draft.groupID, at: &index)
      try String.bind(to: stmt, value: draft.text, at: &index)
    }
  }
  static func insertBinder(_ row: MembershipNote) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
      try String.bind(to: stmt, value: row.text, at: &index)
    }
  }
}

extension MembershipNote: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "membership_note" WHERE "membership_note"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "membership_note" SET "user_id" = ?, "group_id" = ?, "text" = ? WHERE "membership_note"."id" = ? RETURNING "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text""#
  static func updateBinder(_ row: MembershipNote) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
      try String.bind(to: stmt, value: row.text, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "membership_note" ("id", "user_id", "group_id", "text") VALUES (?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "group_id" = "excluded"."group_id", "text" = "excluded"."text" RETURNING "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text""#
  static let upsertUpdatesOnConflict = true
}

extension MembershipNote: Equatable {}
