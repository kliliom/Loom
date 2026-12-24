// swift-format-ignore-file
//
// Hand-written macro expansions (`13-roadmap.md` Phase 1): what `@Table` and `@View` generate for the
// inputs shown, written out as `01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.3
// and `05-relationships.md` §4 print it. The macro attributes are not applied here; each input is quoted
// in a comment above its expansion.
//
// `ConformanceTests` of `01` §11: a model declared `Hashable`, models with their own `==`, and the four
// placements of an `Identifiable` conformance next to `Loom.Identified` (`02` §6.10). The extensions the
// tests state "in another file" are in `ConformancesElsewhere.swift`.

import Foundation
import Loom

/* Input:

@Table
struct Hashed: Hashable {
  typealias RawID = Int
  var id: ID
  var name: String
}
*/
struct Hashed: Hashable {
  typealias RawID = Int
  var id: ID
  var name: String

  // Member expansion:

  typealias ID = Loom.EntityID<Hashed, Int>
  typealias Live = Loom.Live<Hashed>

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
    typealias OwningRecord = Hashed
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: Hashed) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Hashed
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Hashed: Loom.Record {
  static let tableName: String = "hashed"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "hashed")
  static let selectList: String = #""hashed"."id", "hashed"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Hashed {
    Hashed(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index)
    )
  }
}

extension Hashed: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""hashed"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "hashed"."id", "hashed"."name" FROM "hashed" WHERE "hashed"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "hashed" WHERE "hashed"."id" = ?"#
}

extension Hashed: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "hashed",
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
    #"INSERT INTO "hashed" ("id", "name") VALUES (?, ?) RETURNING "hashed"."id", "hashed"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "hashed" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "hashed"."id", "hashed"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Hashed) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Hashed: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "hashed" WHERE "hashed"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "hashed" SET "name" = ? WHERE "hashed"."id" = ? RETURNING "hashed"."id", "hashed"."name""#
  static func updateBinder(_ row: Hashed) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "hashed" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "hashed"."id", "hashed"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Hashed: Equatable {}

/* Input:

@Table
struct CaseBlind: Equatable {
  typealias RawID = Int
  var id: ID
  var name: String
  static func == (lhs: CaseBlind, rhs: CaseBlind) -> Bool { lhs.name.lowercased() == rhs.name.lowercased() }
}
*/
struct CaseBlind: Equatable {
  typealias RawID = Int
  var id: ID
  var name: String
  static func == (lhs: CaseBlind, rhs: CaseBlind) -> Bool { lhs.name.lowercased() == rhs.name.lowercased() }

  // Member expansion:

  typealias ID = Loom.EntityID<CaseBlind, Int>
  typealias Live = Loom.Live<CaseBlind>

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
    typealias OwningRecord = CaseBlind
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: CaseBlind) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = CaseBlind
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension CaseBlind: Loom.Record {
  static let tableName: String = "case_blind"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "case_blind")
  static let selectList: String = #""case_blind"."id", "case_blind"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> CaseBlind {
    CaseBlind(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index)
    )
  }
}

extension CaseBlind: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""case_blind"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "case_blind"."id", "case_blind"."name" FROM "case_blind" WHERE "case_blind"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "case_blind" WHERE "case_blind"."id" = ?"#
}

extension CaseBlind: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "case_blind",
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
    #"INSERT INTO "case_blind" ("id", "name") VALUES (?, ?) RETURNING "case_blind"."id", "case_blind"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "case_blind" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "case_blind"."id", "case_blind"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: CaseBlind) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension CaseBlind: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "case_blind" WHERE "case_blind"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "case_blind" SET "name" = ? WHERE "case_blind"."id" = ? RETURNING "case_blind"."id", "case_blind"."name""#
  static func updateBinder(_ row: CaseBlind) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "case_blind" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "case_blind"."id", "case_blind"."name""#
  static let upsertUpdatesOnConflict = true
}

/* Input:

@Table
struct CaseBlindElsewhere {
  typealias RawID = Int
  var id: ID
  var name: String
}
*/
struct CaseBlindElsewhere {
  typealias RawID = Int
  var id: ID
  var name: String

  // Member expansion:

  typealias ID = Loom.EntityID<CaseBlindElsewhere, Int>
  typealias Live = Loom.Live<CaseBlindElsewhere>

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
    typealias OwningRecord = CaseBlindElsewhere
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: CaseBlindElsewhere) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = CaseBlindElsewhere
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension CaseBlindElsewhere: Loom.Record {
  static let tableName: String = "case_blind_elsewhere"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "case_blind_elsewhere")
  static let selectList: String = #""case_blind_elsewhere"."id", "case_blind_elsewhere"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> CaseBlindElsewhere {
    CaseBlindElsewhere(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index)
    )
  }
}

extension CaseBlindElsewhere: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""case_blind_elsewhere"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "case_blind_elsewhere"."id", "case_blind_elsewhere"."name" FROM "case_blind_elsewhere" WHERE "case_blind_elsewhere"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "case_blind_elsewhere" WHERE "case_blind_elsewhere"."id" = ?"#
}

extension CaseBlindElsewhere: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "case_blind_elsewhere",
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
    #"INSERT INTO "case_blind_elsewhere" ("id", "name") VALUES (?, ?) RETURNING "case_blind_elsewhere"."id", "case_blind_elsewhere"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "case_blind_elsewhere" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "case_blind_elsewhere"."id", "case_blind_elsewhere"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: CaseBlindElsewhere) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension CaseBlindElsewhere: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "case_blind_elsewhere" WHERE "case_blind_elsewhere"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "case_blind_elsewhere" SET "name" = ? WHERE "case_blind_elsewhere"."id" = ? RETURNING "case_blind_elsewhere"."id", "case_blind_elsewhere"."name""#
  static func updateBinder(_ row: CaseBlindElsewhere) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "case_blind_elsewhere" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "case_blind_elsewhere"."id", "case_blind_elsewhere"."name""#
  static let upsertUpdatesOnConflict = true
}

/* Input:

@Table
struct CaseBlindUnstated {
  typealias RawID = Int
  var id: ID
  var name: String
  static func == (lhs: CaseBlindUnstated, rhs: CaseBlindUnstated) -> Bool {
    lhs.name.lowercased() == rhs.name.lowercased()
  }
}
*/
struct CaseBlindUnstated {
  typealias RawID = Int
  var id: ID
  var name: String
  static func == (lhs: CaseBlindUnstated, rhs: CaseBlindUnstated) -> Bool {
    lhs.name.lowercased() == rhs.name.lowercased()
  }

  // Member expansion:

  typealias ID = Loom.EntityID<CaseBlindUnstated, Int>
  typealias Live = Loom.Live<CaseBlindUnstated>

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
    typealias OwningRecord = CaseBlindUnstated
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: CaseBlindUnstated) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = CaseBlindUnstated
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension CaseBlindUnstated: Loom.Record {
  static let tableName: String = "case_blind_unstated"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "case_blind_unstated")
  static let selectList: String = #""case_blind_unstated"."id", "case_blind_unstated"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> CaseBlindUnstated {
    CaseBlindUnstated(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index)
    )
  }
}

extension CaseBlindUnstated: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""case_blind_unstated"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "case_blind_unstated"."id", "case_blind_unstated"."name" FROM "case_blind_unstated" WHERE "case_blind_unstated"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "case_blind_unstated" WHERE "case_blind_unstated"."id" = ?"#
}

extension CaseBlindUnstated: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "case_blind_unstated",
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
    #"INSERT INTO "case_blind_unstated" ("id", "name") VALUES (?, ?) RETURNING "case_blind_unstated"."id", "case_blind_unstated"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "case_blind_unstated" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "case_blind_unstated"."id", "case_blind_unstated"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: CaseBlindUnstated) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension CaseBlindUnstated: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "case_blind_unstated" WHERE "case_blind_unstated"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "case_blind_unstated" SET "name" = ? WHERE "case_blind_unstated"."id" = ? RETURNING "case_blind_unstated"."id", "case_blind_unstated"."name""#
  static func updateBinder(_ row: CaseBlindUnstated) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "case_blind_unstated" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "case_blind_unstated"."id", "case_blind_unstated"."name""#
  static let upsertUpdatesOnConflict = true
}

extension CaseBlindUnstated: Equatable {}

/* Input:

@Table
struct IdentifiablePlain {
  typealias RawID = Int
  var id: ID
}
*/
struct IdentifiablePlain {
  typealias RawID = Int
  var id: ID

  // Member expansion:

  typealias ID = Loom.EntityID<IdentifiablePlain, Int>
  typealias Live = Loom.Live<IdentifiablePlain>

  init(id: ID) {
    self.id = id
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = IdentifiablePlain
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: IdentifiablePlain) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = IdentifiablePlain
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension IdentifiablePlain: Loom.Record {
  static let tableName: String = "identifiable_plain"
  static let columnNames: [String] = ["id"]
  static let columns: Columns = Columns(qualifier: "identifiable_plain")
  static let selectList: String = #""identifiable_plain"."id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> IdentifiablePlain {
    IdentifiablePlain(id: try ID.column(of: stmt, at: &index))
  }
}

extension IdentifiablePlain: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""identifiable_plain"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "identifiable_plain"."id" FROM "identifiable_plain" WHERE "identifiable_plain"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "identifiable_plain" WHERE "identifiable_plain"."id" = ?"#
}

extension IdentifiablePlain: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "identifiable_plain",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "identifiable_plain" ("id") VALUES (?) RETURNING "identifiable_plain"."id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "identifiable_plain" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "identifiable_plain"."id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: IdentifiablePlain) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension IdentifiablePlain: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "identifiable_plain" WHERE "identifiable_plain"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "identifiable_plain"."id" FROM "identifiable_plain" WHERE "identifiable_plain"."id" = ?"#
  static func updateBinder(_ row: IdentifiablePlain) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "identifiable_plain" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "identifiable_plain"."id""#
  static let upsertUpdatesOnConflict = false
}

extension IdentifiablePlain: Equatable {}

/* Input:

@Table
struct IdentifiableInherited: Identifiable {
  typealias RawID = Int
  var id: ID
}
*/
struct IdentifiableInherited: Identifiable {
  typealias RawID = Int
  var id: ID

  // Member expansion:

  typealias ID = Loom.EntityID<IdentifiableInherited, Int>
  typealias Live = Loom.Live<IdentifiableInherited>

  init(id: ID) {
    self.id = id
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = IdentifiableInherited
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: IdentifiableInherited) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = IdentifiableInherited
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension IdentifiableInherited: Loom.Record {
  static let tableName: String = "identifiable_inherited"
  static let columnNames: [String] = ["id"]
  static let columns: Columns = Columns(qualifier: "identifiable_inherited")
  static let selectList: String = #""identifiable_inherited"."id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> IdentifiableInherited {
    IdentifiableInherited(id: try ID.column(of: stmt, at: &index))
  }
}

extension IdentifiableInherited: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""identifiable_inherited"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "identifiable_inherited"."id" FROM "identifiable_inherited" WHERE "identifiable_inherited"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "identifiable_inherited" WHERE "identifiable_inherited"."id" = ?"#
}

extension IdentifiableInherited: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "identifiable_inherited",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "identifiable_inherited" ("id") VALUES (?) RETURNING "identifiable_inherited"."id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "identifiable_inherited" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "identifiable_inherited"."id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: IdentifiableInherited) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension IdentifiableInherited: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "identifiable_inherited" WHERE "identifiable_inherited"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "identifiable_inherited"."id" FROM "identifiable_inherited" WHERE "identifiable_inherited"."id" = ?"#
  static func updateBinder(_ row: IdentifiableInherited) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "identifiable_inherited" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "identifiable_inherited"."id""#
  static let upsertUpdatesOnConflict = false
}

extension IdentifiableInherited: Equatable {}

/* Input:

@Table
struct IdentifiableSameFile {
  typealias RawID = Int
  var id: ID
}

extension IdentifiableSameFile: Identifiable {}
*/
struct IdentifiableSameFile {
  typealias RawID = Int
  var id: ID

  // Member expansion:

  typealias ID = Loom.EntityID<IdentifiableSameFile, Int>
  typealias Live = Loom.Live<IdentifiableSameFile>

  init(id: ID) {
    self.id = id
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = IdentifiableSameFile
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: IdentifiableSameFile) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = IdentifiableSameFile
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}


extension IdentifiableSameFile: Identifiable {}

extension IdentifiableSameFile: Loom.Record {
  static let tableName: String = "identifiable_same_file"
  static let columnNames: [String] = ["id"]
  static let columns: Columns = Columns(qualifier: "identifiable_same_file")
  static let selectList: String = #""identifiable_same_file"."id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> IdentifiableSameFile {
    IdentifiableSameFile(id: try ID.column(of: stmt, at: &index))
  }
}

extension IdentifiableSameFile: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""identifiable_same_file"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "identifiable_same_file"."id" FROM "identifiable_same_file" WHERE "identifiable_same_file"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "identifiable_same_file" WHERE "identifiable_same_file"."id" = ?"#
}

extension IdentifiableSameFile: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "identifiable_same_file",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "identifiable_same_file" ("id") VALUES (?) RETURNING "identifiable_same_file"."id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "identifiable_same_file" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "identifiable_same_file"."id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: IdentifiableSameFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension IdentifiableSameFile: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "identifiable_same_file" WHERE "identifiable_same_file"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "identifiable_same_file"."id" FROM "identifiable_same_file" WHERE "identifiable_same_file"."id" = ?"#
  static func updateBinder(_ row: IdentifiableSameFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "identifiable_same_file" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "identifiable_same_file"."id""#
  static let upsertUpdatesOnConflict = false
}

extension IdentifiableSameFile: Equatable {}

/* Input:

@Table
struct IdentifiableOtherFile {
  typealias RawID = Int
  var id: ID
}
*/
struct IdentifiableOtherFile {
  typealias RawID = Int
  var id: ID

  // Member expansion:

  typealias ID = Loom.EntityID<IdentifiableOtherFile, Int>
  typealias Live = Loom.Live<IdentifiableOtherFile>

  init(id: ID) {
    self.id = id
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = IdentifiableOtherFile
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: IdentifiableOtherFile) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = IdentifiableOtherFile
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension IdentifiableOtherFile: Loom.Record {
  static let tableName: String = "identifiable_other_file"
  static let columnNames: [String] = ["id"]
  static let columns: Columns = Columns(qualifier: "identifiable_other_file")
  static let selectList: String = #""identifiable_other_file"."id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> IdentifiableOtherFile {
    IdentifiableOtherFile(id: try ID.column(of: stmt, at: &index))
  }
}

extension IdentifiableOtherFile: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""identifiable_other_file"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "identifiable_other_file"."id" FROM "identifiable_other_file" WHERE "identifiable_other_file"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "identifiable_other_file" WHERE "identifiable_other_file"."id" = ?"#
}

extension IdentifiableOtherFile: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "identifiable_other_file",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "identifiable_other_file" ("id") VALUES (?) RETURNING "identifiable_other_file"."id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "identifiable_other_file" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "identifiable_other_file"."id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: IdentifiableOtherFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension IdentifiableOtherFile: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "identifiable_other_file" WHERE "identifiable_other_file"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "identifiable_other_file"."id" FROM "identifiable_other_file" WHERE "identifiable_other_file"."id" = ?"#
  static func updateBinder(_ row: IdentifiableOtherFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "identifiable_other_file" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "identifiable_other_file"."id""#
  static let upsertUpdatesOnConflict = false
}

extension IdentifiableOtherFile: Equatable {}
