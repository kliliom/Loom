// swift-format-ignore-file
//
// Hand-written macro expansions (`13-roadmap.md` Phase 1): what `@Table` and `@View` generate for the
// inputs shown, written out as `01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.3
// and `05-relationships.md` §4 print it. The macro attributes are not applied here; each input is quoted
// in a comment above its expansion.
//
// `Tag` of `09-schema-and-migrations.md` §5.1, a model that uses every declarable feature (`01` requirement 15),
// a non-STRICT `WITHOUT ROWID` table, one column per row of the defaults table of `01` §6.9, the built-in
// representations, every supported column type, initial values, `Self` in copied text and column names that
// are also names of generated code (`01` §6.8).

import Foundation
import Loom

/* Input:

@Table(checks: [#"length("label") > 0"#])
struct Tag {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var label: String
  var createdAt: Date

  #Unique<Tag>(\.ownerID, \.label)
  #Index<Tag>(\.createdAt)
}
*/
struct Tag {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var label: String
  var createdAt: Date

  // Member expansion:

  typealias ID = Loom.EntityID<Tag, Int>
  typealias Live = Loom.Live<Tag>

  init(id: ID, ownerID: User.ID, label: String, createdAt: Date) {
    self.id = id
    self.ownerID = ownerID
    self.label = label
    self.createdAt = createdAt
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let ownerID: LoomCore.ColumnExpression<User.ID>
    let label: LoomCore.ColumnExpression<String>
    let createdAt: LoomCore.ColumnExpression<Date>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
      self.label = LoomCore.ColumnExpression("label", of: qualifier)
      self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Tag
    var id: ID?
    var ownerID: User.ID
    var label: String
    var createdAt: Date
    init(id: ID? = nil, ownerID: User.ID, label: String, createdAt: Date) {
      self.id = id
      self.ownerID = ownerID
      self.label = label
      self.createdAt = createdAt
    }
    init(_ row: Tag) {
      self.init(id: row.id, ownerID: row.ownerID, label: row.label, createdAt: row.createdAt)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Tag
    var ownerID: Loom.Field<User.ID> = .unset
    var label: Loom.Field<String> = .unset
    var createdAt: Loom.Field<Date> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
      if case .set(let value) = self.label { result.append(("\"label\"", value.managedBinder)) }
      if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.managedBinder)) }
      return result
    }
  }
}

extension Tag: Loom.Record {
  static let tableName: String = "tag"
  static let columnNames: [String] = ["id", "owner_id", "label", "created_at"]
  static let columns: Columns = Columns(qualifier: "tag")
  static let selectList: String = #""tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Tag {
    Tag(
      id: try ID.column(of: stmt, at: &index),
      ownerID: try User.ID.column(of: stmt, at: &index),
      label: try String.column(of: stmt, at: &index),
      createdAt: try Date.column(of: stmt, at: &index)
    )
  }
}

extension Tag: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""tag"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at" FROM "tag" WHERE "tag"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "tag" WHERE "tag"."id" = ?"#
}

extension Tag: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "tag",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "label", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "created_at", storage: .strict(Date.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [
      Loom.IndexSchema(columns: ["owner_id", "label"], unique: true),
      Loom.IndexSchema(columns: ["created_at"]),
    ],
    uniques: [],
    checks: [#"length("label") > 0"#],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Tag.ownerID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "tag" ("id", "owner_id", "label", "created_at") VALUES (?, ?, ?, ?) RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "tag" ("id", "owner_id", "label", "created_at") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try User.ID.bind(to: stmt, value: draft.ownerID, at: &index)
      try String.bind(to: stmt, value: draft.label, at: &index)
      try Date.bind(to: stmt, value: draft.createdAt, at: &index)
    }
  }
  static func insertBinder(_ row: Tag) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
      try String.bind(to: stmt, value: row.label, at: &index)
      try Date.bind(to: stmt, value: row.createdAt, at: &index)
    }
  }
}

extension Tag: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "tag" WHERE "tag"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "tag" SET "owner_id" = ?, "label" = ?, "created_at" = ? WHERE "tag"."id" = ? RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
  static func updateBinder(_ row: Tag) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
      try String.bind(to: stmt, value: row.label, at: &index)
      try Date.bind(to: stmt, value: row.createdAt, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "tag" ("id", "owner_id", "label", "created_at") VALUES (?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "owner_id" = "excluded"."owner_id", "label" = "excluded"."label", "created_at" = "excluded"."created_at" RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
  static let upsertUpdatesOnConflict = true
}

extension Tag: Equatable {}

/* Input:

@Table("coverage_item", formerly: ["coverage_old"], checks: [#""quantity" >= 0"#, #"length("code") > 0"#])
struct Coverage {
  typealias RawID = Int
  @Column(autoincrement: true) var id: ID
  @Column(unique: true) var code: String
  @Column("headline", formerly: ["title"]) var title: String
  var note: String?
  @Column(default: .value(0)) var quantity: Int
  @Column(default: .value(1)) var ratio: Double
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date?
  @Column(index: false, onDelete: .setNull, onUpdate: .noAction) var ownerID: User.ID?
  @Column(onDelete: .cascade) var fileID: File.ID
  @Column(references: .table("legacy_user", column: "pk")) var legacyID: Int?
  @Column(index: true) var rank: Int
  var score: Double

  #Index<Coverage>(\.score, \.rank)
  #Unique<Coverage>(\.title, \.note, name: "uq_coverage_headline")
}
*/
struct Coverage {
  typealias RawID = Int
  var id: ID
  var code: String
  var title: String
  var note: String?
  var quantity: Int
  var ratio: Double
  var createdAt: Date?
  var ownerID: User.ID?
  var fileID: File.ID
  var legacyID: Int?
  var rank: Int
  var score: Double

  // Member expansion:

  typealias ID = Loom.EntityID<Coverage, Int>
  typealias Live = Loom.Live<Coverage>

  init(
    id: ID,
    code: String,
    title: String,
    note: String? = nil,
    quantity: Int,
    ratio: Double,
    createdAt: Date? = nil,
    ownerID: User.ID? = nil,
    fileID: File.ID,
    legacyID: Int? = nil,
    rank: Int,
    score: Double
  ) {
    self.id = id
    self.code = code
    self.title = title
    self.note = note
    self.quantity = quantity
    self.ratio = ratio
    self.createdAt = createdAt
    self.ownerID = ownerID
    self.fileID = fileID
    self.legacyID = legacyID
    self.rank = rank
    self.score = score
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let code: LoomCore.ColumnExpression<String>
    let title: LoomCore.ColumnExpression<String>
    let note: LoomCore.ColumnExpression<String?>
    let quantity: LoomCore.ColumnExpression<Int>
    let ratio: LoomCore.ColumnExpression<Double>
    let createdAt: LoomCore.ColumnExpression<TextDate?>
    let ownerID: LoomCore.ColumnExpression<User.ID?>
    let fileID: LoomCore.ColumnExpression<File.ID>
    let legacyID: LoomCore.ColumnExpression<Int?>
    let rank: LoomCore.ColumnExpression<Int>
    let score: LoomCore.ColumnExpression<Double>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.code = LoomCore.ColumnExpression("code", of: qualifier)
      self.title = LoomCore.ColumnExpression("headline", of: qualifier)
      self.note = LoomCore.ColumnExpression("note", of: qualifier)
      self.quantity = LoomCore.ColumnExpression("quantity", of: qualifier)
      self.ratio = LoomCore.ColumnExpression("ratio", of: qualifier)
      self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
      self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
      self.legacyID = LoomCore.ColumnExpression("legacy_id", of: qualifier)
      self.rank = LoomCore.ColumnExpression("rank", of: qualifier)
      self.score = LoomCore.ColumnExpression("score", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Coverage
    var id: ID?
    var code: String
    var title: String
    var note: String?
    var quantity: Int
    var ratio: Double
    var createdAt: Date?
    var ownerID: User.ID?
    var fileID: File.ID
    var legacyID: Int?
    var rank: Int
    var score: Double
    init(
      id: ID? = nil,
      code: String,
      title: String,
      note: String?,
      quantity: Int = 0,
      ratio: Double = 1,
      createdAt: Date? = nil,
      ownerID: User.ID?,
      fileID: File.ID,
      legacyID: Int?,
      rank: Int,
      score: Double
    ) {
      self.id = id
      self.code = code
      self.title = title
      self.note = note
      self.quantity = quantity
      self.ratio = ratio
      self.createdAt = createdAt
      self.ownerID = ownerID
      self.fileID = fileID
      self.legacyID = legacyID
      self.rank = rank
      self.score = score
    }
    init(_ row: Coverage) {
      self.init(
        id: row.id,
        code: row.code,
        title: row.title,
        note: row.note,
        quantity: row.quantity,
        ratio: row.ratio,
        createdAt: row.createdAt,
        ownerID: row.ownerID,
        fileID: row.fileID,
        legacyID: row.legacyID,
        rank: row.rank,
        score: row.score
      )
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Coverage
    var code: Loom.Field<String> = .unset
    var title: Loom.Field<String> = .unset
    var note: Loom.Field<String?> = .unset
    var quantity: Loom.Field<Int> = .unset
    var ratio: Loom.Field<Double> = .unset
    var createdAt: Loom.Field<Date?> = .unset
    var ownerID: Loom.Field<User.ID?> = .unset
    var fileID: Loom.Field<File.ID> = .unset
    var legacyID: Loom.Field<Int?> = .unset
    var rank: Loom.Field<Int> = .unset
    var score: Loom.Field<Double> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.code { result.append(("\"code\"", value.managedBinder)) }
      if case .set(let value) = self.title { result.append(("\"headline\"", value.managedBinder)) }
      if case .set(let value) = self.note { result.append(("\"note\"", value.managedBinder)) }
      if case .set(let value) = self.quantity { result.append(("\"quantity\"", value.managedBinder)) }
      if case .set(let value) = self.ratio { result.append(("\"ratio\"", value.managedBinder)) }
      if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
      if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
      if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
      if case .set(let value) = self.legacyID { result.append(("\"legacy_id\"", value.managedBinder)) }
      if case .set(let value) = self.rank { result.append(("\"rank\"", value.managedBinder)) }
      if case .set(let value) = self.score { result.append(("\"score\"", value.managedBinder)) }
      return result
    }
  }
}

extension Coverage: Loom.Record {
  static let tableName: String = "coverage_item"
  static let columnNames: [String] = ["id", "code", "headline", "note", "quantity", "ratio", "created_at", "owner_id", "file_id", "legacy_id", "rank", "score"]
  static let columns: Columns = Columns(qualifier: "coverage_item")
  static let selectList: String =
    #""coverage_item"."id", "coverage_item"."code", "coverage_item"."headline", "coverage_item"."note", "coverage_item"."quantity", "coverage_item"."ratio", "coverage_item"."created_at", "coverage_item"."owner_id", "coverage_item"."file_id", "coverage_item"."legacy_id", "coverage_item"."rank", "coverage_item"."score""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Coverage {
    Coverage(
      id: try ID.column(of: stmt, at: &index),
      code: try String.column(of: stmt, at: &index),
      title: try String.column(of: stmt, at: &index),
      note: try String?.column(of: stmt, at: &index),
      quantity: try Int.column(of: stmt, at: &index),
      ratio: try Double.column(of: stmt, at: &index),
      createdAt: try TextDate?.column(of: stmt, at: &index)?.value,
      ownerID: try User.ID?.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index),
      legacyID: try Int?.column(of: stmt, at: &index),
      rank: try Int.column(of: stmt, at: &index),
      score: try Double.column(of: stmt, at: &index)
    )
  }
}

extension Coverage: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""coverage_item"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "coverage_item"."id", "coverage_item"."code", "coverage_item"."headline", "coverage_item"."note", "coverage_item"."quantity", "coverage_item"."ratio", "coverage_item"."created_at", "coverage_item"."owner_id", "coverage_item"."file_id", "coverage_item"."legacy_id", "coverage_item"."rank", "coverage_item"."score" FROM "coverage_item" WHERE "coverage_item"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "coverage_item" WHERE "coverage_item"."id" = ?"#
}

extension Coverage: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "coverage_item",
    formerNames: ["coverage_old"],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "code", storage: .strict(String.defaultSQLStorageType), nullable: false, unique: true),
      Loom.ColumnSchema(name: "headline", storage: .strict(String.defaultSQLStorageType), nullable: false, formerNames: ["title"]),
      Loom.ColumnSchema(name: "note", storage: .strict(String.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "quantity", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: try! (0 as Int).asSQLLiteral()),
      Loom.ColumnSchema(name: "ratio", storage: .strict(Double.defaultSQLStorageType), nullable: false, defaultSQL: try! (1 as Double).asSQLLiteral()),
      Loom.ColumnSchema(name: "created_at", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: "(CURRENT_TIMESTAMP)"),
      Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "legacy_id", storage: .strict(Int.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "rank", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "score", storage: .strict(Double.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: true,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .setNull, onUpdate: .noAction, index: false),
      Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .cascade, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["legacy_id"], targetTable: "legacy_user", targetColumns: ["pk"], onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [
      Loom.IndexSchema(columns: ["rank"]),
      Loom.IndexSchema(columns: ["score", "rank"]),
      Loom.IndexSchema(columns: ["headline", "note"], unique: true, name: "uq_coverage_headline"),
    ],
    uniques: [],
    checks: [#""quantity" >= 0"#, #"length("code") > 0"#],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Coverage.ownerID, nullable: true),
    Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \Coverage.fileID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "coverage_item" ("id", "code", "headline", "note", "quantity", "ratio", "created_at", "owner_id", "file_id", "legacy_id", "rank", "score") VALUES (?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, ?, ?, ?) RETURNING "coverage_item"."id", "coverage_item"."code", "coverage_item"."headline", "coverage_item"."note", "coverage_item"."quantity", "coverage_item"."ratio", "coverage_item"."created_at", "coverage_item"."owner_id", "coverage_item"."file_id", "coverage_item"."legacy_id", "coverage_item"."rank", "coverage_item"."score""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "coverage_item" ("id", "code", "headline", "note", "quantity", "ratio", "created_at", "owner_id", "file_id", "legacy_id", "rank", "score") VALUES (?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "coverage_item"."id", "coverage_item"."code", "coverage_item"."headline", "coverage_item"."note", "coverage_item"."quantity", "coverage_item"."ratio", "coverage_item"."created_at", "coverage_item"."owner_id", "coverage_item"."file_id", "coverage_item"."legacy_id", "coverage_item"."rank", "coverage_item"."score""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.code, at: &index)
      try String.bind(to: stmt, value: draft.title, at: &index)
      try String?.bind(to: stmt, value: draft.note, at: &index)
      try Int.bind(to: stmt, value: draft.quantity, at: &index)
      try Double.bind(to: stmt, value: draft.ratio, at: &index)
      try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
      try User.ID?.bind(to: stmt, value: draft.ownerID, at: &index)
      try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
      try Int?.bind(to: stmt, value: draft.legacyID, at: &index)
      try Int.bind(to: stmt, value: draft.rank, at: &index)
      try Double.bind(to: stmt, value: draft.score, at: &index)
    }
  }
  static func insertBinder(_ row: Coverage) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.code, at: &index)
      try String.bind(to: stmt, value: row.title, at: &index)
      try String?.bind(to: stmt, value: row.note, at: &index)
      try Int.bind(to: stmt, value: row.quantity, at: &index)
      try Double.bind(to: stmt, value: row.ratio, at: &index)
      try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
      try User.ID?.bind(to: stmt, value: row.ownerID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try Int?.bind(to: stmt, value: row.legacyID, at: &index)
      try Int.bind(to: stmt, value: row.rank, at: &index)
      try Double.bind(to: stmt, value: row.score, at: &index)
    }
  }
}

extension Coverage: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "coverage_item" WHERE "coverage_item"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "coverage_item" SET "code" = ?, "headline" = ?, "note" = ?, "quantity" = ?, "ratio" = ?, "created_at" = ?, "owner_id" = ?, "file_id" = ?, "legacy_id" = ?, "rank" = ?, "score" = ? WHERE "coverage_item"."id" = ? RETURNING "coverage_item"."id", "coverage_item"."code", "coverage_item"."headline", "coverage_item"."note", "coverage_item"."quantity", "coverage_item"."ratio", "coverage_item"."created_at", "coverage_item"."owner_id", "coverage_item"."file_id", "coverage_item"."legacy_id", "coverage_item"."rank", "coverage_item"."score""#
  static func updateBinder(_ row: Coverage) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.code, at: &index)
      try String.bind(to: stmt, value: row.title, at: &index)
      try String?.bind(to: stmt, value: row.note, at: &index)
      try Int.bind(to: stmt, value: row.quantity, at: &index)
      try Double.bind(to: stmt, value: row.ratio, at: &index)
      try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
      try User.ID?.bind(to: stmt, value: row.ownerID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try Int?.bind(to: stmt, value: row.legacyID, at: &index)
      try Int.bind(to: stmt, value: row.rank, at: &index)
      try Double.bind(to: stmt, value: row.score, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "coverage_item" ("id", "code", "headline", "note", "quantity", "ratio", "created_at", "owner_id", "file_id", "legacy_id", "rank", "score") VALUES (?1, ?2, ?3, ?4, ?5, ?6, COALESCE(?7, CURRENT_TIMESTAMP), ?8, ?9, ?10, ?11, ?12) ON CONFLICT ("id") DO UPDATE SET "code" = "excluded"."code", "headline" = "excluded"."headline", "note" = "excluded"."note", "quantity" = "excluded"."quantity", "ratio" = "excluded"."ratio", "created_at" = ?7, "owner_id" = "excluded"."owner_id", "file_id" = "excluded"."file_id", "legacy_id" = "excluded"."legacy_id", "rank" = "excluded"."rank", "score" = "excluded"."score" RETURNING "coverage_item"."id", "coverage_item"."code", "coverage_item"."headline", "coverage_item"."note", "coverage_item"."quantity", "coverage_item"."ratio", "coverage_item"."created_at", "coverage_item"."owner_id", "coverage_item"."file_id", "coverage_item"."legacy_id", "coverage_item"."rank", "coverage_item"."score""#
  static let upsertUpdatesOnConflict = true
}

extension Coverage: Equatable {}

/* Input:

@Table(strict: false, withoutRowID: true)
struct Loose {
  var id: Int
  var raw: Opaque
  var label: String?
}
*/
struct Loose {
  var id: Int
  var raw: Opaque
  var label: String?

  // Member expansion:

  typealias ID = Int
  typealias Live = Loom.Live<Loose>

  init(id: Int, raw: Opaque, label: String? = nil) {
    self.id = id
    self.raw = raw
    self.label = label
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<Int>
    let raw: LoomCore.ColumnExpression<Opaque>
    let label: LoomCore.ColumnExpression<String?>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.raw = LoomCore.ColumnExpression("raw", of: qualifier)
      self.label = LoomCore.ColumnExpression("label", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Loose
    var id: Int
    var raw: Opaque
    var label: String?
    init(id: Int, raw: Opaque, label: String?) {
      self.id = id
      self.raw = raw
      self.label = label
    }
    init(_ row: Loose) {
      self.init(id: row.id, raw: row.raw, label: row.label)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Loose
    var raw: Loom.Field<Opaque> = .unset
    var label: Loom.Field<String?> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.raw { result.append(("\"raw\"", value.managedBinder)) }
      if case .set(let value) = self.label { result.append(("\"label\"", value.managedBinder)) }
      return result
    }
  }
}

extension Loose: Loom.Record {
  static let tableName: String = "loose"
  static let columnNames: [String] = ["id", "raw", "label"]
  static let columns: Columns = Columns(qualifier: "loose")
  static let selectList: String = #""loose"."id", "loose"."raw", "loose"."label""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Loose {
    Loose(
      id: try Int.column(of: stmt, at: &index),
      raw: try Opaque.column(of: stmt, at: &index),
      label: try String?.column(of: stmt, at: &index)
    )
  }
}

extension Loose: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""loose"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "loose"."id", "loose"."raw", "loose"."label" FROM "loose" WHERE "loose"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "loose" WHERE "loose"."id" = ?"#
}

extension Loose: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "loose",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "raw", storage: .strict(Opaque.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "label", storage: .strict(String.defaultSQLStorageType), nullable: true),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [],
    indexes: [],
    uniques: [],
    checks: [],
    strict: false,
    withoutRowID: true
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

  static let insertSQL: String =
    #"INSERT INTO "loose" ("id", "raw", "label") VALUES (?, ?, ?) RETURNING "loose"."id", "loose"."raw", "loose"."label""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "loose" ("id", "raw", "label") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "loose"."id", "loose"."raw", "loose"."label""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: draft.id, at: &index)
      try Opaque.bind(to: stmt, value: draft.raw, at: &index)
      try String?.bind(to: stmt, value: draft.label, at: &index)
    }
  }
  static func insertBinder(_ row: Loose) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.id, at: &index)
      try Opaque.bind(to: stmt, value: row.raw, at: &index)
      try String?.bind(to: stmt, value: row.label, at: &index)
    }
  }
}

extension Loose: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "loose" WHERE "loose"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "loose" SET "raw" = ?, "label" = ? WHERE "loose"."id" = ? RETURNING "loose"."id", "loose"."raw", "loose"."label""#
  static func updateBinder(_ row: Loose) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Opaque.bind(to: stmt, value: row.raw, at: &index)
      try String?.bind(to: stmt, value: row.label, at: &index)
      try Int.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "loose" ("id", "raw", "label") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "raw" = "excluded"."raw", "label" = "excluded"."label" RETURNING "loose"."id", "loose"."raw", "loose"."label""#
  static let upsertUpdatesOnConflict = true
}

extension Loose: Equatable {}

/* Input:

@Table("defaults_row")
struct Defaults {
  typealias RawID = Int
  var id: ID
  @Column(default: .value(0)) var zero: Int
  @Column(default: .value(-5)) var minusFive: Int?
  @Column(default: .value(true)) var yes: Bool
  @Column(default: .value(false)) var no: Bool
  @Column(default: .value(1)) var one: Double
  @Column(default: .value(-0.5)) var minusHalf: Double
  @Column(default: .value(0.00001)) var small: Double
  @Column(default: .value(1e30)) var large: Double
  @Column(default: .value("it's")) var quoted: String
  @Column(default: .value("")) var empty: String
  @Column(default: .value(Status.draft)) var status: Status
  @Column(default: .value(DefaultValues.bytes)) var bytes: Data
  @Column(default: .value(DefaultValues.uuid)) var uuid: UUID
  @Column(default: .value(DefaultValues.epoch)) var epoch: Date
  @Column(as: TextDate.self, default: .value(DefaultValues.epoch)) var epochText: Date?
  @Column(default: .value(DefaultValues.noTags)) var tags: [String]
  @Column(default: .value(DefaultValues.counts)) var counts: [String: Int]
  @Column(as: UUIDText.self, default: .value(DefaultValues.uuid)) var uuidText: UUID
  @Column(as: EpochMilliseconds.self, default: .value(DefaultValues.epoch)) var epochMillis: Date
  @Column(default: .value("x"), insert: false) var fixed: String
}
*/
struct Defaults {
  typealias RawID = Int
  var id: ID
  var zero: Int
  var minusFive: Int?
  var yes: Bool
  var no: Bool
  var one: Double
  var minusHalf: Double
  var small: Double
  var large: Double
  var quoted: String
  var empty: String
  var status: Status
  var bytes: Data
  var uuid: UUID
  var epoch: Date
  var epochText: Date?
  var tags: [String]
  var counts: [String: Int]
  var uuidText: UUID
  var epochMillis: Date
  var fixed: String

  // Member expansion:

  typealias ID = Loom.EntityID<Defaults, Int>
  typealias Live = Loom.Live<Defaults>

  init(
    id: ID,
    zero: Int,
    minusFive: Int? = nil,
    yes: Bool,
    no: Bool,
    one: Double,
    minusHalf: Double,
    small: Double,
    large: Double,
    quoted: String,
    empty: String,
    status: Status,
    bytes: Data,
    uuid: UUID,
    epoch: Date,
    epochText: Date? = nil,
    tags: [String],
    counts: [String: Int],
    uuidText: UUID,
    epochMillis: Date,
    fixed: String
  ) {
    self.id = id
    self.zero = zero
    self.minusFive = minusFive
    self.yes = yes
    self.no = no
    self.one = one
    self.minusHalf = minusHalf
    self.small = small
    self.large = large
    self.quoted = quoted
    self.empty = empty
    self.status = status
    self.bytes = bytes
    self.uuid = uuid
    self.epoch = epoch
    self.epochText = epochText
    self.tags = tags
    self.counts = counts
    self.uuidText = uuidText
    self.epochMillis = epochMillis
    self.fixed = fixed
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let zero: LoomCore.ColumnExpression<Int>
    let minusFive: LoomCore.ColumnExpression<Int?>
    let yes: LoomCore.ColumnExpression<Bool>
    let no: LoomCore.ColumnExpression<Bool>
    let one: LoomCore.ColumnExpression<Double>
    let minusHalf: LoomCore.ColumnExpression<Double>
    let small: LoomCore.ColumnExpression<Double>
    let large: LoomCore.ColumnExpression<Double>
    let quoted: LoomCore.ColumnExpression<String>
    let empty: LoomCore.ColumnExpression<String>
    let status: LoomCore.ColumnExpression<Status>
    let bytes: LoomCore.ColumnExpression<Data>
    let uuid: LoomCore.ColumnExpression<UUID>
    let epoch: LoomCore.ColumnExpression<Date>
    let epochText: LoomCore.ColumnExpression<TextDate?>
    let tags: LoomCore.ColumnExpression<[String]>
    let counts: LoomCore.ColumnExpression<[String: Int]>
    let uuidText: LoomCore.ColumnExpression<UUIDText>
    let epochMillis: LoomCore.ColumnExpression<EpochMilliseconds>
    let fixed: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.zero = LoomCore.ColumnExpression("zero", of: qualifier)
      self.minusFive = LoomCore.ColumnExpression("minus_five", of: qualifier)
      self.yes = LoomCore.ColumnExpression("yes", of: qualifier)
      self.no = LoomCore.ColumnExpression("no", of: qualifier)
      self.one = LoomCore.ColumnExpression("one", of: qualifier)
      self.minusHalf = LoomCore.ColumnExpression("minus_half", of: qualifier)
      self.small = LoomCore.ColumnExpression("small", of: qualifier)
      self.large = LoomCore.ColumnExpression("large", of: qualifier)
      self.quoted = LoomCore.ColumnExpression("quoted", of: qualifier)
      self.empty = LoomCore.ColumnExpression("empty", of: qualifier)
      self.status = LoomCore.ColumnExpression("status", of: qualifier)
      self.bytes = LoomCore.ColumnExpression("bytes", of: qualifier)
      self.uuid = LoomCore.ColumnExpression("uuid", of: qualifier)
      self.epoch = LoomCore.ColumnExpression("epoch", of: qualifier)
      self.epochText = LoomCore.ColumnExpression("epoch_text", of: qualifier)
      self.tags = LoomCore.ColumnExpression("tags", of: qualifier)
      self.counts = LoomCore.ColumnExpression("counts", of: qualifier)
      self.uuidText = LoomCore.ColumnExpression("uuid_text", of: qualifier)
      self.epochMillis = LoomCore.ColumnExpression("epoch_millis", of: qualifier)
      self.fixed = LoomCore.ColumnExpression("fixed", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Defaults
    var id: ID?
    var zero: Int
    var minusFive: Int?
    var yes: Bool
    var no: Bool
    var one: Double
    var minusHalf: Double
    var small: Double
    var large: Double
    var quoted: String
    var empty: String
    var status: Status
    var bytes: Data
    var uuid: UUID
    var epoch: Date
    var epochText: Date?
    var tags: [String]
    var counts: [String: Int]
    var uuidText: UUID
    var epochMillis: Date
    init(
      id: ID? = nil,
      zero: Int = 0,
      minusFive: Int? = -5,
      yes: Bool = true,
      no: Bool = false,
      one: Double = 1,
      minusHalf: Double = -0.5,
      small: Double = 0.00001,
      large: Double = 1e30,
      quoted: String = "it's",
      empty: String = "",
      status: Status = Status.draft,
      bytes: Data = DefaultValues.bytes,
      uuid: UUID = DefaultValues.uuid,
      epoch: Date = DefaultValues.epoch,
      epochText: Date? = DefaultValues.epoch,
      tags: [String] = DefaultValues.noTags,
      counts: [String: Int] = DefaultValues.counts,
      uuidText: UUID = DefaultValues.uuid,
      epochMillis: Date = DefaultValues.epoch
    ) {
      self.id = id
      self.zero = zero
      self.minusFive = minusFive
      self.yes = yes
      self.no = no
      self.one = one
      self.minusHalf = minusHalf
      self.small = small
      self.large = large
      self.quoted = quoted
      self.empty = empty
      self.status = status
      self.bytes = bytes
      self.uuid = uuid
      self.epoch = epoch
      self.epochText = epochText
      self.tags = tags
      self.counts = counts
      self.uuidText = uuidText
      self.epochMillis = epochMillis
    }
    init(_ row: Defaults) {
      self.init(
        id: row.id,
        zero: row.zero,
        minusFive: row.minusFive,
        yes: row.yes,
        no: row.no,
        one: row.one,
        minusHalf: row.minusHalf,
        small: row.small,
        large: row.large,
        quoted: row.quoted,
        empty: row.empty,
        status: row.status,
        bytes: row.bytes,
        uuid: row.uuid,
        epoch: row.epoch,
        epochText: row.epochText,
        tags: row.tags,
        counts: row.counts,
        uuidText: row.uuidText,
        epochMillis: row.epochMillis
      )
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Defaults
    var zero: Loom.Field<Int> = .unset
    var minusFive: Loom.Field<Int?> = .unset
    var yes: Loom.Field<Bool> = .unset
    var no: Loom.Field<Bool> = .unset
    var one: Loom.Field<Double> = .unset
    var minusHalf: Loom.Field<Double> = .unset
    var small: Loom.Field<Double> = .unset
    var large: Loom.Field<Double> = .unset
    var quoted: Loom.Field<String> = .unset
    var empty: Loom.Field<String> = .unset
    var status: Loom.Field<Status> = .unset
    var bytes: Loom.Field<Data> = .unset
    var uuid: Loom.Field<UUID> = .unset
    var epoch: Loom.Field<Date> = .unset
    var epochText: Loom.Field<Date?> = .unset
    var tags: Loom.Field<[String]> = .unset
    var counts: Loom.Field<[String: Int]> = .unset
    var uuidText: Loom.Field<UUID> = .unset
    var epochMillis: Loom.Field<Date> = .unset
    var fixed: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.zero { result.append(("\"zero\"", value.managedBinder)) }
      if case .set(let value) = self.minusFive { result.append(("\"minus_five\"", value.managedBinder)) }
      if case .set(let value) = self.yes { result.append(("\"yes\"", value.managedBinder)) }
      if case .set(let value) = self.no { result.append(("\"no\"", value.managedBinder)) }
      if case .set(let value) = self.one { result.append(("\"one\"", value.managedBinder)) }
      if case .set(let value) = self.minusHalf { result.append(("\"minus_half\"", value.managedBinder)) }
      if case .set(let value) = self.small { result.append(("\"small\"", value.managedBinder)) }
      if case .set(let value) = self.large { result.append(("\"large\"", value.managedBinder)) }
      if case .set(let value) = self.quoted { result.append(("\"quoted\"", value.managedBinder)) }
      if case .set(let value) = self.empty { result.append(("\"empty\"", value.managedBinder)) }
      if case .set(let value) = self.status { result.append(("\"status\"", value.managedBinder)) }
      if case .set(let value) = self.bytes { result.append(("\"bytes\"", value.managedBinder)) }
      if case .set(let value) = self.uuid { result.append(("\"uuid\"", value.managedBinder)) }
      if case .set(let value) = self.epoch { result.append(("\"epoch\"", value.managedBinder)) }
      if case .set(let value) = self.epochText { result.append(("\"epoch_text\"", value.map(TextDate.init).managedBinder)) }
      if case .set(let value) = self.tags { result.append(("\"tags\"", value.managedBinder)) }
      if case .set(let value) = self.counts { result.append(("\"counts\"", value.managedBinder)) }
      if case .set(let value) = self.uuidText { result.append(("\"uuid_text\"", UUIDText(value).managedBinder)) }
      if case .set(let value) = self.epochMillis { result.append(("\"epoch_millis\"", EpochMilliseconds(value).managedBinder)) }
      if case .set(let value) = self.fixed { result.append(("\"fixed\"", value.managedBinder)) }
      return result
    }
  }
}

extension Defaults: Loom.Record {
  static let tableName: String = "defaults_row"
  static let columnNames: [String] = ["id", "zero", "minus_five", "yes", "no", "one", "minus_half", "small", "large", "quoted", "empty", "status", "bytes", "uuid", "epoch", "epoch_text", "tags", "counts", "uuid_text", "epoch_millis", "fixed"]
  static let columns: Columns = Columns(qualifier: "defaults_row")
  static let selectList: String =
    #""defaults_row"."id", "defaults_row"."zero", "defaults_row"."minus_five", "defaults_row"."yes", "defaults_row"."no", "defaults_row"."one", "defaults_row"."minus_half", "defaults_row"."small", "defaults_row"."large", "defaults_row"."quoted", "defaults_row"."empty", "defaults_row"."status", "defaults_row"."bytes", "defaults_row"."uuid", "defaults_row"."epoch", "defaults_row"."epoch_text", "defaults_row"."tags", "defaults_row"."counts", "defaults_row"."uuid_text", "defaults_row"."epoch_millis", "defaults_row"."fixed""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Defaults {
    Defaults(
      id: try ID.column(of: stmt, at: &index),
      zero: try Int.column(of: stmt, at: &index),
      minusFive: try Int?.column(of: stmt, at: &index),
      yes: try Bool.column(of: stmt, at: &index),
      no: try Bool.column(of: stmt, at: &index),
      one: try Double.column(of: stmt, at: &index),
      minusHalf: try Double.column(of: stmt, at: &index),
      small: try Double.column(of: stmt, at: &index),
      large: try Double.column(of: stmt, at: &index),
      quoted: try String.column(of: stmt, at: &index),
      empty: try String.column(of: stmt, at: &index),
      status: try Status.column(of: stmt, at: &index),
      bytes: try Data.column(of: stmt, at: &index),
      uuid: try UUID.column(of: stmt, at: &index),
      epoch: try Date.column(of: stmt, at: &index),
      epochText: try TextDate?.column(of: stmt, at: &index)?.value,
      tags: try [String].column(of: stmt, at: &index),
      counts: try [String: Int].column(of: stmt, at: &index),
      uuidText: try UUIDText.column(of: stmt, at: &index).value,
      epochMillis: try EpochMilliseconds.column(of: stmt, at: &index).value,
      fixed: try String.column(of: stmt, at: &index)
    )
  }
}

extension Defaults: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""defaults_row"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "defaults_row"."id", "defaults_row"."zero", "defaults_row"."minus_five", "defaults_row"."yes", "defaults_row"."no", "defaults_row"."one", "defaults_row"."minus_half", "defaults_row"."small", "defaults_row"."large", "defaults_row"."quoted", "defaults_row"."empty", "defaults_row"."status", "defaults_row"."bytes", "defaults_row"."uuid", "defaults_row"."epoch", "defaults_row"."epoch_text", "defaults_row"."tags", "defaults_row"."counts", "defaults_row"."uuid_text", "defaults_row"."epoch_millis", "defaults_row"."fixed" FROM "defaults_row" WHERE "defaults_row"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "defaults_row" WHERE "defaults_row"."id" = ?"#
}

extension Defaults: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "defaults_row",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "zero", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: try! (0 as Int).asSQLLiteral()),
      Loom.ColumnSchema(name: "minus_five", storage: .strict(Int.defaultSQLStorageType), nullable: true, defaultSQL: try! (-5 as Int).asSQLLiteral()),
      Loom.ColumnSchema(name: "yes", storage: .strict(Bool.defaultSQLStorageType), nullable: false, defaultSQL: try! (true as Bool).asSQLLiteral()),
      Loom.ColumnSchema(name: "no", storage: .strict(Bool.defaultSQLStorageType), nullable: false, defaultSQL: try! (false as Bool).asSQLLiteral()),
      Loom.ColumnSchema(name: "one", storage: .strict(Double.defaultSQLStorageType), nullable: false, defaultSQL: try! (1 as Double).asSQLLiteral()),
      Loom.ColumnSchema(name: "minus_half", storage: .strict(Double.defaultSQLStorageType), nullable: false, defaultSQL: try! (-0.5 as Double).asSQLLiteral()),
      Loom.ColumnSchema(name: "small", storage: .strict(Double.defaultSQLStorageType), nullable: false, defaultSQL: try! (0.00001 as Double).asSQLLiteral()),
      Loom.ColumnSchema(name: "large", storage: .strict(Double.defaultSQLStorageType), nullable: false, defaultSQL: try! (1e30 as Double).asSQLLiteral()),
      Loom.ColumnSchema(name: "quoted", storage: .strict(String.defaultSQLStorageType), nullable: false, defaultSQL: try! ("it's" as String).asSQLLiteral()),
      Loom.ColumnSchema(name: "empty", storage: .strict(String.defaultSQLStorageType), nullable: false, defaultSQL: try! ("" as String).asSQLLiteral()),
      Loom.ColumnSchema(name: "status", storage: .strict(Status.defaultSQLStorageType), nullable: false, defaultSQL: try! (Status.draft as Status).asSQLLiteral()),
      Loom.ColumnSchema(name: "bytes", storage: .strict(Data.defaultSQLStorageType), nullable: false, defaultSQL: try! (DefaultValues.bytes as Data).asSQLLiteral()),
      Loom.ColumnSchema(name: "uuid", storage: .strict(UUID.defaultSQLStorageType), nullable: false, defaultSQL: try! (DefaultValues.uuid as UUID).asSQLLiteral()),
      Loom.ColumnSchema(name: "epoch", storage: .strict(Date.defaultSQLStorageType), nullable: false, defaultSQL: try! (DefaultValues.epoch as Date).asSQLLiteral()),
      Loom.ColumnSchema(name: "epoch_text", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: try! TextDate(DefaultValues.epoch as Date).asSQLLiteral()),
      Loom.ColumnSchema(name: "tags", storage: .strict([String].defaultSQLStorageType), nullable: false, defaultSQL: try! (DefaultValues.noTags as [String]).asSQLLiteral()),
      Loom.ColumnSchema(name: "counts", storage: .strict([String: Int].defaultSQLStorageType), nullable: false, defaultSQL: try! (DefaultValues.counts as [String: Int]).asSQLLiteral()),
      Loom.ColumnSchema(name: "uuid_text", storage: .strict(UUIDText.defaultSQLStorageType), nullable: false, defaultSQL: try! UUIDText(DefaultValues.uuid as UUID).asSQLLiteral()),
      Loom.ColumnSchema(name: "epoch_millis", storage: .strict(EpochMilliseconds.defaultSQLStorageType), nullable: false, defaultSQL: try! EpochMilliseconds(DefaultValues.epoch as Date).asSQLLiteral()),
      Loom.ColumnSchema(name: "fixed", storage: .strict(String.defaultSQLStorageType), nullable: false, defaultSQL: try! ("x" as String).asSQLLiteral()),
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
    #"INSERT INTO "defaults_row" ("id", "zero", "minus_five", "yes", "no", "one", "minus_half", "small", "large", "quoted", "empty", "status", "bytes", "uuid", "epoch", "epoch_text", "tags", "counts", "uuid_text", "epoch_millis") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING "defaults_row"."id", "defaults_row"."zero", "defaults_row"."minus_five", "defaults_row"."yes", "defaults_row"."no", "defaults_row"."one", "defaults_row"."minus_half", "defaults_row"."small", "defaults_row"."large", "defaults_row"."quoted", "defaults_row"."empty", "defaults_row"."status", "defaults_row"."bytes", "defaults_row"."uuid", "defaults_row"."epoch", "defaults_row"."epoch_text", "defaults_row"."tags", "defaults_row"."counts", "defaults_row"."uuid_text", "defaults_row"."epoch_millis", "defaults_row"."fixed""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "defaults_row" ("id", "zero", "minus_five", "yes", "no", "one", "minus_half", "small", "large", "quoted", "empty", "status", "bytes", "uuid", "epoch", "epoch_text", "tags", "counts", "uuid_text", "epoch_millis") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "defaults_row"."id", "defaults_row"."zero", "defaults_row"."minus_five", "defaults_row"."yes", "defaults_row"."no", "defaults_row"."one", "defaults_row"."minus_half", "defaults_row"."small", "defaults_row"."large", "defaults_row"."quoted", "defaults_row"."empty", "defaults_row"."status", "defaults_row"."bytes", "defaults_row"."uuid", "defaults_row"."epoch", "defaults_row"."epoch_text", "defaults_row"."tags", "defaults_row"."counts", "defaults_row"."uuid_text", "defaults_row"."epoch_millis", "defaults_row"."fixed""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Int.bind(to: stmt, value: draft.zero, at: &index)
      try Int?.bind(to: stmt, value: draft.minusFive, at: &index)
      try Bool.bind(to: stmt, value: draft.yes, at: &index)
      try Bool.bind(to: stmt, value: draft.no, at: &index)
      try Double.bind(to: stmt, value: draft.one, at: &index)
      try Double.bind(to: stmt, value: draft.minusHalf, at: &index)
      try Double.bind(to: stmt, value: draft.small, at: &index)
      try Double.bind(to: stmt, value: draft.large, at: &index)
      try String.bind(to: stmt, value: draft.quoted, at: &index)
      try String.bind(to: stmt, value: draft.empty, at: &index)
      try Status.bind(to: stmt, value: draft.status, at: &index)
      try Data.bind(to: stmt, value: draft.bytes, at: &index)
      try UUID.bind(to: stmt, value: draft.uuid, at: &index)
      try Date.bind(to: stmt, value: draft.epoch, at: &index)
      try TextDate?.bind(to: stmt, value: draft.epochText.map(TextDate.init), at: &index)
      try [String].bind(to: stmt, value: draft.tags, at: &index)
      try [String: Int].bind(to: stmt, value: draft.counts, at: &index)
      try UUIDText.bind(to: stmt, value: UUIDText(draft.uuidText), at: &index)
      try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(draft.epochMillis), at: &index)
    }
  }
  static func insertBinder(_ row: Defaults) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.zero, at: &index)
      try Int?.bind(to: stmt, value: row.minusFive, at: &index)
      try Bool.bind(to: stmt, value: row.yes, at: &index)
      try Bool.bind(to: stmt, value: row.no, at: &index)
      try Double.bind(to: stmt, value: row.one, at: &index)
      try Double.bind(to: stmt, value: row.minusHalf, at: &index)
      try Double.bind(to: stmt, value: row.small, at: &index)
      try Double.bind(to: stmt, value: row.large, at: &index)
      try String.bind(to: stmt, value: row.quoted, at: &index)
      try String.bind(to: stmt, value: row.empty, at: &index)
      try Status.bind(to: stmt, value: row.status, at: &index)
      try Data.bind(to: stmt, value: row.bytes, at: &index)
      try UUID.bind(to: stmt, value: row.uuid, at: &index)
      try Date.bind(to: stmt, value: row.epoch, at: &index)
      try TextDate?.bind(to: stmt, value: row.epochText.map(TextDate.init), at: &index)
      try [String].bind(to: stmt, value: row.tags, at: &index)
      try [String: Int].bind(to: stmt, value: row.counts, at: &index)
      try UUIDText.bind(to: stmt, value: UUIDText(row.uuidText), at: &index)
      try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(row.epochMillis), at: &index)
    }
  }
}

extension Defaults: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "defaults_row" WHERE "defaults_row"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "defaults_row" SET "zero" = ?, "minus_five" = ?, "yes" = ?, "no" = ?, "one" = ?, "minus_half" = ?, "small" = ?, "large" = ?, "quoted" = ?, "empty" = ?, "status" = ?, "bytes" = ?, "uuid" = ?, "epoch" = ?, "epoch_text" = ?, "tags" = ?, "counts" = ?, "uuid_text" = ?, "epoch_millis" = ?, "fixed" = ? WHERE "defaults_row"."id" = ? RETURNING "defaults_row"."id", "defaults_row"."zero", "defaults_row"."minus_five", "defaults_row"."yes", "defaults_row"."no", "defaults_row"."one", "defaults_row"."minus_half", "defaults_row"."small", "defaults_row"."large", "defaults_row"."quoted", "defaults_row"."empty", "defaults_row"."status", "defaults_row"."bytes", "defaults_row"."uuid", "defaults_row"."epoch", "defaults_row"."epoch_text", "defaults_row"."tags", "defaults_row"."counts", "defaults_row"."uuid_text", "defaults_row"."epoch_millis", "defaults_row"."fixed""#
  static func updateBinder(_ row: Defaults) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.zero, at: &index)
      try Int?.bind(to: stmt, value: row.minusFive, at: &index)
      try Bool.bind(to: stmt, value: row.yes, at: &index)
      try Bool.bind(to: stmt, value: row.no, at: &index)
      try Double.bind(to: stmt, value: row.one, at: &index)
      try Double.bind(to: stmt, value: row.minusHalf, at: &index)
      try Double.bind(to: stmt, value: row.small, at: &index)
      try Double.bind(to: stmt, value: row.large, at: &index)
      try String.bind(to: stmt, value: row.quoted, at: &index)
      try String.bind(to: stmt, value: row.empty, at: &index)
      try Status.bind(to: stmt, value: row.status, at: &index)
      try Data.bind(to: stmt, value: row.bytes, at: &index)
      try UUID.bind(to: stmt, value: row.uuid, at: &index)
      try Date.bind(to: stmt, value: row.epoch, at: &index)
      try TextDate?.bind(to: stmt, value: row.epochText.map(TextDate.init), at: &index)
      try [String].bind(to: stmt, value: row.tags, at: &index)
      try [String: Int].bind(to: stmt, value: row.counts, at: &index)
      try UUIDText.bind(to: stmt, value: UUIDText(row.uuidText), at: &index)
      try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(row.epochMillis), at: &index)
      try String.bind(to: stmt, value: row.fixed, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "defaults_row" ("id", "zero", "minus_five", "yes", "no", "one", "minus_half", "small", "large", "quoted", "empty", "status", "bytes", "uuid", "epoch", "epoch_text", "tags", "counts", "uuid_text", "epoch_millis") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "zero" = "excluded"."zero", "minus_five" = "excluded"."minus_five", "yes" = "excluded"."yes", "no" = "excluded"."no", "one" = "excluded"."one", "minus_half" = "excluded"."minus_half", "small" = "excluded"."small", "large" = "excluded"."large", "quoted" = "excluded"."quoted", "empty" = "excluded"."empty", "status" = "excluded"."status", "bytes" = "excluded"."bytes", "uuid" = "excluded"."uuid", "epoch" = "excluded"."epoch", "epoch_text" = "excluded"."epoch_text", "tags" = "excluded"."tags", "counts" = "excluded"."counts", "uuid_text" = "excluded"."uuid_text", "epoch_millis" = "excluded"."epoch_millis" RETURNING "defaults_row"."id", "defaults_row"."zero", "defaults_row"."minus_five", "defaults_row"."yes", "defaults_row"."no", "defaults_row"."one", "defaults_row"."minus_half", "defaults_row"."small", "defaults_row"."large", "defaults_row"."quoted", "defaults_row"."empty", "defaults_row"."status", "defaults_row"."bytes", "defaults_row"."uuid", "defaults_row"."epoch", "defaults_row"."epoch_text", "defaults_row"."tags", "defaults_row"."counts", "defaults_row"."uuid_text", "defaults_row"."epoch_millis", "defaults_row"."fixed""#
  static let upsertUpdatesOnConflict = true
}

extension Defaults: Equatable {}

/* Input:

@Table
struct Represented {
  typealias RawID = Int
  var id: ID
  @Column(as: UUIDText.self) var token: UUID
  @Column(as: UUIDText.self) var optionalToken: UUID?
  @Column(as: EpochMilliseconds.self) var seenAt: Date
  @Column(as: EpochMilliseconds.self) var leftAt: Date?
  @Column(as: TextDate.self) var createdAt: Date
  @Column(as: JSON<[String: String]>.self) var payload: [String: String]
  @Column(as: JSON<Int>.self) var number: Int
  @Column(as: JSON<Double>.self) var ratio: Double
}
*/
struct Represented {
  typealias RawID = Int
  var id: ID
  var token: UUID
  var optionalToken: UUID?
  var seenAt: Date
  var leftAt: Date?
  var createdAt: Date
  var payload: [String: String]
  var number: Int
  var ratio: Double

  // Member expansion:

  typealias ID = Loom.EntityID<Represented, Int>
  typealias Live = Loom.Live<Represented>

  init(
    id: ID,
    token: UUID,
    optionalToken: UUID? = nil,
    seenAt: Date,
    leftAt: Date? = nil,
    createdAt: Date,
    payload: [String: String],
    number: Int,
    ratio: Double
  ) {
    self.id = id
    self.token = token
    self.optionalToken = optionalToken
    self.seenAt = seenAt
    self.leftAt = leftAt
    self.createdAt = createdAt
    self.payload = payload
    self.number = number
    self.ratio = ratio
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let token: LoomCore.ColumnExpression<UUIDText>
    let optionalToken: LoomCore.ColumnExpression<UUIDText?>
    let seenAt: LoomCore.ColumnExpression<EpochMilliseconds>
    let leftAt: LoomCore.ColumnExpression<EpochMilliseconds?>
    let createdAt: LoomCore.ColumnExpression<TextDate>
    let payload: LoomCore.ColumnExpression<Loom.JSON<[String: String]>>
    let number: LoomCore.ColumnExpression<Loom.JSON<Int>>
    let ratio: LoomCore.ColumnExpression<Loom.JSON<Double>>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.token = LoomCore.ColumnExpression("token", of: qualifier)
      self.optionalToken = LoomCore.ColumnExpression("optional_token", of: qualifier)
      self.seenAt = LoomCore.ColumnExpression("seen_at", of: qualifier)
      self.leftAt = LoomCore.ColumnExpression("left_at", of: qualifier)
      self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
      self.payload = LoomCore.ColumnExpression("payload", of: qualifier)
      self.number = LoomCore.ColumnExpression("number", of: qualifier)
      self.ratio = LoomCore.ColumnExpression("ratio", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Represented
    var id: ID?
    var token: UUID
    var optionalToken: UUID?
    var seenAt: Date
    var leftAt: Date?
    var createdAt: Date
    var payload: [String: String]
    var number: Int
    var ratio: Double
    init(
      id: ID? = nil,
      token: UUID,
      optionalToken: UUID?,
      seenAt: Date,
      leftAt: Date?,
      createdAt: Date,
      payload: [String: String],
      number: Int,
      ratio: Double
    ) {
      self.id = id
      self.token = token
      self.optionalToken = optionalToken
      self.seenAt = seenAt
      self.leftAt = leftAt
      self.createdAt = createdAt
      self.payload = payload
      self.number = number
      self.ratio = ratio
    }
    init(_ row: Represented) {
      self.init(
        id: row.id,
        token: row.token,
        optionalToken: row.optionalToken,
        seenAt: row.seenAt,
        leftAt: row.leftAt,
        createdAt: row.createdAt,
        payload: row.payload,
        number: row.number,
        ratio: row.ratio
      )
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Represented
    var token: Loom.Field<UUID> = .unset
    var optionalToken: Loom.Field<UUID?> = .unset
    var seenAt: Loom.Field<Date> = .unset
    var leftAt: Loom.Field<Date?> = .unset
    var createdAt: Loom.Field<Date> = .unset
    var payload: Loom.Field<[String: String]> = .unset
    var number: Loom.Field<Int> = .unset
    var ratio: Loom.Field<Double> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.token { result.append(("\"token\"", UUIDText(value).managedBinder)) }
      if case .set(let value) = self.optionalToken { result.append(("\"optional_token\"", value.map(UUIDText.init).managedBinder)) }
      if case .set(let value) = self.seenAt { result.append(("\"seen_at\"", EpochMilliseconds(value).managedBinder)) }
      if case .set(let value) = self.leftAt { result.append(("\"left_at\"", value.map(EpochMilliseconds.init).managedBinder)) }
      if case .set(let value) = self.createdAt { result.append(("\"created_at\"", TextDate(value).managedBinder)) }
      if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
      if case .set(let value) = self.number { result.append(("\"number\"", Loom.JSON(value).managedBinder)) }
      if case .set(let value) = self.ratio { result.append(("\"ratio\"", Loom.JSON(value).managedBinder)) }
      return result
    }
  }
}

extension Represented: Loom.Record {
  static let tableName: String = "represented"
  static let columnNames: [String] = ["id", "token", "optional_token", "seen_at", "left_at", "created_at", "payload", "number", "ratio"]
  static let columns: Columns = Columns(qualifier: "represented")
  static let selectList: String =
    #""represented"."id", "represented"."token", "represented"."optional_token", "represented"."seen_at", "represented"."left_at", "represented"."created_at", "represented"."payload", "represented"."number", "represented"."ratio""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Represented {
    Represented(
      id: try ID.column(of: stmt, at: &index),
      token: try UUIDText.column(of: stmt, at: &index).value,
      optionalToken: try UUIDText?.column(of: stmt, at: &index)?.value,
      seenAt: try EpochMilliseconds.column(of: stmt, at: &index).value,
      leftAt: try EpochMilliseconds?.column(of: stmt, at: &index)?.value,
      createdAt: try TextDate.column(of: stmt, at: &index).value,
      payload: try Loom.JSON<[String: String]>.column(of: stmt, at: &index).value,
      number: try Loom.JSON<Int>.column(of: stmt, at: &index).value,
      ratio: try Loom.JSON<Double>.column(of: stmt, at: &index).value
    )
  }
}

extension Represented: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""represented"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "represented"."id", "represented"."token", "represented"."optional_token", "represented"."seen_at", "represented"."left_at", "represented"."created_at", "represented"."payload", "represented"."number", "represented"."ratio" FROM "represented" WHERE "represented"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "represented" WHERE "represented"."id" = ?"#
}

extension Represented: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "represented",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "token", storage: .strict(UUIDText.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "optional_token", storage: .strict(UUIDText.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "seen_at", storage: .strict(EpochMilliseconds.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "left_at", storage: .strict(EpochMilliseconds.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "created_at", storage: .strict(TextDate.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "payload", storage: .strict(Loom.JSON<[String: String]>.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "number", storage: .strict(Loom.JSON<Int>.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "ratio", storage: .strict(Loom.JSON<Double>.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "represented" ("id", "token", "optional_token", "seen_at", "left_at", "created_at", "payload", "number", "ratio") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING "represented"."id", "represented"."token", "represented"."optional_token", "represented"."seen_at", "represented"."left_at", "represented"."created_at", "represented"."payload", "represented"."number", "represented"."ratio""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "represented" ("id", "token", "optional_token", "seen_at", "left_at", "created_at", "payload", "number", "ratio") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "represented"."id", "represented"."token", "represented"."optional_token", "represented"."seen_at", "represented"."left_at", "represented"."created_at", "represented"."payload", "represented"."number", "represented"."ratio""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try UUIDText.bind(to: stmt, value: UUIDText(draft.token), at: &index)
      try UUIDText?.bind(to: stmt, value: draft.optionalToken.map(UUIDText.init), at: &index)
      try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(draft.seenAt), at: &index)
      try EpochMilliseconds?.bind(to: stmt, value: draft.leftAt.map(EpochMilliseconds.init), at: &index)
      try TextDate.bind(to: stmt, value: TextDate(draft.createdAt), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
      try Loom.JSON<Int>.bind(to: stmt, value: Loom.JSON(draft.number), at: &index)
      try Loom.JSON<Double>.bind(to: stmt, value: Loom.JSON(draft.ratio), at: &index)
    }
  }
  static func insertBinder(_ row: Represented) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try UUIDText.bind(to: stmt, value: UUIDText(row.token), at: &index)
      try UUIDText?.bind(to: stmt, value: row.optionalToken.map(UUIDText.init), at: &index)
      try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(row.seenAt), at: &index)
      try EpochMilliseconds?.bind(to: stmt, value: row.leftAt.map(EpochMilliseconds.init), at: &index)
      try TextDate.bind(to: stmt, value: TextDate(row.createdAt), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
      try Loom.JSON<Int>.bind(to: stmt, value: Loom.JSON(row.number), at: &index)
      try Loom.JSON<Double>.bind(to: stmt, value: Loom.JSON(row.ratio), at: &index)
    }
  }
}

extension Represented: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "represented" WHERE "represented"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "represented" SET "token" = ?, "optional_token" = ?, "seen_at" = ?, "left_at" = ?, "created_at" = ?, "payload" = ?, "number" = ?, "ratio" = ? WHERE "represented"."id" = ? RETURNING "represented"."id", "represented"."token", "represented"."optional_token", "represented"."seen_at", "represented"."left_at", "represented"."created_at", "represented"."payload", "represented"."number", "represented"."ratio""#
  static func updateBinder(_ row: Represented) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try UUIDText.bind(to: stmt, value: UUIDText(row.token), at: &index)
      try UUIDText?.bind(to: stmt, value: row.optionalToken.map(UUIDText.init), at: &index)
      try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(row.seenAt), at: &index)
      try EpochMilliseconds?.bind(to: stmt, value: row.leftAt.map(EpochMilliseconds.init), at: &index)
      try TextDate.bind(to: stmt, value: TextDate(row.createdAt), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
      try Loom.JSON<Int>.bind(to: stmt, value: Loom.JSON(row.number), at: &index)
      try Loom.JSON<Double>.bind(to: stmt, value: Loom.JSON(row.ratio), at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "represented" ("id", "token", "optional_token", "seen_at", "left_at", "created_at", "payload", "number", "ratio") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "token" = "excluded"."token", "optional_token" = "excluded"."optional_token", "seen_at" = "excluded"."seen_at", "left_at" = "excluded"."left_at", "created_at" = "excluded"."created_at", "payload" = "excluded"."payload", "number" = "excluded"."number", "ratio" = "excluded"."ratio" RETURNING "represented"."id", "represented"."token", "represented"."optional_token", "represented"."seen_at", "represented"."left_at", "represented"."created_at", "represented"."payload", "represented"."number", "represented"."ratio""#
  static let upsertUpdatesOnConflict = true
}

extension Represented: Equatable {}

/* Input:

@Table
struct EveryType {
  typealias RawID = Int
  var id: ID
  var int: Int
  var int32: Int32
  var int64: Int64
  var bool: Bool
  var float: Float
  var double: Double
  var string: String
  var data: Data
  var uuid: UUID
  var date: Date
  var textDate: TextDate
  var optionalInt: Int?
  var optionalString: String?
  var optionalData: Data?
  var status: Status
  var optionalStatus: Status?
  @Column var tags: [String]
  @Column var counts: [String: Int]
  var mood: Mood
  @Column(references: .none) var fileID: File.ID?
}
*/
struct EveryType {
  typealias RawID = Int
  var id: ID
  var int: Int
  var int32: Int32
  var int64: Int64
  var bool: Bool
  var float: Float
  var double: Double
  var string: String
  var data: Data
  var uuid: UUID
  var date: Date
  var textDate: TextDate
  var optionalInt: Int?
  var optionalString: String?
  var optionalData: Data?
  var status: Status
  var optionalStatus: Status?
  var tags: [String]
  var counts: [String: Int]
  var mood: Mood
  var fileID: File.ID?

  // Member expansion:

  typealias ID = Loom.EntityID<EveryType, Int>
  typealias Live = Loom.Live<EveryType>

  init(
    id: ID,
    int: Int,
    int32: Int32,
    int64: Int64,
    bool: Bool,
    float: Float,
    double: Double,
    string: String,
    data: Data,
    uuid: UUID,
    date: Date,
    textDate: TextDate,
    optionalInt: Int? = nil,
    optionalString: String? = nil,
    optionalData: Data? = nil,
    status: Status,
    optionalStatus: Status? = nil,
    tags: [String],
    counts: [String: Int],
    mood: Mood,
    fileID: File.ID? = nil
  ) {
    self.id = id
    self.int = int
    self.int32 = int32
    self.int64 = int64
    self.bool = bool
    self.float = float
    self.double = double
    self.string = string
    self.data = data
    self.uuid = uuid
    self.date = date
    self.textDate = textDate
    self.optionalInt = optionalInt
    self.optionalString = optionalString
    self.optionalData = optionalData
    self.status = status
    self.optionalStatus = optionalStatus
    self.tags = tags
    self.counts = counts
    self.mood = mood
    self.fileID = fileID
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let int: LoomCore.ColumnExpression<Int>
    let int32: LoomCore.ColumnExpression<Int32>
    let int64: LoomCore.ColumnExpression<Int64>
    let bool: LoomCore.ColumnExpression<Bool>
    let float: LoomCore.ColumnExpression<Float>
    let double: LoomCore.ColumnExpression<Double>
    let string: LoomCore.ColumnExpression<String>
    let data: LoomCore.ColumnExpression<Data>
    let uuid: LoomCore.ColumnExpression<UUID>
    let date: LoomCore.ColumnExpression<Date>
    let textDate: LoomCore.ColumnExpression<TextDate>
    let optionalInt: LoomCore.ColumnExpression<Int?>
    let optionalString: LoomCore.ColumnExpression<String?>
    let optionalData: LoomCore.ColumnExpression<Data?>
    let status: LoomCore.ColumnExpression<Status>
    let optionalStatus: LoomCore.ColumnExpression<Status?>
    let tags: LoomCore.ColumnExpression<[String]>
    let counts: LoomCore.ColumnExpression<[String: Int]>
    let mood: LoomCore.ColumnExpression<Mood>
    let fileID: LoomCore.ColumnExpression<File.ID?>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.int = LoomCore.ColumnExpression("int", of: qualifier)
      self.int32 = LoomCore.ColumnExpression("int32", of: qualifier)
      self.int64 = LoomCore.ColumnExpression("int64", of: qualifier)
      self.bool = LoomCore.ColumnExpression("bool", of: qualifier)
      self.float = LoomCore.ColumnExpression("float", of: qualifier)
      self.double = LoomCore.ColumnExpression("double", of: qualifier)
      self.string = LoomCore.ColumnExpression("string", of: qualifier)
      self.data = LoomCore.ColumnExpression("data", of: qualifier)
      self.uuid = LoomCore.ColumnExpression("uuid", of: qualifier)
      self.date = LoomCore.ColumnExpression("date", of: qualifier)
      self.textDate = LoomCore.ColumnExpression("text_date", of: qualifier)
      self.optionalInt = LoomCore.ColumnExpression("optional_int", of: qualifier)
      self.optionalString = LoomCore.ColumnExpression("optional_string", of: qualifier)
      self.optionalData = LoomCore.ColumnExpression("optional_data", of: qualifier)
      self.status = LoomCore.ColumnExpression("status", of: qualifier)
      self.optionalStatus = LoomCore.ColumnExpression("optional_status", of: qualifier)
      self.tags = LoomCore.ColumnExpression("tags", of: qualifier)
      self.counts = LoomCore.ColumnExpression("counts", of: qualifier)
      self.mood = LoomCore.ColumnExpression("mood", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = EveryType
    var id: ID?
    var int: Int
    var int32: Int32
    var int64: Int64
    var bool: Bool
    var float: Float
    var double: Double
    var string: String
    var data: Data
    var uuid: UUID
    var date: Date
    var textDate: TextDate
    var optionalInt: Int?
    var optionalString: String?
    var optionalData: Data?
    var status: Status
    var optionalStatus: Status?
    var tags: [String]
    var counts: [String: Int]
    var mood: Mood
    var fileID: File.ID?
    init(
      id: ID? = nil,
      int: Int,
      int32: Int32,
      int64: Int64,
      bool: Bool,
      float: Float,
      double: Double,
      string: String,
      data: Data,
      uuid: UUID,
      date: Date,
      textDate: TextDate,
      optionalInt: Int?,
      optionalString: String?,
      optionalData: Data?,
      status: Status,
      optionalStatus: Status?,
      tags: [String],
      counts: [String: Int],
      mood: Mood,
      fileID: File.ID?
    ) {
      self.id = id
      self.int = int
      self.int32 = int32
      self.int64 = int64
      self.bool = bool
      self.float = float
      self.double = double
      self.string = string
      self.data = data
      self.uuid = uuid
      self.date = date
      self.textDate = textDate
      self.optionalInt = optionalInt
      self.optionalString = optionalString
      self.optionalData = optionalData
      self.status = status
      self.optionalStatus = optionalStatus
      self.tags = tags
      self.counts = counts
      self.mood = mood
      self.fileID = fileID
    }
    init(_ row: EveryType) {
      self.init(
        id: row.id,
        int: row.int,
        int32: row.int32,
        int64: row.int64,
        bool: row.bool,
        float: row.float,
        double: row.double,
        string: row.string,
        data: row.data,
        uuid: row.uuid,
        date: row.date,
        textDate: row.textDate,
        optionalInt: row.optionalInt,
        optionalString: row.optionalString,
        optionalData: row.optionalData,
        status: row.status,
        optionalStatus: row.optionalStatus,
        tags: row.tags,
        counts: row.counts,
        mood: row.mood,
        fileID: row.fileID
      )
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = EveryType
    var int: Loom.Field<Int> = .unset
    var int32: Loom.Field<Int32> = .unset
    var int64: Loom.Field<Int64> = .unset
    var bool: Loom.Field<Bool> = .unset
    var float: Loom.Field<Float> = .unset
    var double: Loom.Field<Double> = .unset
    var string: Loom.Field<String> = .unset
    var data: Loom.Field<Data> = .unset
    var uuid: Loom.Field<UUID> = .unset
    var date: Loom.Field<Date> = .unset
    var textDate: Loom.Field<TextDate> = .unset
    var optionalInt: Loom.Field<Int?> = .unset
    var optionalString: Loom.Field<String?> = .unset
    var optionalData: Loom.Field<Data?> = .unset
    var status: Loom.Field<Status> = .unset
    var optionalStatus: Loom.Field<Status?> = .unset
    var tags: Loom.Field<[String]> = .unset
    var counts: Loom.Field<[String: Int]> = .unset
    var mood: Loom.Field<Mood> = .unset
    var fileID: Loom.Field<File.ID?> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.int { result.append(("\"int\"", value.managedBinder)) }
      if case .set(let value) = self.int32 { result.append(("\"int32\"", value.managedBinder)) }
      if case .set(let value) = self.int64 { result.append(("\"int64\"", value.managedBinder)) }
      if case .set(let value) = self.bool { result.append(("\"bool\"", value.managedBinder)) }
      if case .set(let value) = self.float { result.append(("\"float\"", value.managedBinder)) }
      if case .set(let value) = self.double { result.append(("\"double\"", value.managedBinder)) }
      if case .set(let value) = self.string { result.append(("\"string\"", value.managedBinder)) }
      if case .set(let value) = self.data { result.append(("\"data\"", value.managedBinder)) }
      if case .set(let value) = self.uuid { result.append(("\"uuid\"", value.managedBinder)) }
      if case .set(let value) = self.date { result.append(("\"date\"", value.managedBinder)) }
      if case .set(let value) = self.textDate { result.append(("\"text_date\"", value.managedBinder)) }
      if case .set(let value) = self.optionalInt { result.append(("\"optional_int\"", value.managedBinder)) }
      if case .set(let value) = self.optionalString { result.append(("\"optional_string\"", value.managedBinder)) }
      if case .set(let value) = self.optionalData { result.append(("\"optional_data\"", value.managedBinder)) }
      if case .set(let value) = self.status { result.append(("\"status\"", value.managedBinder)) }
      if case .set(let value) = self.optionalStatus { result.append(("\"optional_status\"", value.managedBinder)) }
      if case .set(let value) = self.tags { result.append(("\"tags\"", value.managedBinder)) }
      if case .set(let value) = self.counts { result.append(("\"counts\"", value.managedBinder)) }
      if case .set(let value) = self.mood { result.append(("\"mood\"", value.managedBinder)) }
      if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
      return result
    }
  }
}

extension EveryType: Loom.Record {
  static let tableName: String = "every_type"
  static let columnNames: [String] = ["id", "int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional_int", "optional_string", "optional_data", "status", "optional_status", "tags", "counts", "mood", "file_id"]
  static let columns: Columns = Columns(qualifier: "every_type")
  static let selectList: String =
    #""every_type"."id", "every_type"."int", "every_type"."int32", "every_type"."int64", "every_type"."bool", "every_type"."float", "every_type"."double", "every_type"."string", "every_type"."data", "every_type"."uuid", "every_type"."date", "every_type"."text_date", "every_type"."optional_int", "every_type"."optional_string", "every_type"."optional_data", "every_type"."status", "every_type"."optional_status", "every_type"."tags", "every_type"."counts", "every_type"."mood", "every_type"."file_id""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> EveryType {
    EveryType(
      id: try ID.column(of: stmt, at: &index),
      int: try Int.column(of: stmt, at: &index),
      int32: try Int32.column(of: stmt, at: &index),
      int64: try Int64.column(of: stmt, at: &index),
      bool: try Bool.column(of: stmt, at: &index),
      float: try Float.column(of: stmt, at: &index),
      double: try Double.column(of: stmt, at: &index),
      string: try String.column(of: stmt, at: &index),
      data: try Data.column(of: stmt, at: &index),
      uuid: try UUID.column(of: stmt, at: &index),
      date: try Date.column(of: stmt, at: &index),
      textDate: try TextDate.column(of: stmt, at: &index),
      optionalInt: try Int?.column(of: stmt, at: &index),
      optionalString: try String?.column(of: stmt, at: &index),
      optionalData: try Data?.column(of: stmt, at: &index),
      status: try Status.column(of: stmt, at: &index),
      optionalStatus: try Status?.column(of: stmt, at: &index),
      tags: try [String].column(of: stmt, at: &index),
      counts: try [String: Int].column(of: stmt, at: &index),
      mood: try Mood.column(of: stmt, at: &index),
      fileID: try File.ID?.column(of: stmt, at: &index)
    )
  }
}

extension EveryType: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""every_type"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "every_type"."id", "every_type"."int", "every_type"."int32", "every_type"."int64", "every_type"."bool", "every_type"."float", "every_type"."double", "every_type"."string", "every_type"."data", "every_type"."uuid", "every_type"."date", "every_type"."text_date", "every_type"."optional_int", "every_type"."optional_string", "every_type"."optional_data", "every_type"."status", "every_type"."optional_status", "every_type"."tags", "every_type"."counts", "every_type"."mood", "every_type"."file_id" FROM "every_type" WHERE "every_type"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "every_type" WHERE "every_type"."id" = ?"#
}

extension EveryType: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "every_type",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "int", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "int32", storage: .strict(Int32.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "int64", storage: .strict(Int64.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "bool", storage: .strict(Bool.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "float", storage: .strict(Float.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "double", storage: .strict(Double.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "string", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "data", storage: .strict(Data.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "uuid", storage: .strict(UUID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "date", storage: .strict(Date.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "text_date", storage: .strict(TextDate.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "optional_int", storage: .strict(Int.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "optional_string", storage: .strict(String.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "optional_data", storage: .strict(Data.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "status", storage: .strict(Status.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "optional_status", storage: .strict(Status.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "tags", storage: .strict([String].defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "counts", storage: .strict([String: Int].defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "mood", storage: .strict(Mood.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: true),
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
    #"INSERT INTO "every_type" ("id", "int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional_int", "optional_string", "optional_data", "status", "optional_status", "tags", "counts", "mood", "file_id") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING "every_type"."id", "every_type"."int", "every_type"."int32", "every_type"."int64", "every_type"."bool", "every_type"."float", "every_type"."double", "every_type"."string", "every_type"."data", "every_type"."uuid", "every_type"."date", "every_type"."text_date", "every_type"."optional_int", "every_type"."optional_string", "every_type"."optional_data", "every_type"."status", "every_type"."optional_status", "every_type"."tags", "every_type"."counts", "every_type"."mood", "every_type"."file_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "every_type" ("id", "int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional_int", "optional_string", "optional_data", "status", "optional_status", "tags", "counts", "mood", "file_id") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "every_type"."id", "every_type"."int", "every_type"."int32", "every_type"."int64", "every_type"."bool", "every_type"."float", "every_type"."double", "every_type"."string", "every_type"."data", "every_type"."uuid", "every_type"."date", "every_type"."text_date", "every_type"."optional_int", "every_type"."optional_string", "every_type"."optional_data", "every_type"."status", "every_type"."optional_status", "every_type"."tags", "every_type"."counts", "every_type"."mood", "every_type"."file_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Int.bind(to: stmt, value: draft.int, at: &index)
      try Int32.bind(to: stmt, value: draft.int32, at: &index)
      try Int64.bind(to: stmt, value: draft.int64, at: &index)
      try Bool.bind(to: stmt, value: draft.bool, at: &index)
      try Float.bind(to: stmt, value: draft.float, at: &index)
      try Double.bind(to: stmt, value: draft.double, at: &index)
      try String.bind(to: stmt, value: draft.string, at: &index)
      try Data.bind(to: stmt, value: draft.data, at: &index)
      try UUID.bind(to: stmt, value: draft.uuid, at: &index)
      try Date.bind(to: stmt, value: draft.date, at: &index)
      try TextDate.bind(to: stmt, value: draft.textDate, at: &index)
      try Int?.bind(to: stmt, value: draft.optionalInt, at: &index)
      try String?.bind(to: stmt, value: draft.optionalString, at: &index)
      try Data?.bind(to: stmt, value: draft.optionalData, at: &index)
      try Status.bind(to: stmt, value: draft.status, at: &index)
      try Status?.bind(to: stmt, value: draft.optionalStatus, at: &index)
      try [String].bind(to: stmt, value: draft.tags, at: &index)
      try [String: Int].bind(to: stmt, value: draft.counts, at: &index)
      try Mood.bind(to: stmt, value: draft.mood, at: &index)
      try File.ID?.bind(to: stmt, value: draft.fileID, at: &index)
    }
  }
  static func insertBinder(_ row: EveryType) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.int, at: &index)
      try Int32.bind(to: stmt, value: row.int32, at: &index)
      try Int64.bind(to: stmt, value: row.int64, at: &index)
      try Bool.bind(to: stmt, value: row.bool, at: &index)
      try Float.bind(to: stmt, value: row.float, at: &index)
      try Double.bind(to: stmt, value: row.double, at: &index)
      try String.bind(to: stmt, value: row.string, at: &index)
      try Data.bind(to: stmt, value: row.data, at: &index)
      try UUID.bind(to: stmt, value: row.uuid, at: &index)
      try Date.bind(to: stmt, value: row.date, at: &index)
      try TextDate.bind(to: stmt, value: row.textDate, at: &index)
      try Int?.bind(to: stmt, value: row.optionalInt, at: &index)
      try String?.bind(to: stmt, value: row.optionalString, at: &index)
      try Data?.bind(to: stmt, value: row.optionalData, at: &index)
      try Status.bind(to: stmt, value: row.status, at: &index)
      try Status?.bind(to: stmt, value: row.optionalStatus, at: &index)
      try [String].bind(to: stmt, value: row.tags, at: &index)
      try [String: Int].bind(to: stmt, value: row.counts, at: &index)
      try Mood.bind(to: stmt, value: row.mood, at: &index)
      try File.ID?.bind(to: stmt, value: row.fileID, at: &index)
    }
  }
}

extension EveryType: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "every_type" WHERE "every_type"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "every_type" SET "int" = ?, "int32" = ?, "int64" = ?, "bool" = ?, "float" = ?, "double" = ?, "string" = ?, "data" = ?, "uuid" = ?, "date" = ?, "text_date" = ?, "optional_int" = ?, "optional_string" = ?, "optional_data" = ?, "status" = ?, "optional_status" = ?, "tags" = ?, "counts" = ?, "mood" = ?, "file_id" = ? WHERE "every_type"."id" = ? RETURNING "every_type"."id", "every_type"."int", "every_type"."int32", "every_type"."int64", "every_type"."bool", "every_type"."float", "every_type"."double", "every_type"."string", "every_type"."data", "every_type"."uuid", "every_type"."date", "every_type"."text_date", "every_type"."optional_int", "every_type"."optional_string", "every_type"."optional_data", "every_type"."status", "every_type"."optional_status", "every_type"."tags", "every_type"."counts", "every_type"."mood", "every_type"."file_id""#
  static func updateBinder(_ row: EveryType) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.int, at: &index)
      try Int32.bind(to: stmt, value: row.int32, at: &index)
      try Int64.bind(to: stmt, value: row.int64, at: &index)
      try Bool.bind(to: stmt, value: row.bool, at: &index)
      try Float.bind(to: stmt, value: row.float, at: &index)
      try Double.bind(to: stmt, value: row.double, at: &index)
      try String.bind(to: stmt, value: row.string, at: &index)
      try Data.bind(to: stmt, value: row.data, at: &index)
      try UUID.bind(to: stmt, value: row.uuid, at: &index)
      try Date.bind(to: stmt, value: row.date, at: &index)
      try TextDate.bind(to: stmt, value: row.textDate, at: &index)
      try Int?.bind(to: stmt, value: row.optionalInt, at: &index)
      try String?.bind(to: stmt, value: row.optionalString, at: &index)
      try Data?.bind(to: stmt, value: row.optionalData, at: &index)
      try Status.bind(to: stmt, value: row.status, at: &index)
      try Status?.bind(to: stmt, value: row.optionalStatus, at: &index)
      try [String].bind(to: stmt, value: row.tags, at: &index)
      try [String: Int].bind(to: stmt, value: row.counts, at: &index)
      try Mood.bind(to: stmt, value: row.mood, at: &index)
      try File.ID?.bind(to: stmt, value: row.fileID, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "every_type" ("id", "int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional_int", "optional_string", "optional_data", "status", "optional_status", "tags", "counts", "mood", "file_id") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "int" = "excluded"."int", "int32" = "excluded"."int32", "int64" = "excluded"."int64", "bool" = "excluded"."bool", "float" = "excluded"."float", "double" = "excluded"."double", "string" = "excluded"."string", "data" = "excluded"."data", "uuid" = "excluded"."uuid", "date" = "excluded"."date", "text_date" = "excluded"."text_date", "optional_int" = "excluded"."optional_int", "optional_string" = "excluded"."optional_string", "optional_data" = "excluded"."optional_data", "status" = "excluded"."status", "optional_status" = "excluded"."optional_status", "tags" = "excluded"."tags", "counts" = "excluded"."counts", "mood" = "excluded"."mood", "file_id" = "excluded"."file_id" RETURNING "every_type"."id", "every_type"."int", "every_type"."int32", "every_type"."int64", "every_type"."bool", "every_type"."float", "every_type"."double", "every_type"."string", "every_type"."data", "every_type"."uuid", "every_type"."date", "every_type"."text_date", "every_type"."optional_int", "every_type"."optional_string", "every_type"."optional_data", "every_type"."status", "every_type"."optional_status", "every_type"."tags", "every_type"."counts", "every_type"."mood", "every_type"."file_id""#
  static let upsertUpdatesOnConflict = true
}

extension EveryType: Equatable {}

/* Input:

@Table
struct InitialValues {
  typealias RawID = Int
  var id: ID
  var count: Int = 0
  @Column var tags: [String] = []
  var note: String?
  let kind: String
  @Transient var isSelected: Bool = false
  @Transient var cache: Int?
}
*/
struct InitialValues {
  typealias RawID = Int
  var id: ID
  var count: Int = 0
  var tags: [String] = []
  var note: String?
  let kind: String
  var isSelected: Bool = false
  var cache: Int?

  // Member expansion:

  typealias ID = Loom.EntityID<InitialValues, Int>
  typealias Live = Loom.Live<InitialValues>

  init(
    id: ID,
    count: Int = 0,
    tags: [String] = [],
    note: String? = nil,
    kind: String,
    isSelected: Bool = false,
    cache: Int? = nil
  ) {
    self.id = id
    self.count = count
    self.tags = tags
    self.note = note
    self.kind = kind
    self.isSelected = isSelected
    self.cache = cache
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let count: LoomCore.ColumnExpression<Int>
    let tags: LoomCore.ColumnExpression<[String]>
    let note: LoomCore.ColumnExpression<String?>
    let kind: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.count = LoomCore.ColumnExpression("count", of: qualifier)
      self.tags = LoomCore.ColumnExpression("tags", of: qualifier)
      self.note = LoomCore.ColumnExpression("note", of: qualifier)
      self.kind = LoomCore.ColumnExpression("kind", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = InitialValues
    var id: ID?
    var count: Int
    var tags: [String]
    var note: String?
    var kind: String
    init(id: ID? = nil, count: Int = 0, tags: [String] = [], note: String?, kind: String) {
      self.id = id
      self.count = count
      self.tags = tags
      self.note = note
      self.kind = kind
    }
    init(_ row: InitialValues) {
      self.init(id: row.id, count: row.count, tags: row.tags, note: row.note, kind: row.kind)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = InitialValues
    var count: Loom.Field<Int> = .unset
    var tags: Loom.Field<[String]> = .unset
    var note: Loom.Field<String?> = .unset
    var kind: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
      if case .set(let value) = self.tags { result.append(("\"tags\"", value.managedBinder)) }
      if case .set(let value) = self.note { result.append(("\"note\"", value.managedBinder)) }
      if case .set(let value) = self.kind { result.append(("\"kind\"", value.managedBinder)) }
      return result
    }
  }
}

extension InitialValues: Loom.Record {
  static let tableName: String = "initial_values"
  static let columnNames: [String] = ["id", "count", "tags", "note", "kind"]
  static let columns: Columns = Columns(qualifier: "initial_values")
  static let selectList: String =
    #""initial_values"."id", "initial_values"."count", "initial_values"."tags", "initial_values"."note", "initial_values"."kind""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> InitialValues {
    InitialValues(
      id: try ID.column(of: stmt, at: &index),
      count: try Int.column(of: stmt, at: &index),
      tags: try [String].column(of: stmt, at: &index),
      note: try String?.column(of: stmt, at: &index),
      kind: try String.column(of: stmt, at: &index)
    )
  }
}

extension InitialValues: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""initial_values"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "initial_values"."id", "initial_values"."count", "initial_values"."tags", "initial_values"."note", "initial_values"."kind" FROM "initial_values" WHERE "initial_values"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "initial_values" WHERE "initial_values"."id" = ?"#
}

extension InitialValues: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "initial_values",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "tags", storage: .strict([String].defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "note", storage: .strict(String.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "kind", storage: .strict(String.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "initial_values" ("id", "count", "tags", "note", "kind") VALUES (?, ?, ?, ?, ?) RETURNING "initial_values"."id", "initial_values"."count", "initial_values"."tags", "initial_values"."note", "initial_values"."kind""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "initial_values" ("id", "count", "tags", "note", "kind") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "initial_values"."id", "initial_values"."count", "initial_values"."tags", "initial_values"."note", "initial_values"."kind""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Int.bind(to: stmt, value: draft.count, at: &index)
      try [String].bind(to: stmt, value: draft.tags, at: &index)
      try String?.bind(to: stmt, value: draft.note, at: &index)
      try String.bind(to: stmt, value: draft.kind, at: &index)
    }
  }
  static func insertBinder(_ row: InitialValues) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.count, at: &index)
      try [String].bind(to: stmt, value: row.tags, at: &index)
      try String?.bind(to: stmt, value: row.note, at: &index)
      try String.bind(to: stmt, value: row.kind, at: &index)
    }
  }
}

extension InitialValues: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "initial_values" WHERE "initial_values"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "initial_values" SET "count" = ?, "tags" = ?, "note" = ?, "kind" = ? WHERE "initial_values"."id" = ? RETURNING "initial_values"."id", "initial_values"."count", "initial_values"."tags", "initial_values"."note", "initial_values"."kind""#
  static func updateBinder(_ row: InitialValues) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.count, at: &index)
      try [String].bind(to: stmt, value: row.tags, at: &index)
      try String?.bind(to: stmt, value: row.note, at: &index)
      try String.bind(to: stmt, value: row.kind, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "initial_values" ("id", "count", "tags", "note", "kind") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "count" = "excluded"."count", "tags" = "excluded"."tags", "note" = "excluded"."note", "kind" = "excluded"."kind" RETURNING "initial_values"."id", "initial_values"."count", "initial_values"."tags", "initial_values"."note", "initial_values"."kind""#
  static let upsertUpdatesOnConflict = true
}

extension InitialValues: Equatable {}

/* Input:

@Table
struct Tally {
  typealias RawID = Int
  var id: Self.ID
  var count: Int = Self.start
  static let start = 10
}
*/
struct Tally {
  typealias RawID = Int
  var id: Self.ID
  var count: Int = Self.start
  static let start = 10

  // Member expansion:

  typealias ID = Loom.EntityID<Tally, Int>
  typealias Live = Loom.Live<Tally>

  init(id: Self.ID, count: Int = Self.start) {
    self.id = id
    self.count = count
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<Tally.ID>
    let count: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.count = LoomCore.ColumnExpression("count", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Tally
    var id: Tally.ID?
    var count: Int
    init(id: Tally.ID? = nil, count: Int = Tally.start) {
      self.id = id
      self.count = count
    }
    init(_ row: Tally) {
      self.init(id: row.id, count: row.count)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Tally
    var count: Loom.Field<Int> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
      return result
    }
  }
}

extension Tally: Loom.Record {
  static let tableName: String = "tally"
  static let columnNames: [String] = ["id", "count"]
  static let columns: Columns = Columns(qualifier: "tally")
  static let selectList: String = #""tally"."id", "tally"."count""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Tally {
    Tally(
      id: try Self.ID.column(of: stmt, at: &index),
      count: try Int.column(of: stmt, at: &index)
    )
  }
}

extension Tally: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""tally"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "tally"."id", "tally"."count" FROM "tally" WHERE "tally"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "tally" WHERE "tally"."id" = ?"#
}

extension Tally: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "tally",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(Self.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "tally" ("id", "count") VALUES (?, ?) RETURNING "tally"."id", "tally"."count""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "tally" ("id", "count") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "tally"."id", "tally"."count""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Self.ID?.bind(to: stmt, value: draft.id, at: &index)
      try Int.bind(to: stmt, value: draft.count, at: &index)
    }
  }
  static func insertBinder(_ row: Tally) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Self.ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.count, at: &index)
    }
  }
}

extension Tally: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "tally" WHERE "tally"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "tally" SET "count" = ? WHERE "tally"."id" = ? RETURNING "tally"."id", "tally"."count""#
  static func updateBinder(_ row: Tally) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.count, at: &index)
      try Self.ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "tally" ("id", "count") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "count" = "excluded"."count" RETURNING "tally"."id", "tally"."count""#
  static let upsertUpdatesOnConflict = true
}

extension Tally: Equatable {}

/* Input:

@Table
struct Hygiene {
  typealias RawID = Int
  var id: ID
  var result: Int
  var qualifier: String
  var index: Int
  var stmt: String
  var value: String?
  var row: Int
  var draft: Int
  var tableName: String
  var schema: String
}
*/
struct Hygiene {
  typealias RawID = Int
  var id: ID
  var result: Int
  var qualifier: String
  var index: Int
  var stmt: String
  var value: String?
  var row: Int
  var draft: Int
  var tableName: String
  var schema: String

  // Member expansion:

  typealias ID = Loom.EntityID<Hygiene, Int>
  typealias Live = Loom.Live<Hygiene>

  init(
    id: ID,
    result: Int,
    qualifier: String,
    index: Int,
    stmt: String,
    value: String? = nil,
    row: Int,
    draft: Int,
    tableName: String,
    schema: String
  ) {
    self.id = id
    self.result = result
    self.qualifier = qualifier
    self.index = index
    self.stmt = stmt
    self.value = value
    self.row = row
    self.draft = draft
    self.tableName = tableName
    self.schema = schema
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let result: LoomCore.ColumnExpression<Int>
    let qualifier: LoomCore.ColumnExpression<String>
    let index: LoomCore.ColumnExpression<Int>
    let stmt: LoomCore.ColumnExpression<String>
    let value: LoomCore.ColumnExpression<String?>
    let row: LoomCore.ColumnExpression<Int>
    let draft: LoomCore.ColumnExpression<Int>
    let tableName: LoomCore.ColumnExpression<String>
    let schema: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.result = LoomCore.ColumnExpression("result", of: qualifier)
      self.qualifier = LoomCore.ColumnExpression("qualifier", of: qualifier)
      self.index = LoomCore.ColumnExpression("index", of: qualifier)
      self.stmt = LoomCore.ColumnExpression("stmt", of: qualifier)
      self.value = LoomCore.ColumnExpression("value", of: qualifier)
      self.row = LoomCore.ColumnExpression("row", of: qualifier)
      self.draft = LoomCore.ColumnExpression("draft", of: qualifier)
      self.tableName = LoomCore.ColumnExpression("table_name", of: qualifier)
      self.schema = LoomCore.ColumnExpression("schema", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Hygiene
    var id: ID?
    var result: Int
    var qualifier: String
    var index: Int
    var stmt: String
    var value: String?
    var row: Int
    var draft: Int
    var tableName: String
    var schema: String
    init(
      id: ID? = nil,
      result: Int,
      qualifier: String,
      index: Int,
      stmt: String,
      value: String?,
      row: Int,
      draft: Int,
      tableName: String,
      schema: String
    ) {
      self.id = id
      self.result = result
      self.qualifier = qualifier
      self.index = index
      self.stmt = stmt
      self.value = value
      self.row = row
      self.draft = draft
      self.tableName = tableName
      self.schema = schema
    }
    init(_ row: Hygiene) {
      self.init(
        id: row.id,
        result: row.result,
        qualifier: row.qualifier,
        index: row.index,
        stmt: row.stmt,
        value: row.value,
        row: row.row,
        draft: row.draft,
        tableName: row.tableName,
        schema: row.schema
      )
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Hygiene
    var result: Loom.Field<Int> = .unset
    var qualifier: Loom.Field<String> = .unset
    var index: Loom.Field<Int> = .unset
    var stmt: Loom.Field<String> = .unset
    var value: Loom.Field<String?> = .unset
    var row: Loom.Field<Int> = .unset
    var draft: Loom.Field<Int> = .unset
    var tableName: Loom.Field<String> = .unset
    var schema: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.result { result.append(("\"result\"", value.managedBinder)) }
      if case .set(let value) = self.qualifier { result.append(("\"qualifier\"", value.managedBinder)) }
      if case .set(let value) = self.index { result.append(("\"index\"", value.managedBinder)) }
      if case .set(let value) = self.stmt { result.append(("\"stmt\"", value.managedBinder)) }
      if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
      if case .set(let value) = self.row { result.append(("\"row\"", value.managedBinder)) }
      if case .set(let value) = self.draft { result.append(("\"draft\"", value.managedBinder)) }
      if case .set(let value) = self.tableName { result.append(("\"table_name\"", value.managedBinder)) }
      if case .set(let value) = self.schema { result.append(("\"schema\"", value.managedBinder)) }
      return result
    }
  }
}

extension Hygiene: Loom.Record {
  static let tableName: String = "hygiene"
  static let columnNames: [String] = ["id", "result", "qualifier", "index", "stmt", "value", "row", "draft", "table_name", "schema"]
  static let columns: Columns = Columns(qualifier: "hygiene")
  static let selectList: String =
    #""hygiene"."id", "hygiene"."result", "hygiene"."qualifier", "hygiene"."index", "hygiene"."stmt", "hygiene"."value", "hygiene"."row", "hygiene"."draft", "hygiene"."table_name", "hygiene"."schema""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Hygiene {
    Hygiene(
      id: try ID.column(of: stmt, at: &index),
      result: try Int.column(of: stmt, at: &index),
      qualifier: try String.column(of: stmt, at: &index),
      index: try Int.column(of: stmt, at: &index),
      stmt: try String.column(of: stmt, at: &index),
      value: try String?.column(of: stmt, at: &index),
      row: try Int.column(of: stmt, at: &index),
      draft: try Int.column(of: stmt, at: &index),
      tableName: try String.column(of: stmt, at: &index),
      schema: try String.column(of: stmt, at: &index)
    )
  }
}

extension Hygiene: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""hygiene"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "hygiene"."id", "hygiene"."result", "hygiene"."qualifier", "hygiene"."index", "hygiene"."stmt", "hygiene"."value", "hygiene"."row", "hygiene"."draft", "hygiene"."table_name", "hygiene"."schema" FROM "hygiene" WHERE "hygiene"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "hygiene" WHERE "hygiene"."id" = ?"#
}

extension Hygiene: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "hygiene",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "result", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "qualifier", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "index", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "stmt", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "value", storage: .strict(String.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "row", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "draft", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "table_name", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "schema", storage: .strict(String.defaultSQLStorageType), nullable: false),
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
    #"INSERT INTO "hygiene" ("id", "result", "qualifier", "index", "stmt", "value", "row", "draft", "table_name", "schema") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING "hygiene"."id", "hygiene"."result", "hygiene"."qualifier", "hygiene"."index", "hygiene"."stmt", "hygiene"."value", "hygiene"."row", "hygiene"."draft", "hygiene"."table_name", "hygiene"."schema""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "hygiene" ("id", "result", "qualifier", "index", "stmt", "value", "row", "draft", "table_name", "schema") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "hygiene"."id", "hygiene"."result", "hygiene"."qualifier", "hygiene"."index", "hygiene"."stmt", "hygiene"."value", "hygiene"."row", "hygiene"."draft", "hygiene"."table_name", "hygiene"."schema""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Int.bind(to: stmt, value: draft.result, at: &index)
      try String.bind(to: stmt, value: draft.qualifier, at: &index)
      try Int.bind(to: stmt, value: draft.index, at: &index)
      try String.bind(to: stmt, value: draft.stmt, at: &index)
      try String?.bind(to: stmt, value: draft.value, at: &index)
      try Int.bind(to: stmt, value: draft.row, at: &index)
      try Int.bind(to: stmt, value: draft.draft, at: &index)
      try String.bind(to: stmt, value: draft.tableName, at: &index)
      try String.bind(to: stmt, value: draft.schema, at: &index)
    }
  }
  static func insertBinder(_ row: Hygiene) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.result, at: &index)
      try String.bind(to: stmt, value: row.qualifier, at: &index)
      try Int.bind(to: stmt, value: row.index, at: &index)
      try String.bind(to: stmt, value: row.stmt, at: &index)
      try String?.bind(to: stmt, value: row.value, at: &index)
      try Int.bind(to: stmt, value: row.row, at: &index)
      try Int.bind(to: stmt, value: row.draft, at: &index)
      try String.bind(to: stmt, value: row.tableName, at: &index)
      try String.bind(to: stmt, value: row.schema, at: &index)
    }
  }
}

extension Hygiene: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "hygiene" WHERE "hygiene"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "hygiene" SET "result" = ?, "qualifier" = ?, "index" = ?, "stmt" = ?, "value" = ?, "row" = ?, "draft" = ?, "table_name" = ?, "schema" = ? WHERE "hygiene"."id" = ? RETURNING "hygiene"."id", "hygiene"."result", "hygiene"."qualifier", "hygiene"."index", "hygiene"."stmt", "hygiene"."value", "hygiene"."row", "hygiene"."draft", "hygiene"."table_name", "hygiene"."schema""#
  static func updateBinder(_ row: Hygiene) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Int.bind(to: stmt, value: row.result, at: &index)
      try String.bind(to: stmt, value: row.qualifier, at: &index)
      try Int.bind(to: stmt, value: row.index, at: &index)
      try String.bind(to: stmt, value: row.stmt, at: &index)
      try String?.bind(to: stmt, value: row.value, at: &index)
      try Int.bind(to: stmt, value: row.row, at: &index)
      try Int.bind(to: stmt, value: row.draft, at: &index)
      try String.bind(to: stmt, value: row.tableName, at: &index)
      try String.bind(to: stmt, value: row.schema, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "hygiene" ("id", "result", "qualifier", "index", "stmt", "value", "row", "draft", "table_name", "schema") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "result" = "excluded"."result", "qualifier" = "excluded"."qualifier", "index" = "excluded"."index", "stmt" = "excluded"."stmt", "value" = "excluded"."value", "row" = "excluded"."row", "draft" = "excluded"."draft", "table_name" = "excluded"."table_name", "schema" = "excluded"."schema" RETURNING "hygiene"."id", "hygiene"."result", "hygiene"."qualifier", "hygiene"."index", "hygiene"."stmt", "hygiene"."value", "hygiene"."row", "hygiene"."draft", "hygiene"."table_name", "hygiene"."schema""#
  static let upsertUpdatesOnConflict = true
}

extension Hygiene: Equatable {}

/* Input:

@Table
struct Marker {
  typealias RawID = Int
  var id: ID
  @Column(version: true) var v: Int
}
*/
struct Marker {
  typealias RawID = Int
  var id: ID
  var v: Int

  // Member expansion:

  typealias ID = Loom.EntityID<Marker, Int>
  typealias Live = Loom.Live<Marker>

  init(id: ID, v: Int) {
    self.id = id
    self.v = v
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let v: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.v = LoomCore.ColumnExpression("v", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Marker
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: Marker) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Marker
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension Marker: Loom.Record {
  static let tableName: String = "marker"
  static let columnNames: [String] = ["id", "v"]
  static let columns: Columns = Columns(qualifier: "marker")
  static let selectList: String = #""marker"."id", "marker"."v""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Marker {
    Marker(
      id: try ID.column(of: stmt, at: &index),
      v: try Int.column(of: stmt, at: &index)
    )
  }
}

extension Marker: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""marker"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "marker"."id", "marker"."v" FROM "marker" WHERE "marker"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "marker" WHERE "marker"."id" = ?"#
}

extension Marker: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "marker",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "v", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: "0"),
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
    #"INSERT INTO "marker" ("id", "v") VALUES (?, 0) RETURNING "marker"."id", "marker"."v""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "marker" ("id", "v") VALUES (?, 0) ON CONFLICT DO NOTHING RETURNING "marker"."id", "marker"."v""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: Marker) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension Marker: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = "v"
  static let deleteByIDSQL: String = #"DELETE FROM "marker" WHERE "marker"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "marker" SET "v" = "marker"."v" + 1 WHERE "marker"."id" = ? AND "marker"."v" = ? RETURNING "marker"."id", "marker"."v""#
  static func updateBinder(_ row: Marker) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.v, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "marker" ("id", "v") VALUES (?, 0) ON CONFLICT ("id") DO UPDATE SET "v" = "marker"."v" + 1 RETURNING "marker"."id", "marker"."v""#
  static let upsertUpdatesOnConflict = true
}

extension Marker: Equatable {}
