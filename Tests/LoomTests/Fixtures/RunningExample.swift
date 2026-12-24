// swift-format-ignore-file
//
// Hand-written macro expansions (`13-roadmap.md` Phase 1): what `@Table` and `@View` generate for the
// inputs shown, written out as `01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.3
// and `05-relationships.md` §4 print it. The macro attributes are not applied here; each input is quoted
// in a comment above its expansion.
//
// The running example of `00-overview.md` and `AuditEntry` of `01` §4.3.

import Foundation
import Loom

/* Input:

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}
*/
struct User {
  typealias RawID = Int
  var id: ID
  var name: String

  // Member expansion:

  typealias ID = Loom.EntityID<User, Int>
  typealias Live = Loom.Live<User>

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
    typealias OwningRecord = User
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: User) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = User
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension User: Loom.Record {
  static let tableName: String = "user"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "user")
  static let selectList: String = #""user"."id", "user"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> User {
    User(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index)
    )
  }
}

extension User: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""user"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String = #"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "user" WHERE "user"."id" = ?"#
}

extension User: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "user",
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
    #"INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "user" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "user"."id", "user"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: User) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension User: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "user" WHERE "user"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "user" SET "name" = ? WHERE "user"."id" = ? RETURNING "user"."id", "user"."name""#
  static func updateBinder(_ row: User) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "user" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "user"."id", "user"."name""#
  static let upsertUpdatesOnConflict = true
}

extension User: Equatable {}

/* Input:

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
}
*/
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String

  // Member expansion:

  typealias ID = Loom.EntityID<File, UUID>
  typealias Live = Loom.Live<File>

  init(id: ID, path: String) {
    self.id = id
    self.path = path
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let path: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.path = LoomCore.ColumnExpression("path", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = File
    var id: ID
    var path: String
    init(id: ID = ID(UUID()), path: String) {
      self.id = id
      self.path = path
    }
    init(_ row: File) {
      self.init(id: row.id, path: row.path)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = File
    var path: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.path { result.append(("\"path\"", value.managedBinder)) }
      return result
    }
  }
}

extension File: Loom.Record {
  static let tableName: String = "file"
  static let columnNames: [String] = ["id", "path"]
  static let columns: Columns = Columns(qualifier: "file")
  static let selectList: String = #""file"."id", "file"."path""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> File {
    File(
      id: try ID.column(of: stmt, at: &index),
      path: try String.column(of: stmt, at: &index)
    )
  }
}

extension File: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""file"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String = #"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "file" WHERE "file"."id" = ?"#
}

extension File: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "file",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "path", storage: .strict(String.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "file" ("id", "path") VALUES (?, ?) RETURNING "file"."id", "file"."path""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "file" ("id", "path") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "file"."id", "file"."path""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.path, at: &index)
    }
  }
  static func insertBinder(_ row: File) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.path, at: &index)
    }
  }
}

extension File: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "file" WHERE "file"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "file" SET "path" = ? WHERE "file"."id" = ? RETURNING "file"."id", "file"."path""#
  static func updateBinder(_ row: File) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.path, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "file" ("id", "path") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "path" = "excluded"."path" RETURNING "file"."id", "file"."path""#
  static let upsertUpdatesOnConflict = true
}

extension File: Equatable {}

/* Input:

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}
*/
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String

  // Member expansion:

  typealias ID = Loom.EntityID<Attributes, Int>
  typealias Live = Loom.Live<Attributes>

  init(id: ID, userFileID: UserFile.ID, key: String, value: String) {
    self.id = id
    self.userFileID = userFileID
    self.key = key
    self.value = value
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let userFileID: LoomCore.ColumnExpression<UserFile.ID>
    let key: LoomCore.ColumnExpression<String>
    let value: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.userFileID = LoomCore.ColumnExpression("user_file_id", of: qualifier)
      self.key = LoomCore.ColumnExpression("key", of: qualifier)
      self.value = LoomCore.ColumnExpression("value", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Attributes
    var id: ID?
    var userFileID: UserFile.ID
    var key: String
    var value: String
    init(id: ID? = nil, userFileID: UserFile.ID, key: String, value: String) {
      self.id = id
      self.userFileID = userFileID
      self.key = key
      self.value = value
    }
    init(_ row: Attributes) {
      self.init(id: row.id, userFileID: row.userFileID, key: row.key, value: row.value)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Attributes
    var userFileID: Loom.Field<UserFile.ID> = .unset
    var key: Loom.Field<String> = .unset
    var value: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.userFileID { result.append(("\"user_file_id\"", value.managedBinder)) }
      if case .set(let value) = self.key { result.append(("\"key\"", value.managedBinder)) }
      if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
      return result
    }
  }
}

extension Attributes: Loom.Record {
  static let tableName: String = "attributes"
  static let columnNames: [String] = ["id", "user_file_id", "key", "value"]
  static let columns: Columns = Columns(qualifier: "attributes")
  static let selectList: String =
    #""attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Attributes {
    Attributes(
      id: try ID.column(of: stmt, at: &index),
      userFileID: try UserFile.ID.column(of: stmt, at: &index),
      key: try String.column(of: stmt, at: &index),
      value: try String.column(of: stmt, at: &index)
    )
  }
}

extension Attributes: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""attributes"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value" FROM "attributes" WHERE "attributes"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "attributes" WHERE "attributes"."id" = ?"#
}

extension Attributes: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "attributes",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "user_file_id", storage: .strict(UserFile.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "key", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "value", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["user_file_id"], target: UserFile.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "user_file_id", target: UserFile.self, keyPath: \Attributes.userFileID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (?, ?, ?, ?) RETURNING "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try UserFile.ID.bind(to: stmt, value: draft.userFileID, at: &index)
      try String.bind(to: stmt, value: draft.key, at: &index)
      try String.bind(to: stmt, value: draft.value, at: &index)
    }
  }
  static func insertBinder(_ row: Attributes) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try UserFile.ID.bind(to: stmt, value: row.userFileID, at: &index)
      try String.bind(to: stmt, value: row.key, at: &index)
      try String.bind(to: stmt, value: row.value, at: &index)
    }
  }
}

extension Attributes: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "attributes" WHERE "attributes"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "attributes" SET "user_file_id" = ?, "key" = ?, "value" = ? WHERE "attributes"."id" = ? RETURNING "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#
  static func updateBinder(_ row: Attributes) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try UserFile.ID.bind(to: stmt, value: row.userFileID, at: &index)
      try String.bind(to: stmt, value: row.key, at: &index)
      try String.bind(to: stmt, value: row.value, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_file_id" = "excluded"."user_file_id", "key" = "excluded"."key", "value" = "excluded"."value" RETURNING "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#
  static let upsertUpdatesOnConflict = true
}

extension Attributes: Equatable {}

/* Input:

@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var file: File?
  var attributes: [Attributes]
  var total: Int { size * count }
}
*/
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var file: File?
  var attributes: [Attributes]
  var total: Int { size * count }

  // Member expansion:

  typealias ID = Loom.EntityID<UserFile, UUID>
  typealias Live = Loom.Live<UserFile>

  init(
    id: ID,
    userID: User.ID,
    fileID: File.ID,
    size: Int,
    count: Int,
    file: File? = nil,
    attributes: [Attributes] = []
  ) {
    self.id = id
    self.userID = userID
    self.fileID = fileID
    self.size = size
    self.count = count
    self.file = file
    self.attributes = attributes
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let userID: LoomCore.ColumnExpression<User.ID>
    let fileID: LoomCore.ColumnExpression<File.ID>
    let size: LoomCore.ColumnExpression<Int>
    let count: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
      self.size = LoomCore.ColumnExpression("size", of: qualifier)
      self.count = LoomCore.ColumnExpression("count", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = UserFile
    var id: ID
    var userID: User.ID
    var fileID: File.ID
    var size: Int
    var count: Int
    init(id: ID = ID(UUID()), userID: User.ID, fileID: File.ID, size: Int, count: Int) {
      self.id = id
      self.userID = userID
      self.fileID = fileID
      self.size = size
      self.count = count
    }
    init(_ row: UserFile) {
      self.init(id: row.id, userID: row.userID, fileID: row.fileID, size: row.size, count: row.count)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = UserFile
    var userID: Loom.Field<User.ID> = .unset
    var fileID: Loom.Field<File.ID> = .unset
    var size: Loom.Field<Int> = .unset
    var count: Loom.Field<Int> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.userID { result.append(("\"user_id\"", value.managedBinder)) }
      if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
      if case .set(let value) = self.size { result.append(("\"size\"", value.managedBinder)) }
      if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
      return result
    }
  }
}

extension UserFile: Loom.Record {
  static let tableName: String = "user_file"
  static let columnNames: [String] = ["id", "user_id", "file_id", "size", "count"]
  static let columns: Columns = Columns(qualifier: "user_file")
  static let selectList: String =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> UserFile {
    UserFile(
      id: try ID.column(of: stmt, at: &index),
      userID: try User.ID.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index),
      size: try Int.column(of: stmt, at: &index),
      count: try Int.column(of: stmt, at: &index),
      file: nil,
      attributes: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [UserFile], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
  }
}

extension UserFile: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""user_file"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#
}

extension UserFile: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "user_file",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "size", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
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
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \UserFile.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \UserFile.fileID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: draft.id, at: &index)
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
      try Int.bind(to: stmt, value: draft.size, at: &index)
      try Int.bind(to: stmt, value: draft.count, at: &index)
    }
  }
  static func insertBinder(_ row: UserFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try Int.bind(to: stmt, value: row.size, at: &index)
      try Int.bind(to: stmt, value: row.count, at: &index)
    }
  }
}

extension UserFile: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "user_file" WHERE "user_file"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static func updateBinder(_ row: UserFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try Int.bind(to: stmt, value: row.size, at: &index)
      try Int.bind(to: stmt, value: row.count, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "file_id" = "excluded"."file_id", "size" = "excluded"."size", "count" = "excluded"."count" RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let upsertUpdatesOnConflict = true
}

extension UserFile: Equatable {}

/* Input:

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}
*/
struct CustomerEvent {
  var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)

  // Member expansion:

  init(name: String? = nil) {
    self.name = name
  }

  struct Columns: Loom.ColumnNamespace {
    let name: LoomCore.ColumnExpression<String?>
    init(qualifier: String) {
      self.name = LoomCore.ColumnExpression("other_name", of: qualifier)
    }
  }
}

extension CustomerEvent: Loom.Record {
  static let tableName: String = "v_custom_data"
  static let columnNames: [String] = ["other_name"]
  static let columns: Columns = Columns(qualifier: "v_custom_data")
  static let selectList: String = #""v_custom_data"."other_name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> CustomerEvent {
    CustomerEvent(name: try String?.column(of: stmt, at: &index))
  }
}

extension CustomerEvent: Loom.ViewRecord {}

extension CustomerEvent: Equatable {}

/* Input:

@Table("audit_log", formerly: ["audit"])
public struct AuditEntry {
  public typealias RawID = Int
  public var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) public var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) public var payload: [String: String]
  @Column(update: false) public let actor: String
  @Column(version: true) public var revision: Int
  @Transient public var isSelected: Bool = false
}
*/
public struct AuditEntry {
  public typealias RawID = Int
  public var id: ID
  public var createdAt: Date?
  public var payload: [String: String]
  public let actor: String
  public var revision: Int
  public var isSelected: Bool = false

  // Member expansion:

  public typealias ID = Loom.EntityID<AuditEntry, Int>
  public typealias Live = Loom.Live<AuditEntry>

  public init(
    id: ID,
    createdAt: Date? = nil,
    payload: [String: String],
    actor: String,
    revision: Int,
    isSelected: Bool = false
  ) {
    self.id = id
    self.createdAt = createdAt
    self.payload = payload
    self.actor = actor
    self.revision = revision
    self.isSelected = isSelected
  }

  public struct Columns: Loom.ColumnNamespace {
    public let id: LoomCore.ColumnExpression<ID>
    public let createdAt: LoomCore.ColumnExpression<TextDate?>
    public let payload: LoomCore.ColumnExpression<Loom.JSON<[String: String]>>
    public let actor: LoomCore.ColumnExpression<String>
    public let revision: LoomCore.ColumnExpression<Int>
    public init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
      self.payload = LoomCore.ColumnExpression("payload", of: qualifier)
      self.actor = LoomCore.ColumnExpression("actor", of: qualifier)
      self.revision = LoomCore.ColumnExpression("revision", of: qualifier)
    }
  }

  public struct Draft: Loom.DraftProtocol {
    public typealias OwningRecord = AuditEntry
    public var id: ID?
    public var createdAt: Date?
    public var payload: [String: String]
    public var actor: String
    public init(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String) {
      self.id = id
      self.createdAt = createdAt
      self.payload = payload
      self.actor = actor
    }
    public init(_ row: AuditEntry) {
      self.init(id: row.id, createdAt: row.createdAt, payload: row.payload, actor: row.actor)
    }
  }

  public struct Patch: Loom.PatchProtocol {
    public typealias OwningRecord = AuditEntry
    public var createdAt: Loom.Field<Date?> = .unset
    public var payload: Loom.Field<[String: String]> = .unset
    public init() {}
    public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
      if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
      return result
    }
  }
}

extension AuditEntry: Loom.Record {
  public static let tableName: String = "audit_log"
  public static let columnNames: [String] = ["id", "created_at", "payload", "actor", "revision"]
  public static let columns: Columns = Columns(qualifier: "audit_log")
  public static let selectList: String =
    #""audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#

  @LoomCore.DatabaseActor
  public static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> AuditEntry {
    AuditEntry(
      id: try ID.column(of: stmt, at: &index),
      createdAt: try TextDate?.column(of: stmt, at: &index)?.value,
      payload: try Loom.JSON<[String: String]>.column(of: stmt, at: &index).value,
      actor: try String.column(of: stmt, at: &index),
      revision: try Int.column(of: stmt, at: &index)
    )
  }
}

extension AuditEntry: Loom.Identified {
  public static let primaryKeyColumns: [String] = ["id"]
  public static let primaryKeyPredicate: String = #""audit_log"."id" = ?"#
  public static let primaryKeyIsRowID: Bool = true
  public static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  public static let selectByIDSQL: String =
    #"SELECT "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision" FROM "audit_log" WHERE "audit_log"."id" = ?"#
  public static let existsByIDSQL: String = #"SELECT 1 FROM "audit_log" WHERE "audit_log"."id" = ?"#
}

extension AuditEntry: Loom.TableRecord {
  public static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "audit_log",
    formerNames: ["audit"],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "created_at", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: "(CURRENT_TIMESTAMP)"),
      Loom.ColumnSchema(name: "payload", storage: .strict(Loom.JSON<[String: String]>.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "actor", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "revision", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: "0"),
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
  public static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

  public static let insertSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static let insertIfAbsentSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) ON CONFLICT DO NOTHING RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
      try String.bind(to: stmt, value: draft.actor, at: &index)
    }
  }
  public static func insertBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
      try String.bind(to: stmt, value: row.actor, at: &index)
    }
  }
}

extension AuditEntry: Loom.IdentifiedTableRecord {
  public static let versionColumn: String? = "revision"
  public static let deleteByIDSQL: String = #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ? RETURNING 1"#
  public static let updateSQL: String =
    #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static func updateBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.revision, at: &index)
    }
  }
  public static let upsertSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static let upsertUpdatesOnConflict = true
}

extension AuditEntry: Equatable {}
