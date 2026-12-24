// swift-format-ignore-file
//
// Hand-written macro expansions (`13-roadmap.md` Phase 1): what `@Table` and `@View` generate for the
// inputs shown, written out as `01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.3
// and `05-relationships.md` §4 print it. The macro attributes are not applied here; each input is quoted
// in a comment above its expansion.
//
// Key declaration forms of `02-identifiers.md` §4, `Favorite` and `Stamp` of `04-writes.md` §5.6 and §5.7,
// and a composite key whose columns are named like the parameters of `ID.bind` (`01` §6.8).

import Foundation
import Loom

/* Input:

@Table
struct Group {
  typealias RawID = Int
  var id: ID
  var name: String
}
*/
struct Group {
  typealias RawID = Int
  var id: ID
  var name: String

  // Member expansion:

  typealias ID = Loom.EntityID<Group, Int>
  typealias Live = Loom.Live<Group>

  init(id: ID, name: String) {
    self.id = id
    self.name = name
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let name: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.name = LoomCore.ColumnExpression("name", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Group
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: Group) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Group
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Group: Loom.Record {
  static let tableName: String = "group"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "group")
  static let selectList: String = #""group"."id", "group"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Group {
    Group(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index)
    )
  }
}

extension Group: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""group"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "group"."id", "group"."name" FROM "group" WHERE "group"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "group" WHERE "group"."id" = ?"#
}

extension Group: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "group",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "name", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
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
    #"INSERT INTO "group" ("id", "name") VALUES (?, ?) RETURNING "group"."id", "group"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "group" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "group"."id", "group"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Group) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Group: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "group" WHERE "group"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "group" SET "name" = ? WHERE "group"."id" = ? RETURNING "group"."id", "group"."name""#
  static func updateBinder(_ row: Group) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "group" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "group"."id", "group"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Group: Equatable {}

/* Input:

@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var role: String
}
*/
struct Membership {
  var userID: User.ID
  var groupID: Group.ID
  var role: String

  // Member expansion:

  struct ID: Loom.EntityIdentifier {
    var userID: User.ID
    var groupID: Group.ID
    init(userID: User.ID, groupID: Group.ID) {
      self.userID = userID
      self.groupID = groupID
    }
    static let columnCount: Int = 2
    @LoomCore.DatabaseActor
    func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
      try User.ID.bind(to: stmt, value: self.userID, at: &index)
      try Group.ID.bind(to: stmt, value: self.groupID, at: &index)
    }
    @LoomCore.DatabaseActor
    static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
      ID(
        userID: try User.ID.column(of: stmt, at: &index),
        groupID: try Group.ID.column(of: stmt, at: &index)
      )
    }
  }

  var id: ID {
    ID(userID: self.userID, groupID: self.groupID)
  }

  typealias Live = Loom.Live<Membership>

  init(userID: User.ID, groupID: Group.ID, role: String) {
    self.userID = userID
    self.groupID = groupID
    self.role = role
  }

  struct Columns: Loom.ColumnNamespace {
    let userID: LoomCore.ColumnExpression<User.ID>
    let groupID: LoomCore.ColumnExpression<Group.ID>
    let role: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.groupID = LoomCore.ColumnExpression("group_id", of: qualifier)
      self.role = LoomCore.ColumnExpression("role", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Membership
    var userID: User.ID
    var groupID: Group.ID
    var role: String
    init(userID: User.ID, groupID: Group.ID, role: String) {
      self.userID = userID
      self.groupID = groupID
      self.role = role
    }
    init(_ row: Membership) {
      self.init(userID: row.userID, groupID: row.groupID, role: row.role)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Membership
    var role: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.role { result.append(("\"role\"", value.managedBinder)) }
      return result
    }
  }
}

extension Membership: Loom.Record {
  static let tableName: String = "membership"
  static let columnNames: [String] = ["user_id", "group_id", "role"]
  static let columns: Columns = Columns(qualifier: "membership")
  static let selectList: String =
    #""membership"."user_id", "membership"."group_id", "membership"."role""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Membership {
    Membership(
      userID: try User.ID.column(of: stmt, at: &index),
      groupID: try Group.ID.column(of: stmt, at: &index),
      role: try String.column(of: stmt, at: &index)
    )
  }
}

extension Membership: Loom.Identified {
  static let primaryKeyColumns: [String] = ["user_id", "group_id"]
  static let primaryKeyPredicate: String = #""membership"."user_id" = ? AND "membership"."group_id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
}

extension Membership: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "membership",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "group_id", storage: .strict(Group.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "role", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["user_id", "group_id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["group_id"], target: Group.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Membership.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "group_id", target: Group.self, keyPath: \Membership.groupID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try Group.ID.bind(to: stmt, value: draft.groupID, at: &index)
      try String.bind(to: stmt, value: draft.role, at: &index)
    }
  }
  static func insertBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
      try String.bind(to: stmt, value: row.role, at: &index)
    }
  }
}

extension Membership: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static func updateBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.role, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT ("user_id", "group_id") DO UPDATE SET "role" = "excluded"."role" RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static let upsertUpdatesOnConflict = true
}

extension Membership: Equatable {}

/* Input:

@Table
struct Setting {
  var id: String
  var value: String
}
*/
struct Setting {
  var id: String
  var value: String

  // Member expansion:

  typealias ID = String
  typealias Live = Loom.Live<Setting>

  init(id: String, value: String) {
    self.id = id
    self.value = value
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<String>
    let value: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.value = LoomCore.ColumnExpression("value", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Setting
    var id: String
    var value: String
    init(id: String, value: String) {
      self.id = id
      self.value = value
    }
    init(_ row: Setting) {
      self.init(id: row.id, value: row.value)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Setting
    var value: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
      return result
    }
  }
}

extension Setting: Loom.Record {
  static let tableName: String = "setting"
  static let columnNames: [String] = ["id", "value"]
  static let columns: Columns = Columns(qualifier: "setting")
  static let selectList: String = #""setting"."id", "setting"."value""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Setting {
    Setting(
      id: try String.column(of: stmt, at: &index),
      value: try String.column(of: stmt, at: &index)
    )
  }
}

extension Setting: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""setting"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "setting"."id", "setting"."value" FROM "setting" WHERE "setting"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "setting" WHERE "setting"."id" = ?"#
}

extension Setting: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "setting",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "value", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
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
    #"INSERT INTO "setting" ("id", "value") VALUES (?, ?) RETURNING "setting"."id", "setting"."value""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "setting" ("id", "value") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "setting"."id", "setting"."value""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.value, at: &index)
    }
  }
  static func insertBinder(_ row: Setting) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.value, at: &index)
    }
  }
}

extension Setting: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "setting" WHERE "setting"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "setting" SET "value" = ? WHERE "setting"."id" = ? RETURNING "setting"."id", "setting"."value""#
  static func updateBinder(_ row: Setting) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.value, at: &index)
      try String.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "setting" ("id", "value") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "value" = "excluded"."value" RETURNING "setting"."id", "setting"."value""#
  static let upsertUpdatesOnConflict = true
}

extension Setting: Equatable {}

/* Input:

@Table
struct Counter {
  var id: Int
  var hits: Int
}
*/
struct Counter {
  var id: Int
  var hits: Int

  // Member expansion:

  typealias ID = Int
  typealias Live = Loom.Live<Counter>

  init(id: Int, hits: Int) {
    self.id = id
    self.hits = hits
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<Int>
    let hits: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.hits = LoomCore.ColumnExpression("hits", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Counter
    var id: Int?
    var hits: Int
    init(id: Int? = nil, hits: Int) {
      self.id = id
      self.hits = hits
    }
    init(_ row: Counter) {
      self.init(id: row.id, hits: row.hits)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Counter
    var hits: Loom.Field<Int> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.hits { result.append(("\"hits\"", value.managedBinder)) }
      return result
    }
  }
}

extension Counter: Loom.Record {
  static let tableName: String = "counter"
  static let columnNames: [String] = ["id", "hits"]
  static let columns: Columns = Columns(qualifier: "counter")
  static let selectList: String = #""counter"."id", "counter"."hits""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Counter {
    Counter(
      id: try Int.column(of: stmt, at: &index),
      hits: try Int.column(of: stmt, at: &index)
    )
  }
}

extension Counter: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""counter"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id) }
  static let selectByIDSQL: String =
    #"SELECT "counter"."id", "counter"."hits" FROM "counter" WHERE "counter"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "counter" WHERE "counter"."id" = ?"#
}

extension Counter: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "counter",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "hits", storage: .strict(Int.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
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
    #"INSERT INTO "counter" ("id", "hits") VALUES (?, ?) RETURNING "counter"."id", "counter"."hits""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "counter" ("id", "hits") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "counter"."id", "counter"."hits""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int?.bind(to: stmt, value: draft.id, at: &index)
      try Int.bind(to: stmt, value: draft.hits, at: &index)
    }
  }
  static func insertBinder(_ row: Counter) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.hits, at: &index)
    }
  }
}

extension Counter: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "counter" WHERE "counter"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "counter" SET "hits" = ? WHERE "counter"."id" = ? RETURNING "counter"."id", "counter"."hits""#
  static func updateBinder(_ row: Counter) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.hits, at: &index)
      try Int.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "counter" ("id", "hits") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "hits" = "excluded"."hits" RETURNING "counter"."id", "counter"."hits""#
  static let upsertUpdatesOnConflict = true
}

extension Counter: Equatable {}

/* Input:

@Table
struct LogLine {
  var message: String
  var at: Double
}
*/
struct LogLine {
  var message: String
  var at: Double

  // Member expansion:

  init(message: String, at: Double) {
    self.message = message
    self.at = at
  }

  struct Columns: Loom.ColumnNamespace {
    let message: LoomCore.ColumnExpression<String>
    let at: LoomCore.ColumnExpression<Double>
    init(qualifier: String) {
      self.message = LoomCore.ColumnExpression("message", of: qualifier)
      self.at = LoomCore.ColumnExpression("at", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = LogLine
    var message: String
    var at: Double
    init(message: String, at: Double) {
      self.message = message
      self.at = at
    }
    init(_ row: LogLine) {
      self.init(message: row.message, at: row.at)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = LogLine
    var message: Loom.Field<String> = .unset
    var at: Loom.Field<Double> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.message { result.append(("\"message\"", value.managedBinder)) }
      if case .set(let value) = self.at { result.append(("\"at\"", value.managedBinder)) }
      return result
    }
  }
}

extension LogLine: Loom.Record {
  static let tableName: String = "log_line"
  static let columnNames: [String] = ["message", "at"]
  static let columns: Columns = Columns(qualifier: "log_line")
  static let selectList: String = #""log_line"."message", "log_line"."at""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> LogLine {
    LogLine(
      message: try String.column(of: stmt, at: &index),
      at: try Double.column(of: stmt, at: &index)
    )
  }
}

extension LogLine: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "log_line",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "message", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "at", storage: .strict(Double.defaultSQLStorageType), nullable: false),
    ],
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
    #"INSERT INTO "log_line" ("message", "at") VALUES (?, ?) RETURNING "log_line"."message", "log_line"."at""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "log_line" ("message", "at") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "log_line"."message", "log_line"."at""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: draft.message, at: &index)
      try Double.bind(to: stmt, value: draft.at, at: &index)
    }
  }
  static func insertBinder(_ row: LogLine) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.message, at: &index)
      try Double.bind(to: stmt, value: row.at, at: &index)
    }
  }
}

extension LogLine: Equatable {}

/* Input:

@View("v_file_usage")
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
}
*/
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)

  // Member expansion:

  typealias ID = File.ID
  typealias Live = Loom.Live<FileUsage>

  init(id: File.ID, totalSize: Int) {
    self.id = id
    self.totalSize = totalSize
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<File.ID>
    let totalSize: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.totalSize = LoomCore.ColumnExpression("total_size", of: qualifier)
    }
  }
}

extension FileUsage: Loom.Record {
  static let tableName: String = "v_file_usage"
  static let columnNames: [String] = ["id", "total_size"]
  static let columns: Columns = Columns(qualifier: "v_file_usage")
  static let selectList: String = #""v_file_usage"."id", "v_file_usage"."total_size""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> FileUsage {
    FileUsage(
      id: try File.ID.column(of: stmt, at: &index),
      totalSize: try Int.column(of: stmt, at: &index)
    )
  }
}

extension FileUsage: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""v_file_usage"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
}

extension FileUsage: Loom.ViewRecord {}

extension FileUsage: Equatable {}

/* Input:

@Table
struct UserProfile {
  var id: User.ID
  var bio: String
}
*/
struct UserProfile {
  var id: User.ID
  var bio: String

  // Member expansion:

  typealias ID = User.ID
  typealias Live = Loom.Live<UserProfile>

  init(id: User.ID, bio: String) {
    self.id = id
    self.bio = bio
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<User.ID>
    let bio: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.bio = LoomCore.ColumnExpression("bio", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = UserProfile
    var id: User.ID
    var bio: String
    init(id: User.ID, bio: String) {
      self.id = id
      self.bio = bio
    }
    init(_ row: UserProfile) {
      self.init(id: row.id, bio: row.bio)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = UserProfile
    var bio: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.bio { result.append(("\"bio\"", value.managedBinder)) }
      return result
    }
  }
}

extension UserProfile: Loom.Record {
  static let tableName: String = "user_profile"
  static let columnNames: [String] = ["id", "bio"]
  static let columns: Columns = Columns(qualifier: "user_profile")
  static let selectList: String = #""user_profile"."id", "user_profile"."bio""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> UserProfile {
    UserProfile(
      id: try User.ID.column(of: stmt, at: &index),
      bio: try String.column(of: stmt, at: &index)
    )
  }
}

extension UserProfile: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""user_profile"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "user_profile"."id", "user_profile"."bio" FROM "user_profile" WHERE "user_profile"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "user_profile" WHERE "user_profile"."id" = ?"#
}

extension UserProfile: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "user_profile",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "bio", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "id", target: User.self, keyPath: \UserProfile.id, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "user_profile" ("id", "bio") VALUES (?, ?) RETURNING "user_profile"."id", "user_profile"."bio""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "user_profile" ("id", "bio") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "user_profile"."id", "user_profile"."bio""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.bio, at: &index)
    }
  }
  static func insertBinder(_ row: UserProfile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.bio, at: &index)
    }
  }
}

extension UserProfile: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "user_profile" WHERE "user_profile"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "user_profile" SET "bio" = ? WHERE "user_profile"."id" = ? RETURNING "user_profile"."id", "user_profile"."bio""#
  static func updateBinder(_ row: UserProfile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.bio, at: &index)
      try User.ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "user_profile" ("id", "bio") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "bio" = "excluded"."bio" RETURNING "user_profile"."id", "user_profile"."bio""#
  static let upsertUpdatesOnConflict = true
}

extension UserProfile: Equatable {}

/* Input:

@Table
struct Favorite {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var fileID: File.ID
}
*/
struct Favorite {
  var userID: User.ID
  var fileID: File.ID

  // Member expansion:

  struct ID: Loom.EntityIdentifier {
    var userID: User.ID
    var fileID: File.ID
    init(userID: User.ID, fileID: File.ID) {
      self.userID = userID
      self.fileID = fileID
    }
    static let columnCount: Int = 2
    @LoomCore.DatabaseActor
    func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
      try User.ID.bind(to: stmt, value: self.userID, at: &index)
      try File.ID.bind(to: stmt, value: self.fileID, at: &index)
    }
    @LoomCore.DatabaseActor
    static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
      ID(
        userID: try User.ID.column(of: stmt, at: &index),
        fileID: try File.ID.column(of: stmt, at: &index)
      )
    }
  }

  var id: ID {
    ID(userID: self.userID, fileID: self.fileID)
  }

  typealias Live = Loom.Live<Favorite>

  init(userID: User.ID, fileID: File.ID) {
    self.userID = userID
    self.fileID = fileID
  }

  struct Columns: Loom.ColumnNamespace {
    let userID: LoomCore.ColumnExpression<User.ID>
    let fileID: LoomCore.ColumnExpression<File.ID>
    init(qualifier: String) {
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Favorite
    var userID: User.ID
    var fileID: File.ID
    init(userID: User.ID, fileID: File.ID) {
      self.userID = userID
      self.fileID = fileID
    }
    init(_ row: Favorite) {
      self.init(userID: row.userID, fileID: row.fileID)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Favorite
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension Favorite: Loom.Record {
  static let tableName: String = "favorite"
  static let columnNames: [String] = ["user_id", "file_id"]
  static let columns: Columns = Columns(qualifier: "favorite")
  static let selectList: String = #""favorite"."user_id", "favorite"."file_id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Favorite {
    Favorite(
      userID: try User.ID.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index)
    )
  }
}

extension Favorite: Loom.Identified {
  static let primaryKeyColumns: [String] = ["user_id", "file_id"]
  static let primaryKeyPredicate: String = #""favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
}

extension Favorite: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "favorite",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["user_id", "file_id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Favorite.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \Favorite.fileID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) RETURNING "favorite"."user_id", "favorite"."file_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
    }
  }
  static func insertBinder(_ row: Favorite) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
    }
  }
}

extension Favorite: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
  static func updateBinder(_ row: Favorite) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) ON CONFLICT ("user_id", "file_id") DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id""#
  static let upsertUpdatesOnConflict = false
}

extension Favorite: Equatable {}

/* Input:

@Table
struct Stamp {
  typealias RawID = Int
  var id: ID
  @Column(default: .value("x"), insert: false) var tag: String
}
*/
struct Stamp {
  typealias RawID = Int
  var id: ID
  var tag: String

  // Member expansion:

  typealias ID = Loom.EntityID<Stamp, Int>
  typealias Live = Loom.Live<Stamp>

  init(id: ID, tag: String) {
    self.id = id
    self.tag = tag
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let tag: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.tag = LoomCore.ColumnExpression("tag", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Stamp
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: Stamp) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Stamp
    var tag: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.tag { result.append(("\"tag\"", value.managedBinder)) }
      return result
    }
  }
}

extension Stamp: Loom.Record {
  static let tableName: String = "stamp"
  static let columnNames: [String] = ["id", "tag"]
  static let columns: Columns = Columns(qualifier: "stamp")
  static let selectList: String = #""stamp"."id", "stamp"."tag""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Stamp {
    Stamp(
      id: try ID.column(of: stmt, at: &index),
      tag: try String.column(of: stmt, at: &index)
    )
  }
}

extension Stamp: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""stamp"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "stamp"."id", "stamp"."tag" FROM "stamp" WHERE "stamp"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "stamp" WHERE "stamp"."id" = ?"#
}

extension Stamp: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "stamp",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "tag", storage: .strict(String.defaultSQLStorageType), nullable: false, defaultSQL: try! ("x" as String).asSQLLiteral()),
    ],
    primaryKey: ["id"],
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
    #"INSERT INTO "stamp" ("id") VALUES (?) RETURNING "stamp"."id", "stamp"."tag""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: Stamp) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension Stamp: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "stamp" WHERE "stamp"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "stamp" SET "tag" = ? WHERE "stamp"."id" = ? RETURNING "stamp"."id", "stamp"."tag""#
  static func updateBinder(_ row: Stamp) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.tag, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#
  static let upsertUpdatesOnConflict = false
}

extension Stamp: Equatable {}

/* Input:

@Table
struct Coupon {
  @Column(primaryKey: true) var code: String
  var discount: Int
}
*/
struct Coupon {
  var code: String
  var discount: Int

  // Member expansion:

  typealias ID = String
  var id: ID { self.code }
  typealias Live = Loom.Live<Coupon>

  init(code: String, discount: Int) {
    self.code = code
    self.discount = discount
  }

  struct Columns: Loom.ColumnNamespace {
    let code: LoomCore.ColumnExpression<String>
    let discount: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.code = LoomCore.ColumnExpression("code", of: qualifier)
      self.discount = LoomCore.ColumnExpression("discount", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Coupon
    var code: String
    var discount: Int
    init(code: String, discount: Int) {
      self.code = code
      self.discount = discount
    }
    init(_ row: Coupon) {
      self.init(code: row.code, discount: row.discount)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Coupon
    var discount: Loom.Field<Int> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.discount { result.append(("\"discount\"", value.managedBinder)) }
      return result
    }
  }
}

extension Coupon: Loom.Record {
  static let tableName: String = "coupon"
  static let columnNames: [String] = ["code", "discount"]
  static let columns: Columns = Columns(qualifier: "coupon")
  static let selectList: String = #""coupon"."code", "coupon"."discount""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Coupon {
    Coupon(
      code: try String.column(of: stmt, at: &index),
      discount: try Int.column(of: stmt, at: &index)
    )
  }
}

extension Coupon: Loom.Identified {
  static let primaryKeyColumns: [String] = ["code"]
  static let primaryKeyPredicate: String = #""coupon"."code" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "coupon"."code", "coupon"."discount" FROM "coupon" WHERE "coupon"."code" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "coupon" WHERE "coupon"."code" = ?"#
}

extension Coupon: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "coupon",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "code", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "discount", storage: .strict(Int.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["code"],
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
    #"INSERT INTO "coupon" ("code", "discount") VALUES (?, ?) RETURNING "coupon"."code", "coupon"."discount""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "coupon" ("code", "discount") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "coupon"."code", "coupon"."discount""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: draft.code, at: &index)
      try Int.bind(to: stmt, value: draft.discount, at: &index)
    }
  }
  static func insertBinder(_ row: Coupon) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.code, at: &index)
      try Int.bind(to: stmt, value: row.discount, at: &index)
    }
  }
}

extension Coupon: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "coupon" WHERE "coupon"."code" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "coupon" SET "discount" = ? WHERE "coupon"."code" = ? RETURNING "coupon"."code", "coupon"."discount""#
  static func updateBinder(_ row: Coupon) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.discount, at: &index)
      try String.bind(to: stmt, value: row.code, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "coupon" ("code", "discount") VALUES (?, ?) ON CONFLICT ("code") DO UPDATE SET "discount" = "excluded"."discount" RETURNING "coupon"."code", "coupon"."discount""#
  static let upsertUpdatesOnConflict = true
}

extension Coupon: Equatable {}

/* Input:

@Table
struct Ticket {
  typealias RawID = String
  var id: ID
  var title: String
}
*/
struct Ticket {
  typealias RawID = String
  var id: ID
  var title: String

  // Member expansion:

  typealias ID = Loom.EntityID<Ticket, String>
  typealias Live = Loom.Live<Ticket>

  init(id: ID, title: String) {
    self.id = id
    self.title = title
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let title: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.title = LoomCore.ColumnExpression("title", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Ticket
    var id: ID
    var title: String
    init(id: ID, title: String) {
      self.id = id
      self.title = title
    }
    init(_ row: Ticket) {
      self.init(id: row.id, title: row.title)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Ticket
    var title: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.title { result.append(("\"title\"", value.managedBinder)) }
      return result
    }
  }
}

extension Ticket: Loom.Record {
  static let tableName: String = "ticket"
  static let columnNames: [String] = ["id", "title"]
  static let columns: Columns = Columns(qualifier: "ticket")
  static let selectList: String = #""ticket"."id", "ticket"."title""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Ticket {
    Ticket(
      id: try ID.column(of: stmt, at: &index),
      title: try String.column(of: stmt, at: &index)
    )
  }
}

extension Ticket: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""ticket"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "ticket"."id", "ticket"."title" FROM "ticket" WHERE "ticket"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "ticket" WHERE "ticket"."id" = ?"#
}

extension Ticket: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "ticket",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "title", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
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
    #"INSERT INTO "ticket" ("id", "title") VALUES (?, ?) RETURNING "ticket"."id", "ticket"."title""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "ticket" ("id", "title") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "ticket"."id", "ticket"."title""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.title, at: &index)
    }
  }
  static func insertBinder(_ row: Ticket) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.title, at: &index)
    }
  }
}

extension Ticket: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "ticket" WHERE "ticket"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "ticket" SET "title" = ? WHERE "ticket"."id" = ? RETURNING "ticket"."id", "ticket"."title""#
  static func updateBinder(_ row: Ticket) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.title, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "ticket" ("id", "title") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "title" = "excluded"."title" RETURNING "ticket"."id", "ticket"."title""#
  static let upsertUpdatesOnConflict = true
}

extension Ticket: Equatable {}

/* Input:

@Table
struct Serial {
  typealias RawID = Int
  @Column(autoincrement: true) var id: ID
  var label: String
}
*/
struct Serial {
  typealias RawID = Int
  var id: ID
  var label: String

  // Member expansion:

  typealias ID = Loom.EntityID<Serial, Int>
  typealias Live = Loom.Live<Serial>

  init(id: ID, label: String) {
    self.id = id
    self.label = label
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let label: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.label = LoomCore.ColumnExpression("label", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Serial
    var id: ID?
    var label: String
    init(id: ID? = nil, label: String) {
      self.id = id
      self.label = label
    }
    init(_ row: Serial) {
      self.init(id: row.id, label: row.label)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Serial
    var label: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.label { result.append(("\"label\"", value.managedBinder)) }
      return result
    }
  }
}

extension Serial: Loom.Record {
  static let tableName: String = "serial"
  static let columnNames: [String] = ["id", "label"]
  static let columns: Columns = Columns(qualifier: "serial")
  static let selectList: String = #""serial"."id", "serial"."label""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Serial {
    Serial(
      id: try ID.column(of: stmt, at: &index),
      label: try String.column(of: stmt, at: &index)
    )
  }
}

extension Serial: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""serial"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "serial"."id", "serial"."label" FROM "serial" WHERE "serial"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "serial" WHERE "serial"."id" = ?"#
}

extension Serial: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "serial",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "label", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: true,
    foreignKeys: [],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

  static let insertSQL: String =
    #"INSERT INTO "serial" ("id", "label") VALUES (?, ?) RETURNING "serial"."id", "serial"."label""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "serial" ("id", "label") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "serial"."id", "serial"."label""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.label, at: &index)
    }
  }
  static func insertBinder(_ row: Serial) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.label, at: &index)
    }
  }
}

extension Serial: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "serial" WHERE "serial"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "serial" SET "label" = ? WHERE "serial"."id" = ? RETURNING "serial"."id", "serial"."label""#
  static func updateBinder(_ row: Serial) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.label, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "serial" ("id", "label") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "label" = "excluded"."label" RETURNING "serial"."id", "serial"."label""#
  static let upsertUpdatesOnConflict = true
}

extension Serial: Equatable {}

/* Input:

@Table(withoutRowID: true)
struct Ledger {
  typealias RawID = Int
  var id: ID
  var note: String
}
*/
struct Ledger {
  typealias RawID = Int
  var id: ID
  var note: String

  // Member expansion:

  typealias ID = Loom.EntityID<Ledger, Int>
  typealias Live = Loom.Live<Ledger>

  init(id: ID, note: String) {
    self.id = id
    self.note = note
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let note: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.note = LoomCore.ColumnExpression("note", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Ledger
    var id: ID
    var note: String
    init(id: ID, note: String) {
      self.id = id
      self.note = note
    }
    init(_ row: Ledger) {
      self.init(id: row.id, note: row.note)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Ledger
    var note: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.note { result.append(("\"note\"", value.managedBinder)) }
      return result
    }
  }
}

extension Ledger: Loom.Record {
  static let tableName: String = "ledger"
  static let columnNames: [String] = ["id", "note"]
  static let columns: Columns = Columns(qualifier: "ledger")
  static let selectList: String = #""ledger"."id", "ledger"."note""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Ledger {
    Ledger(
      id: try ID.column(of: stmt, at: &index),
      note: try String.column(of: stmt, at: &index)
    )
  }
}

extension Ledger: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""ledger"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "ledger"."id", "ledger"."note" FROM "ledger" WHERE "ledger"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "ledger" WHERE "ledger"."id" = ?"#
}

extension Ledger: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "ledger",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "note", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: true
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

  static let insertSQL: String =
    #"INSERT INTO "ledger" ("id", "note") VALUES (?, ?) RETURNING "ledger"."id", "ledger"."note""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "ledger" ("id", "note") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "ledger"."id", "ledger"."note""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.note, at: &index)
    }
  }
  static func insertBinder(_ row: Ledger) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.note, at: &index)
    }
  }
}

extension Ledger: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "ledger" WHERE "ledger"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "ledger" SET "note" = ? WHERE "ledger"."id" = ? RETURNING "ledger"."id", "ledger"."note""#
  static func updateBinder(_ row: Ledger) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.note, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "ledger" ("id", "note") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "note" = "excluded"."note" RETURNING "ledger"."id", "ledger"."note""#
  static let upsertUpdatesOnConflict = true
}

extension Ledger: Equatable {}

/* Input:

@Table
struct Slot {
  @Column(primaryKey: true) var index: Int
  @Column(primaryKey: true) var stmt: String
  @Column(primaryKey: true) var result: Int
  var value: String
}
*/
struct Slot {
  var index: Int
  var stmt: String
  var result: Int
  var value: String

  // Member expansion:

  struct ID: Loom.EntityIdentifier {
    var index: Int
    var stmt: String
    var result: Int
    init(index: Int, stmt: String, result: Int) {
      self.index = index
      self.stmt = stmt
      self.result = result
    }
    static let columnCount: Int = 3
    @LoomCore.DatabaseActor
    func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
      try Int.bind(to: stmt, value: self.index, at: &index)
      try String.bind(to: stmt, value: self.stmt, at: &index)
      try Int.bind(to: stmt, value: self.result, at: &index)
    }
    @LoomCore.DatabaseActor
    static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
      ID(
        index: try Int.column(of: stmt, at: &index),
        stmt: try String.column(of: stmt, at: &index),
        result: try Int.column(of: stmt, at: &index)
      )
    }
  }

  var id: ID {
    ID(index: self.index, stmt: self.stmt, result: self.result)
  }

  typealias Live = Loom.Live<Slot>

  init(index: Int, stmt: String, result: Int, value: String) {
    self.index = index
    self.stmt = stmt
    self.result = result
    self.value = value
  }

  struct Columns: Loom.ColumnNamespace {
    let index: LoomCore.ColumnExpression<Int>
    let stmt: LoomCore.ColumnExpression<String>
    let result: LoomCore.ColumnExpression<Int>
    let value: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.index = LoomCore.ColumnExpression("index", of: qualifier)
      self.stmt = LoomCore.ColumnExpression("stmt", of: qualifier)
      self.result = LoomCore.ColumnExpression("result", of: qualifier)
      self.value = LoomCore.ColumnExpression("value", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Slot
    var index: Int
    var stmt: String
    var result: Int
    var value: String
    init(index: Int, stmt: String, result: Int, value: String) {
      self.index = index
      self.stmt = stmt
      self.result = result
      self.value = value
    }
    init(_ row: Slot) {
      self.init(index: row.index, stmt: row.stmt, result: row.result, value: row.value)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Slot
    var value: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
      return result
    }
  }
}

extension Slot: Loom.Record {
  static let tableName: String = "slot"
  static let columnNames: [String] = ["index", "stmt", "result", "value"]
  static let columns: Columns = Columns(qualifier: "slot")
  static let selectList: String = #""slot"."index", "slot"."stmt", "slot"."result", "slot"."value""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Slot {
    Slot(
      index: try Int.column(of: stmt, at: &index),
      stmt: try String.column(of: stmt, at: &index),
      result: try Int.column(of: stmt, at: &index),
      value: try String.column(of: stmt, at: &index)
    )
  }
}

extension Slot: Loom.Identified {
  static let primaryKeyColumns: [String] = ["index", "stmt", "result"]
  static let primaryKeyPredicate: String = #""slot"."index" = ? AND "slot"."stmt" = ? AND "slot"."result" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "slot"."index", "slot"."stmt", "slot"."result", "slot"."value" FROM "slot" WHERE "slot"."index" = ? AND "slot"."stmt" = ? AND "slot"."result" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "slot" WHERE "slot"."index" = ? AND "slot"."stmt" = ? AND "slot"."result" = ?"#
}

extension Slot: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "slot",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "index", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "stmt", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "result", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "value", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["index", "stmt", "result"],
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
    #"INSERT INTO "slot" ("index", "stmt", "result", "value") VALUES (?, ?, ?, ?) RETURNING "slot"."index", "slot"."stmt", "slot"."result", "slot"."value""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "slot" ("index", "stmt", "result", "value") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "slot"."index", "slot"."stmt", "slot"."result", "slot"."value""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: draft.index, at: &index)
      try String.bind(to: stmt, value: draft.stmt, at: &index)
      try Int.bind(to: stmt, value: draft.result, at: &index)
      try String.bind(to: stmt, value: draft.value, at: &index)
    }
  }
  static func insertBinder(_ row: Slot) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.index, at: &index)
      try String.bind(to: stmt, value: row.stmt, at: &index)
      try Int.bind(to: stmt, value: row.result, at: &index)
      try String.bind(to: stmt, value: row.value, at: &index)
    }
  }
}

extension Slot: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "slot" WHERE "slot"."index" = ? AND "slot"."stmt" = ? AND "slot"."result" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "slot" SET "value" = ? WHERE "slot"."index" = ? AND "slot"."stmt" = ? AND "slot"."result" = ? RETURNING "slot"."index", "slot"."stmt", "slot"."result", "slot"."value""#
  static func updateBinder(_ row: Slot) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.value, at: &index)
      try Int.bind(to: stmt, value: row.index, at: &index)
      try String.bind(to: stmt, value: row.stmt, at: &index)
      try Int.bind(to: stmt, value: row.result, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "slot" ("index", "stmt", "result", "value") VALUES (?, ?, ?, ?) ON CONFLICT ("index", "stmt", "result") DO UPDATE SET "value" = "excluded"."value" RETURNING "slot"."index", "slot"."stmt", "slot"."result", "slot"."value""#
  static let upsertUpdatesOnConflict = true
}

extension Slot: Equatable {}
