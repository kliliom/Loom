// swift-format-ignore-file
//
// Models of the `WritesTests` suite (`04-writes.md` §11) that the shared fixtures do not have.

import Foundation
import Loom
import LoomCore

/// A non-key `UNIQUE` column (`upsertNonKeyUniqueThrows`, §6.7 rule 1).
@Table("wr_account")
struct WrAccount {
  typealias RawID = Int
  var id: ID
  @Column(unique: true) var email: String
  var name: String
}

/// The `update: false`-only table: nothing to update, and a `DO NOTHING` upsert (§6.3 rule 7, §6.7 rule 4).
@Table("wr_badge")
struct WrBadge {
  typealias RawID = Int
  var id: ID
  @Column(update: false) var label: String
}

/// An `insert: false` column beside an ordinary one (`insertFalseColumnUsesDatabaseDefault`, §6.2 rule 5).
@Table("wr_labelled")
struct WrLabelled {
  typealias RawID = Int
  var id: ID
  var name: String
  @Column(default: .value("x"), insert: false) var tag: String
}

/// Every non-key column is `insert: false` with a default, and none is updatable (`keyOnlyInsertList`).
@Table("wr_seal")
struct WrSeal {
  typealias RawID = Int
  var id: ID
  @Column(default: .value("x"), insert: false, update: false) var tag: String
  @Column(default: .value(3), insert: false, update: false) var weight: Int
}

/// The table `counter` of `versionOnlyTypeStillUpdates`: the key and a version column.
@Table("counter")
struct WrCounter {
  typealias RawID = Int
  var id: ID
  @Column(version: true) var revision: Int
}

/// A column named `excluded` (`upsertWithColumnNamedExcluded`, §6.7 rule 2).
@Table("wr_flagged")
struct WrFlagged {
  typealias RawID = Int
  var id: ID
  var excluded: String
}

/// Counts `rowDidChange` (`updateRowWithNothingToUpdateReadsStoredRow`, §6.3 rule 7).
@DatabaseActor
final class WrChangeCounter: Database.Service {
  var changes = 0
  override class var usesChangeTracking: Bool { true }
  override func rowDidChange(_ change: Database.RowChange) { changes += 1 }
}

/// A nonisolated `Sendable` caller of `delete(_:ids:)` (`deleteIDsAcceptsSendableCollections`, `02` §3).
struct WrDeleter: Sendable {
  let db: Database

  nonisolated func delete(array: [User.ID]) async throws -> Int {
    try await db.delete(User.self, ids: array)
  }
  nonisolated func delete(set: Set<User.ID>) async throws -> Int {
    try await db.delete(User.self, ids: set)
  }
  nonisolated func delete(slice: ArraySlice<User.ID>) async throws -> Int {
    try await db.delete(User.self, ids: slice)
  }
  nonisolated func delete(keysOf names: [User.ID: String]) async throws -> Int {
    try await db.delete(User.self, ids: names.keys)
  }
}

// MARK: Two hand-written conformances on one table (`upsertFormComesFromTheFlag`, §6.7 rule 4)
//
// What `@Table("wr_flag")` generates for
//
//   struct WrFlag… {
//     typealias RawID = Int
//     var id: ID
//     @Column(default: .value("x"), insert: false) var tag: String
//   }
//
// written out by hand (the shape of `Stamp` in `Tests/LoomTests/Fixtures/KeyForms.swift`). The two types are the
// same text: a real `UPDATE` as `updateSQL` and the same `DO NOTHING` text as `upsertSQL`. They differ in
// `upsertUpdatesOnConflict` alone, which the macro would never do: `WrFlagNothing` says `false`, as the macro does
// for this shape, and `WrFlagUpdates` says `true`.

struct WrFlagNothing {
  typealias RawID = Int
  var id: ID
  var tag: String

  typealias ID = Loom.EntityID<WrFlagNothing, Int>
  typealias Live = Loom.Live<WrFlagNothing>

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
    typealias OwningRecord = WrFlagNothing
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: WrFlagNothing) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = WrFlagNothing
    var tag: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.tag { result.append(("\"tag\"", value.managedBinder)) }
      return result
    }
  }
}

extension WrFlagNothing: Loom.Record {
  static let tableName: String = "wr_flag"
  static let columnNames: [String] = ["id", "tag"]
  static let columns: Columns = Columns(qualifier: "wr_flag")
  static let selectList: String = #""wr_flag"."id", "wr_flag"."tag""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> WrFlagNothing {
    WrFlagNothing(
      id: try ID.column(of: stmt, at: &index),
      tag: try String.column(of: stmt, at: &index)
    )
  }
}

extension WrFlagNothing: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""wr_flag"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "wr_flag"."id", "wr_flag"."tag" FROM "wr_flag" WHERE "wr_flag"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "wr_flag" WHERE "wr_flag"."id" = ?"#
}

extension WrFlagNothing: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "wr_flag",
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
    #"INSERT INTO "wr_flag" ("id") VALUES (?) RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "wr_flag" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: WrFlagNothing) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension WrFlagNothing: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "wr_flag" WHERE "wr_flag"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "wr_flag" SET "tag" = ? WHERE "wr_flag"."id" = ? RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static func updateBinder(_ row: WrFlagNothing) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.tag, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "wr_flag" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static let upsertUpdatesOnConflict = false
}

extension WrFlagNothing: Equatable {}

struct WrFlagUpdates {
  typealias RawID = Int
  var id: ID
  var tag: String

  typealias ID = Loom.EntityID<WrFlagUpdates, Int>
  typealias Live = Loom.Live<WrFlagUpdates>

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
    typealias OwningRecord = WrFlagUpdates
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: WrFlagUpdates) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = WrFlagUpdates
    var tag: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.tag { result.append(("\"tag\"", value.managedBinder)) }
      return result
    }
  }
}

extension WrFlagUpdates: Loom.Record {
  static let tableName: String = "wr_flag"
  static let columnNames: [String] = ["id", "tag"]
  static let columns: Columns = Columns(qualifier: "wr_flag")
  static let selectList: String = #""wr_flag"."id", "wr_flag"."tag""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> WrFlagUpdates {
    WrFlagUpdates(
      id: try ID.column(of: stmt, at: &index),
      tag: try String.column(of: stmt, at: &index)
    )
  }
}

extension WrFlagUpdates: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""wr_flag"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "wr_flag"."id", "wr_flag"."tag" FROM "wr_flag" WHERE "wr_flag"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "wr_flag" WHERE "wr_flag"."id" = ?"#
}

extension WrFlagUpdates: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "wr_flag",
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
    #"INSERT INTO "wr_flag" ("id") VALUES (?) RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "wr_flag" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: WrFlagUpdates) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension WrFlagUpdates: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "wr_flag" WHERE "wr_flag"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "wr_flag" SET "tag" = ? WHERE "wr_flag"."id" = ? RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static func updateBinder(_ row: WrFlagUpdates) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.tag, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "wr_flag" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "wr_flag"."id", "wr_flag"."tag""#
  static let upsertUpdatesOnConflict = true
}

extension WrFlagUpdates: Equatable {}
