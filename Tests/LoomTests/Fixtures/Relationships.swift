// swift-format-ignore-file
//
// Hand-written macro expansions (`13-roadmap.md` Phase 1): what `@Table` and `@View` generate for the
// inputs shown, written out as `01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.3
// and `05-relationships.md` §4 print it. The macro attributes are not applied here; each input is quoted
// in a comment above its expansion.
//
// Relationship shapes of `05-relationships.md`: a self-reference, `@Relation(inverse:)`, `@Relation(via:)`, an
// optional to-one, `references: .none`, a to-one to an identified view, a child table without a key, records
// whose column types are `Equatable` only, and the child of a target without a primary key.

import Foundation
import Loom

/* Input:

@Table
struct Node {
  typealias RawID = Int
  var id: Node.ID
  var parentID: Node.ID?
  var name: String
  var children: [Node]
}
*/
struct Node {
  typealias RawID = Int
  var id: Node.ID
  var parentID: Node.ID?
  var name: String
  var children: [Node]

  // Member expansion:

  typealias ID = Loom.EntityID<Node, Int>
  typealias Live = Loom.Live<Node>

  init(id: Node.ID, parentID: Node.ID? = nil, name: String, children: [Node] = []) {
    self.id = id
    self.parentID = parentID
    self.name = name
    self.children = children
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<Node.ID>
    let parentID: LoomCore.ColumnExpression<Node.ID?>
    let name: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.parentID = LoomCore.ColumnExpression("parent_id", of: qualifier)
      self.name = LoomCore.ColumnExpression("name", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Node
    var id: Node.ID?
    var parentID: Node.ID?
    var name: String
    init(id: Node.ID? = nil, parentID: Node.ID?, name: String) {
      self.id = id
      self.parentID = parentID
      self.name = name
    }
    init(_ row: Node) {
      self.init(id: row.id, parentID: row.parentID, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Node
    var parentID: Loom.Field<Node.ID?> = .unset
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.parentID { result.append(("\"parent_id\"", value.managedBinder)) }
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Node: Loom.Record {
  static let tableName: String = "node"
  static let columnNames: [String] = ["id", "parent_id", "name"]
  static let columns: Columns = Columns(qualifier: "node")
  static let selectList: String = #""node"."id", "node"."parent_id", "node"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Node {
    Node(
      id: try Node.ID.column(of: stmt, at: &index),
      parentID: try Node.ID?.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index),
      children: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Node], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.children, child: Node.self, inverse: nil, property: "children", on: database)
  }
}

extension Node: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""node"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "node"."id", "node"."parent_id", "node"."name" FROM "node" WHERE "node"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "node" WHERE "node"."id" = ?"#
}

extension Node: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "node",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(Node.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "parent_id", storage: .strict(Node.ID.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "name", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["parent_id"], target: Node.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true),
  ]

  static let insertSQL: String =
    #"INSERT INTO "node" ("id", "parent_id", "name") VALUES (?, ?, ?) RETURNING "node"."id", "node"."parent_id", "node"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "node" ("id", "parent_id", "name") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "node"."id", "node"."parent_id", "node"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Node.ID?.bind(to: stmt, value: draft.id, at: &index)
      try Node.ID?.bind(to: stmt, value: draft.parentID, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Node) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Node.ID.bind(to: stmt, value: row.id, at: &index)
      try Node.ID?.bind(to: stmt, value: row.parentID, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Node: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "node" WHERE "node"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "node" SET "parent_id" = ?, "name" = ? WHERE "node"."id" = ? RETURNING "node"."id", "node"."parent_id", "node"."name""#
  static func updateBinder(_ row: Node) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Node.ID?.bind(to: stmt, value: row.parentID, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
      try Node.ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "node" ("id", "parent_id", "name") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "parent_id" = "excluded"."parent_id", "name" = "excluded"."name" RETURNING "node"."id", "node"."parent_id", "node"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Node: Equatable {}

/* Input:

@Table
struct Twig {
  typealias RawID = Int
  var id: ID
  var parentID: ID?
  var rootID: Self.ID?
  var children: [Twig]
}
*/
struct Twig {
  typealias RawID = Int
  var id: ID
  var parentID: ID?
  var rootID: Self.ID?
  var children: [Twig]

  // Member expansion:

  typealias ID = Loom.EntityID<Twig, Int>
  typealias Live = Loom.Live<Twig>

  init(id: ID, parentID: ID? = nil, rootID: Self.ID? = nil, children: [Twig] = []) {
    self.id = id
    self.parentID = parentID
    self.rootID = rootID
    self.children = children
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let parentID: LoomCore.ColumnExpression<ID?>
    let rootID: LoomCore.ColumnExpression<Twig.ID?>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.parentID = LoomCore.ColumnExpression("parent_id", of: qualifier)
      self.rootID = LoomCore.ColumnExpression("root_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Twig
    var id: ID?
    var parentID: ID?
    var rootID: Twig.ID?
    init(id: ID? = nil, parentID: ID?, rootID: Twig.ID?) {
      self.id = id
      self.parentID = parentID
      self.rootID = rootID
    }
    init(_ row: Twig) {
      self.init(id: row.id, parentID: row.parentID, rootID: row.rootID)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Twig
    var parentID: Loom.Field<ID?> = .unset
    var rootID: Loom.Field<Twig.ID?> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.parentID { result.append(("\"parent_id\"", value.managedBinder)) }
      if case .set(let value) = self.rootID { result.append(("\"root_id\"", value.managedBinder)) }
      return result
    }
  }
}

extension Twig: Loom.Record {
  static let tableName: String = "twig"
  static let columnNames: [String] = ["id", "parent_id", "root_id"]
  static let columns: Columns = Columns(qualifier: "twig")
  static let selectList: String = #""twig"."id", "twig"."parent_id", "twig"."root_id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Twig {
    Twig(
      id: try ID.column(of: stmt, at: &index),
      parentID: try ID?.column(of: stmt, at: &index),
      rootID: try Self.ID?.column(of: stmt, at: &index),
      children: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Twig], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.children, child: Twig.self, inverse: nil, property: "children", on: database)
  }
}

extension Twig: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""twig"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "twig"."id", "twig"."parent_id", "twig"."root_id" FROM "twig" WHERE "twig"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "twig" WHERE "twig"."id" = ?"#
}

extension Twig: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "twig",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "parent_id", storage: .strict(ID.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "root_id", storage: .strict(Self.ID.defaultSQLStorageType), nullable: true),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["parent_id"], target: Twig.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["root_id"], target: Twig.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "parent_id", target: Twig.self, keyPath: \Twig.parentID, nullable: true),
    Loom.ForeignKeyDescriptor(column: "root_id", target: Twig.self, keyPath: \Twig.rootID, nullable: true),
  ]

  static let insertSQL: String =
    #"INSERT INTO "twig" ("id", "parent_id", "root_id") VALUES (?, ?, ?) RETURNING "twig"."id", "twig"."parent_id", "twig"."root_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "twig" ("id", "parent_id", "root_id") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "twig"."id", "twig"."parent_id", "twig"."root_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try ID?.bind(to: stmt, value: draft.parentID, at: &index)
      try Self.ID?.bind(to: stmt, value: draft.rootID, at: &index)
    }
  }
  static func insertBinder(_ row: Twig) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try ID?.bind(to: stmt, value: row.parentID, at: &index)
      try Self.ID?.bind(to: stmt, value: row.rootID, at: &index)
    }
  }
}

extension Twig: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "twig" WHERE "twig"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "twig" SET "parent_id" = ?, "root_id" = ? WHERE "twig"."id" = ? RETURNING "twig"."id", "twig"."parent_id", "twig"."root_id""#
  static func updateBinder(_ row: Twig) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: row.parentID, at: &index)
      try Self.ID?.bind(to: stmt, value: row.rootID, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "twig" ("id", "parent_id", "root_id") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "parent_id" = "excluded"."parent_id", "root_id" = "excluded"."root_id" RETURNING "twig"."id", "twig"."parent_id", "twig"."root_id""#
  static let upsertUpdatesOnConflict = true
}

extension Twig: Equatable {}

/* Input:

@Table
struct Writer {
  typealias RawID = Int
  var id: ID
  var name: String
  @Relation(inverse: \Document.authorID) var authored: [Document]
  @Relation(inverse: \Document.editorID) var edited: [Document]
}
*/
struct Writer {
  typealias RawID = Int
  var id: ID
  var name: String
  var authored: [Document]
  var edited: [Document]

  // Member expansion:

  typealias ID = Loom.EntityID<Writer, Int>
  typealias Live = Loom.Live<Writer>

  init(id: ID, name: String, authored: [Document] = [], edited: [Document] = []) {
    self.id = id
    self.name = name
    self.authored = authored
    self.edited = edited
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
    typealias OwningRecord = Writer
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: Writer) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Writer
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Writer: Loom.Record {
  static let tableName: String = "writer"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "writer")
  static let selectList: String = #""writer"."id", "writer"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Writer {
    Writer(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index),
      authored: [],
      edited: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Writer], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.authored, child: Document.self, inverse: \Document.authorID, property: "authored", on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.edited, child: Document.self, inverse: \Document.editorID, property: "edited", on: database)
  }
}

extension Writer: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""writer"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "writer"."id", "writer"."name" FROM "writer" WHERE "writer"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "writer" WHERE "writer"."id" = ?"#
}

extension Writer: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "writer",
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
    #"INSERT INTO "writer" ("id", "name") VALUES (?, ?) RETURNING "writer"."id", "writer"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "writer" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "writer"."id", "writer"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Writer) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Writer: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "writer" WHERE "writer"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "writer" SET "name" = ? WHERE "writer"."id" = ? RETURNING "writer"."id", "writer"."name""#
  static func updateBinder(_ row: Writer) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "writer" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "writer"."id", "writer"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Writer: Equatable {}

/* Input:

@Table
struct Document {
  typealias RawID = Int
  var id: ID
  var authorID: Writer.ID
  var editorID: Writer.ID?
  var ownerID: User.ID
  var title: String
}
*/
struct Document {
  typealias RawID = Int
  var id: ID
  var authorID: Writer.ID
  var editorID: Writer.ID?
  var ownerID: User.ID
  var title: String

  // Member expansion:

  typealias ID = Loom.EntityID<Document, Int>
  typealias Live = Loom.Live<Document>

  init(id: ID, authorID: Writer.ID, editorID: Writer.ID? = nil, ownerID: User.ID, title: String) {
    self.id = id
    self.authorID = authorID
    self.editorID = editorID
    self.ownerID = ownerID
    self.title = title
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let authorID: LoomCore.ColumnExpression<Writer.ID>
    let editorID: LoomCore.ColumnExpression<Writer.ID?>
    let ownerID: LoomCore.ColumnExpression<User.ID>
    let title: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.authorID = LoomCore.ColumnExpression("author_id", of: qualifier)
      self.editorID = LoomCore.ColumnExpression("editor_id", of: qualifier)
      self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
      self.title = LoomCore.ColumnExpression("title", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Document
    var id: ID?
    var authorID: Writer.ID
    var editorID: Writer.ID?
    var ownerID: User.ID
    var title: String
    init(id: ID? = nil, authorID: Writer.ID, editorID: Writer.ID?, ownerID: User.ID, title: String) {
      self.id = id
      self.authorID = authorID
      self.editorID = editorID
      self.ownerID = ownerID
      self.title = title
    }
    init(_ row: Document) {
      self.init(id: row.id, authorID: row.authorID, editorID: row.editorID, ownerID: row.ownerID, title: row.title)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Document
    var authorID: Loom.Field<Writer.ID> = .unset
    var editorID: Loom.Field<Writer.ID?> = .unset
    var ownerID: Loom.Field<User.ID> = .unset
    var title: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.authorID { result.append(("\"author_id\"", value.managedBinder)) }
      if case .set(let value) = self.editorID { result.append(("\"editor_id\"", value.managedBinder)) }
      if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
      if case .set(let value) = self.title { result.append(("\"title\"", value.managedBinder)) }
      return result
    }
  }
}

extension Document: Loom.Record {
  static let tableName: String = "document"
  static let columnNames: [String] = ["id", "author_id", "editor_id", "owner_id", "title"]
  static let columns: Columns = Columns(qualifier: "document")
  static let selectList: String =
    #""document"."id", "document"."author_id", "document"."editor_id", "document"."owner_id", "document"."title""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Document {
    Document(
      id: try ID.column(of: stmt, at: &index),
      authorID: try Writer.ID.column(of: stmt, at: &index),
      editorID: try Writer.ID?.column(of: stmt, at: &index),
      ownerID: try User.ID.column(of: stmt, at: &index),
      title: try String.column(of: stmt, at: &index)
    )
  }
}

extension Document: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""document"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "document"."id", "document"."author_id", "document"."editor_id", "document"."owner_id", "document"."title" FROM "document" WHERE "document"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "document" WHERE "document"."id" = ?"#
}

extension Document: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "document",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "author_id", storage: .strict(Writer.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "editor_id", storage: .strict(Writer.ID.defaultSQLStorageType), nullable: true),
      Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "title", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["author_id"], target: Writer.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["editor_id"], target: Writer.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "author_id", target: Writer.self, keyPath: \Document.authorID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "editor_id", target: Writer.self, keyPath: \Document.editorID, nullable: true),
    Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Document.ownerID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "document" ("id", "author_id", "editor_id", "owner_id", "title") VALUES (?, ?, ?, ?, ?) RETURNING "document"."id", "document"."author_id", "document"."editor_id", "document"."owner_id", "document"."title""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "document" ("id", "author_id", "editor_id", "owner_id", "title") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "document"."id", "document"."author_id", "document"."editor_id", "document"."owner_id", "document"."title""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Writer.ID.bind(to: stmt, value: draft.authorID, at: &index)
      try Writer.ID?.bind(to: stmt, value: draft.editorID, at: &index)
      try User.ID.bind(to: stmt, value: draft.ownerID, at: &index)
      try String.bind(to: stmt, value: draft.title, at: &index)
    }
  }
  static func insertBinder(_ row: Document) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Writer.ID.bind(to: stmt, value: row.authorID, at: &index)
      try Writer.ID?.bind(to: stmt, value: row.editorID, at: &index)
      try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
      try String.bind(to: stmt, value: row.title, at: &index)
    }
  }
}

extension Document: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "document" WHERE "document"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "document" SET "author_id" = ?, "editor_id" = ?, "owner_id" = ?, "title" = ? WHERE "document"."id" = ? RETURNING "document"."id", "document"."author_id", "document"."editor_id", "document"."owner_id", "document"."title""#
  static func updateBinder(_ row: Document) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Writer.ID.bind(to: stmt, value: row.authorID, at: &index)
      try Writer.ID?.bind(to: stmt, value: row.editorID, at: &index)
      try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
      try String.bind(to: stmt, value: row.title, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "document" ("id", "author_id", "editor_id", "owner_id", "title") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "author_id" = "excluded"."author_id", "editor_id" = "excluded"."editor_id", "owner_id" = "excluded"."owner_id", "title" = "excluded"."title" RETURNING "document"."id", "document"."author_id", "document"."editor_id", "document"."owner_id", "document"."title""#
  static let upsertUpdatesOnConflict = true
}

extension Document: Equatable {}

/* Input:

@Table
struct Reader {
  typealias RawID = Int
  var id: ID
  var authored: [Document]
  @Relation(inverse: \Document.ownerID) var owned: [Document]
}
*/
struct Reader {
  typealias RawID = Int
  var id: ID
  var authored: [Document]
  var owned: [Document]

  // Member expansion:

  typealias ID = Loom.EntityID<Reader, Int>
  typealias Live = Loom.Live<Reader>

  init(id: ID, authored: [Document] = [], owned: [Document] = []) {
    self.id = id
    self.authored = authored
    self.owned = owned
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Reader
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: Reader) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Reader
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension Reader: Loom.Record {
  static let tableName: String = "reader"
  static let columnNames: [String] = ["id"]
  static let columns: Columns = Columns(qualifier: "reader")
  static let selectList: String = #""reader"."id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Reader {
    Reader(
      id: try ID.column(of: stmt, at: &index),
      authored: [],
      owned: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Reader], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.authored, child: Document.self, inverse: nil, property: "authored", on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.owned, child: Document.self, inverse: \Document.ownerID, property: "owned", on: database)
  }
}

extension Reader: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""reader"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String = #"SELECT "reader"."id" FROM "reader" WHERE "reader"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "reader" WHERE "reader"."id" = ?"#
}

extension Reader: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "reader",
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
    #"INSERT INTO "reader" ("id") VALUES (?) RETURNING "reader"."id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "reader" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "reader"."id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: Reader) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension Reader: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "reader" WHERE "reader"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "reader"."id" FROM "reader" WHERE "reader"."id" = ?"#
  static func updateBinder(_ row: Reader) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "reader" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "reader"."id""#
  static let upsertUpdatesOnConflict = false
}

extension Reader: Equatable {}

/* Input:

@Table
struct Attachment {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID?
  var owner: User?
}
*/
struct Attachment {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID?
  var owner: User?

  // Member expansion:

  typealias ID = Loom.EntityID<Attachment, Int>
  typealias Live = Loom.Live<Attachment>

  init(id: ID, ownerID: User.ID? = nil, owner: User? = nil) {
    self.id = id
    self.ownerID = ownerID
    self.owner = owner
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let ownerID: LoomCore.ColumnExpression<User.ID?>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Attachment
    var id: ID?
    var ownerID: User.ID?
    init(id: ID? = nil, ownerID: User.ID?) {
      self.id = id
      self.ownerID = ownerID
    }
    init(_ row: Attachment) {
      self.init(id: row.id, ownerID: row.ownerID)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Attachment
    var ownerID: Loom.Field<User.ID?> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
      return result
    }
  }
}

extension Attachment: Loom.Record {
  static let tableName: String = "attachment"
  static let columnNames: [String] = ["id", "owner_id"]
  static let columns: Columns = Columns(qualifier: "attachment")
  static let selectList: String = #""attachment"."id", "attachment"."owner_id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Attachment {
    Attachment(
      id: try ID.column(of: stmt, at: &index),
      ownerID: try User.ID?.column(of: stmt, at: &index),
      owner: nil
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Attachment], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.owner, foreignKey: \.ownerID, target: User.self, on: database)
  }
}

extension Attachment: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""attachment"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "attachment"."id", "attachment"."owner_id" FROM "attachment" WHERE "attachment"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "attachment" WHERE "attachment"."id" = ?"#
}

extension Attachment: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "attachment",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: true),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Attachment.ownerID, nullable: true),
  ]

  static let insertSQL: String =
    #"INSERT INTO "attachment" ("id", "owner_id") VALUES (?, ?) RETURNING "attachment"."id", "attachment"."owner_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "attachment" ("id", "owner_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "attachment"."id", "attachment"."owner_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try User.ID?.bind(to: stmt, value: draft.ownerID, at: &index)
    }
  }
  static func insertBinder(_ row: Attachment) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try User.ID?.bind(to: stmt, value: row.ownerID, at: &index)
    }
  }
}

extension Attachment: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "attachment" WHERE "attachment"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "attachment" SET "owner_id" = ? WHERE "attachment"."id" = ? RETURNING "attachment"."id", "attachment"."owner_id""#
  static func updateBinder(_ row: Attachment) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID?.bind(to: stmt, value: row.ownerID, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "attachment" ("id", "owner_id") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "owner_id" = "excluded"."owner_id" RETURNING "attachment"."id", "attachment"."owner_id""#
  static let upsertUpdatesOnConflict = true
}

extension Attachment: Equatable {}

/* Input:

@Table
struct Revision {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var previousFileID: File.ID?
  @Relation(via: \Self.fileID) var file: File?
  @Relation(via: \Self.previousFileID) var previous: File?
}
*/
struct Revision {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var previousFileID: File.ID?
  var file: File?
  var previous: File?

  // Member expansion:

  typealias ID = Loom.EntityID<Revision, Int>
  typealias Live = Loom.Live<Revision>

  init(id: ID, fileID: File.ID, previousFileID: File.ID? = nil, file: File? = nil, previous: File? = nil) {
    self.id = id
    self.fileID = fileID
    self.previousFileID = previousFileID
    self.file = file
    self.previous = previous
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let fileID: LoomCore.ColumnExpression<File.ID>
    let previousFileID: LoomCore.ColumnExpression<File.ID?>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
      self.previousFileID = LoomCore.ColumnExpression("previous_file_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Revision
    var id: ID?
    var fileID: File.ID
    var previousFileID: File.ID?
    init(id: ID? = nil, fileID: File.ID, previousFileID: File.ID?) {
      self.id = id
      self.fileID = fileID
      self.previousFileID = previousFileID
    }
    init(_ row: Revision) {
      self.init(id: row.id, fileID: row.fileID, previousFileID: row.previousFileID)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Revision
    var fileID: Loom.Field<File.ID> = .unset
    var previousFileID: Loom.Field<File.ID?> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
      if case .set(let value) = self.previousFileID { result.append(("\"previous_file_id\"", value.managedBinder)) }
      return result
    }
  }
}

extension Revision: Loom.Record {
  static let tableName: String = "revision"
  static let columnNames: [String] = ["id", "file_id", "previous_file_id"]
  static let columns: Columns = Columns(qualifier: "revision")
  static let selectList: String =
    #""revision"."id", "revision"."file_id", "revision"."previous_file_id""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Revision {
    Revision(
      id: try ID.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index),
      previousFileID: try File.ID?.column(of: stmt, at: &index),
      file: nil,
      previous: nil
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Revision], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.previous, foreignKey: \.previousFileID, target: File.self, on: database)
  }
}

extension Revision: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""revision"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "revision"."id", "revision"."file_id", "revision"."previous_file_id" FROM "revision" WHERE "revision"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "revision" WHERE "revision"."id" = ?"#
}

extension Revision: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "revision",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "previous_file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: true),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["previous_file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \Revision.fileID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "previous_file_id", target: File.self, keyPath: \Revision.previousFileID, nullable: true),
  ]

  static let insertSQL: String =
    #"INSERT INTO "revision" ("id", "file_id", "previous_file_id") VALUES (?, ?, ?) RETURNING "revision"."id", "revision"."file_id", "revision"."previous_file_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "revision" ("id", "file_id", "previous_file_id") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "revision"."id", "revision"."file_id", "revision"."previous_file_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
      try File.ID?.bind(to: stmt, value: draft.previousFileID, at: &index)
    }
  }
  static func insertBinder(_ row: Revision) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try File.ID?.bind(to: stmt, value: row.previousFileID, at: &index)
    }
  }
}

extension Revision: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "revision" WHERE "revision"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "revision" SET "file_id" = ?, "previous_file_id" = ? WHERE "revision"."id" = ? RETURNING "revision"."id", "revision"."file_id", "revision"."previous_file_id""#
  static func updateBinder(_ row: Revision) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try File.ID?.bind(to: stmt, value: row.previousFileID, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "revision" ("id", "file_id", "previous_file_id") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "file_id" = "excluded"."file_id", "previous_file_id" = "excluded"."previous_file_id" RETURNING "revision"."id", "revision"."file_id", "revision"."previous_file_id""#
  static let upsertUpdatesOnConflict = true
}

extension Revision: Equatable {}

/* Input:

@Table
struct SoftLink {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var fileID: File.ID
  @Column(references: .none) var userID: User.ID
  @Column(references: .none) var collectorID: Collector.ID?
  var file: File?
  @Relation(via: \Self.fileID) var usage: FileUsage?
}
*/
struct SoftLink {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var userID: User.ID
  var collectorID: Collector.ID?
  var file: File?
  var usage: FileUsage?

  // Member expansion:

  typealias ID = Loom.EntityID<SoftLink, Int>
  typealias Live = Loom.Live<SoftLink>

  init(
    id: ID,
    fileID: File.ID,
    userID: User.ID,
    collectorID: Collector.ID? = nil,
    file: File? = nil,
    usage: FileUsage? = nil
  ) {
    self.id = id
    self.fileID = fileID
    self.userID = userID
    self.collectorID = collectorID
    self.file = file
    self.usage = usage
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let fileID: LoomCore.ColumnExpression<File.ID>
    let userID: LoomCore.ColumnExpression<User.ID>
    let collectorID: LoomCore.ColumnExpression<Collector.ID?>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.collectorID = LoomCore.ColumnExpression("collector_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = SoftLink
    var id: ID?
    var fileID: File.ID
    var userID: User.ID
    var collectorID: Collector.ID?
    init(id: ID? = nil, fileID: File.ID, userID: User.ID, collectorID: Collector.ID?) {
      self.id = id
      self.fileID = fileID
      self.userID = userID
      self.collectorID = collectorID
    }
    init(_ row: SoftLink) {
      self.init(id: row.id, fileID: row.fileID, userID: row.userID, collectorID: row.collectorID)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = SoftLink
    var fileID: Loom.Field<File.ID> = .unset
    var userID: Loom.Field<User.ID> = .unset
    var collectorID: Loom.Field<Collector.ID?> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
      if case .set(let value) = self.userID { result.append(("\"user_id\"", value.managedBinder)) }
      if case .set(let value) = self.collectorID { result.append(("\"collector_id\"", value.managedBinder)) }
      return result
    }
  }
}

extension SoftLink: Loom.Record {
  static let tableName: String = "soft_link"
  static let columnNames: [String] = ["id", "file_id", "user_id", "collector_id"]
  static let columns: Columns = Columns(qualifier: "soft_link")
  static let selectList: String =
    #""soft_link"."id", "soft_link"."file_id", "soft_link"."user_id", "soft_link"."collector_id""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> SoftLink {
    SoftLink(
      id: try ID.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index),
      userID: try User.ID.column(of: stmt, at: &index),
      collectorID: try Collector.ID?.column(of: stmt, at: &index),
      file: nil,
      usage: nil
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [SoftLink], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.usage, foreignKey: \.fileID, target: FileUsage.self, on: database)
  }
}

extension SoftLink: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""soft_link"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "soft_link"."id", "soft_link"."file_id", "soft_link"."user_id", "soft_link"."collector_id" FROM "soft_link" WHERE "soft_link"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "soft_link" WHERE "soft_link"."id" = ?"#
}

extension SoftLink: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "soft_link",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "collector_id", storage: .strict(Collector.ID.defaultSQLStorageType), nullable: true),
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
    #"INSERT INTO "soft_link" ("id", "file_id", "user_id", "collector_id") VALUES (?, ?, ?, ?) RETURNING "soft_link"."id", "soft_link"."file_id", "soft_link"."user_id", "soft_link"."collector_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "soft_link" ("id", "file_id", "user_id", "collector_id") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "soft_link"."id", "soft_link"."file_id", "soft_link"."user_id", "soft_link"."collector_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try Collector.ID?.bind(to: stmt, value: draft.collectorID, at: &index)
    }
  }
  static func insertBinder(_ row: SoftLink) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Collector.ID?.bind(to: stmt, value: row.collectorID, at: &index)
    }
  }
}

extension SoftLink: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "soft_link" WHERE "soft_link"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "soft_link" SET "file_id" = ?, "user_id" = ?, "collector_id" = ? WHERE "soft_link"."id" = ? RETURNING "soft_link"."id", "soft_link"."file_id", "soft_link"."user_id", "soft_link"."collector_id""#
  static func updateBinder(_ row: SoftLink) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Collector.ID?.bind(to: stmt, value: row.collectorID, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "soft_link" ("id", "file_id", "user_id", "collector_id") VALUES (?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "file_id" = "excluded"."file_id", "user_id" = "excluded"."user_id", "collector_id" = "excluded"."collector_id" RETURNING "soft_link"."id", "soft_link"."file_id", "soft_link"."user_id", "soft_link"."collector_id""#
  static let upsertUpdatesOnConflict = true
}

extension SoftLink: Equatable {}

/* Input:

@Table
struct Collector {
  typealias RawID = Int
  var id: ID
  var links: [SoftLink]
  var attributes: [Attributes]
}
*/
struct Collector {
  typealias RawID = Int
  var id: ID
  var links: [SoftLink]
  var attributes: [Attributes]

  // Member expansion:

  typealias ID = Loom.EntityID<Collector, Int>
  typealias Live = Loom.Live<Collector>

  init(id: ID, links: [SoftLink] = [], attributes: [Attributes] = []) {
    self.id = id
    self.links = links
    self.attributes = attributes
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Collector
    var id: ID?
    init(id: ID? = nil) {
      self.id = id
    }
    init(_ row: Collector) {
      self.init(id: row.id)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Collector
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension Collector: Loom.Record {
  static let tableName: String = "collector"
  static let columnNames: [String] = ["id"]
  static let columns: Columns = Columns(qualifier: "collector")
  static let selectList: String = #""collector"."id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Collector {
    Collector(
      id: try ID.column(of: stmt, at: &index),
      links: [],
      attributes: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Collector], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.links, child: SoftLink.self, inverse: nil, property: "links", on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
  }
}

extension Collector: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""collector"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String = #"SELECT "collector"."id" FROM "collector" WHERE "collector"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "collector" WHERE "collector"."id" = ?"#
}

extension Collector: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "collector",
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
    #"INSERT INTO "collector" ("id") VALUES (?) RETURNING "collector"."id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "collector" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "collector"."id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
    }
  }
  static func insertBinder(_ row: Collector) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
}

extension Collector: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "collector" WHERE "collector"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "collector"."id" FROM "collector" WHERE "collector"."id" = ?"#
  static func updateBinder(_ row: Collector) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "collector" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "collector"."id""#
  static let upsertUpdatesOnConflict = false
}

extension Collector: Equatable {}

/* Input:

@Table
struct Channel {
  typealias RawID = Int
  var id: ID
  var name: String
  var lines: [ChannelLine]
}
*/
struct Channel {
  typealias RawID = Int
  var id: ID
  var name: String
  var lines: [ChannelLine]

  // Member expansion:

  typealias ID = Loom.EntityID<Channel, Int>
  typealias Live = Loom.Live<Channel>

  init(id: ID, name: String, lines: [ChannelLine] = []) {
    self.id = id
    self.name = name
    self.lines = lines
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
    typealias OwningRecord = Channel
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: Channel) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Channel
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Channel: Loom.Record {
  static let tableName: String = "channel"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "channel")
  static let selectList: String = #""channel"."id", "channel"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Channel {
    Channel(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index),
      lines: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Channel], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.lines, child: ChannelLine.self, inverse: nil, property: "lines", on: database)
  }
}

extension Channel: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""channel"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "channel"."id", "channel"."name" FROM "channel" WHERE "channel"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "channel" WHERE "channel"."id" = ?"#
}

extension Channel: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "channel",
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
    #"INSERT INTO "channel" ("id", "name") VALUES (?, ?) RETURNING "channel"."id", "channel"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "channel" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "channel"."id", "channel"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Channel) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Channel: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "channel" WHERE "channel"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "channel" SET "name" = ? WHERE "channel"."id" = ? RETURNING "channel"."id", "channel"."name""#
  static func updateBinder(_ row: Channel) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "channel" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "channel"."id", "channel"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Channel: Equatable {}

/* Input:

@Table
struct ChannelLine {
  var channelID: Channel.ID
  var text: String
}
*/
struct ChannelLine {
  var channelID: Channel.ID
  var text: String

  // Member expansion:

  init(channelID: Channel.ID, text: String) {
    self.channelID = channelID
    self.text = text
  }

  struct Columns: Loom.ColumnNamespace {
    let channelID: LoomCore.ColumnExpression<Channel.ID>
    let text: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.channelID = LoomCore.ColumnExpression("channel_id", of: qualifier)
      self.text = LoomCore.ColumnExpression("text", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = ChannelLine
    var channelID: Channel.ID
    var text: String
    init(channelID: Channel.ID, text: String) {
      self.channelID = channelID
      self.text = text
    }
    init(_ row: ChannelLine) {
      self.init(channelID: row.channelID, text: row.text)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = ChannelLine
    var channelID: Loom.Field<Channel.ID> = .unset
    var text: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.channelID { result.append(("\"channel_id\"", value.managedBinder)) }
      if case .set(let value) = self.text { result.append(("\"text\"", value.managedBinder)) }
      return result
    }
  }
}

extension ChannelLine: Loom.Record {
  static let tableName: String = "channel_line"
  static let columnNames: [String] = ["channel_id", "text"]
  static let columns: Columns = Columns(qualifier: "channel_line")
  static let selectList: String = #""channel_line"."channel_id", "channel_line"."text""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> ChannelLine {
    ChannelLine(
      channelID: try Channel.ID.column(of: stmt, at: &index),
      text: try String.column(of: stmt, at: &index)
    )
  }
}

extension ChannelLine: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "channel_line",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "channel_id", storage: .strict(Channel.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "text", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: [],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["channel_id"], target: Channel.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "channel_id", target: Channel.self, keyPath: \ChannelLine.channelID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "channel_line" ("channel_id", "text") VALUES (?, ?) RETURNING "channel_line"."channel_id", "channel_line"."text""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "channel_line" ("channel_id", "text") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "channel_line"."channel_id", "channel_line"."text""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Channel.ID.bind(to: stmt, value: draft.channelID, at: &index)
      try String.bind(to: stmt, value: draft.text, at: &index)
    }
  }
  static func insertBinder(_ row: ChannelLine) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Channel.ID.bind(to: stmt, value: row.channelID, at: &index)
      try String.bind(to: stmt, value: row.text, at: &index)
    }
  }
}

extension ChannelLine: Equatable {}

/* Input:

@Table
struct Owner {
  typealias RawID = Int
  var id: ID
  var name: String
  var pets: [Pet]
}
*/
struct Owner {
  typealias RawID = Int
  var id: ID
  var name: String
  var pets: [Pet]

  // Member expansion:

  typealias ID = Loom.EntityID<Owner, Int>
  typealias Live = Loom.Live<Owner>

  init(id: ID, name: String, pets: [Pet] = []) {
    self.id = id
    self.name = name
    self.pets = pets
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
    typealias OwningRecord = Owner
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: Owner) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Owner
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
}

extension Owner: Loom.Record {
  static let tableName: String = "owner"
  static let columnNames: [String] = ["id", "name"]
  static let columns: Columns = Columns(qualifier: "owner")
  static let selectList: String = #""owner"."id", "owner"."name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Owner {
    Owner(
      id: try ID.column(of: stmt, at: &index),
      name: try String.column(of: stmt, at: &index),
      pets: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Owner], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.pets, child: Pet.self, inverse: nil, property: "pets", on: database)
  }
}

extension Owner: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""owner"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "owner"."id", "owner"."name" FROM "owner" WHERE "owner"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "owner" WHERE "owner"."id" = ?"#
}

extension Owner: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "owner",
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
    #"INSERT INTO "owner" ("id", "name") VALUES (?, ?) RETURNING "owner"."id", "owner"."name""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "owner" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "owner"."id", "owner"."name""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try String.bind(to: stmt, value: draft.name, at: &index)
    }
  }
  static func insertBinder(_ row: Owner) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try String.bind(to: stmt, value: row.name, at: &index)
    }
  }
}

extension Owner: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "owner" WHERE "owner"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "owner" SET "name" = ? WHERE "owner"."id" = ? RETURNING "owner"."id", "owner"."name""#
  static func updateBinder(_ row: Owner) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.name, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "owner" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "owner"."id", "owner"."name""#
  static let upsertUpdatesOnConflict = true
}

extension Owner: Equatable {}

/* Input:

@Table
struct Pet {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .cascade) var ownerID: Owner.ID
  var mood: Mood
  var owner: Owner?
}
*/
struct Pet {
  typealias RawID = Int
  var id: ID
  var ownerID: Owner.ID
  var mood: Mood
  var owner: Owner?

  // Member expansion:

  typealias ID = Loom.EntityID<Pet, Int>
  typealias Live = Loom.Live<Pet>

  init(id: ID, ownerID: Owner.ID, mood: Mood, owner: Owner? = nil) {
    self.id = id
    self.ownerID = ownerID
    self.mood = mood
    self.owner = owner
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let ownerID: LoomCore.ColumnExpression<Owner.ID>
    let mood: LoomCore.ColumnExpression<Mood>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
      self.mood = LoomCore.ColumnExpression("mood", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Pet
    var id: ID?
    var ownerID: Owner.ID
    var mood: Mood
    init(id: ID? = nil, ownerID: Owner.ID, mood: Mood) {
      self.id = id
      self.ownerID = ownerID
      self.mood = mood
    }
    init(_ row: Pet) {
      self.init(id: row.id, ownerID: row.ownerID, mood: row.mood)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Pet
    var ownerID: Loom.Field<Owner.ID> = .unset
    var mood: Loom.Field<Mood> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
      if case .set(let value) = self.mood { result.append(("\"mood\"", value.managedBinder)) }
      return result
    }
  }
}

extension Pet: Loom.Record {
  static let tableName: String = "pet"
  static let columnNames: [String] = ["id", "owner_id", "mood"]
  static let columns: Columns = Columns(qualifier: "pet")
  static let selectList: String = #""pet"."id", "pet"."owner_id", "pet"."mood""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Pet {
    Pet(
      id: try ID.column(of: stmt, at: &index),
      ownerID: try Owner.ID.column(of: stmt, at: &index),
      mood: try Mood.column(of: stmt, at: &index),
      owner: nil
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Pet], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.owner, foreignKey: \.ownerID, target: Owner.self, on: database)
  }
}

extension Pet: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""pet"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "pet"."id", "pet"."owner_id", "pet"."mood" FROM "pet" WHERE "pet"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "pet" WHERE "pet"."id" = ?"#
}

extension Pet: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "pet",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "owner_id", storage: .strict(Owner.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "mood", storage: .strict(Mood.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["owner_id"], target: Owner.self, onDelete: .cascade, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "owner_id", target: Owner.self, keyPath: \Pet.ownerID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "pet" ("id", "owner_id", "mood") VALUES (?, ?, ?) RETURNING "pet"."id", "pet"."owner_id", "pet"."mood""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "pet" ("id", "owner_id", "mood") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "pet"."id", "pet"."owner_id", "pet"."mood""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Owner.ID.bind(to: stmt, value: draft.ownerID, at: &index)
      try Mood.bind(to: stmt, value: draft.mood, at: &index)
    }
  }
  static func insertBinder(_ row: Pet) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Owner.ID.bind(to: stmt, value: row.ownerID, at: &index)
      try Mood.bind(to: stmt, value: row.mood, at: &index)
    }
  }
}

extension Pet: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "pet" WHERE "pet"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "pet" SET "owner_id" = ?, "mood" = ? WHERE "pet"."id" = ? RETURNING "pet"."id", "pet"."owner_id", "pet"."mood""#
  static func updateBinder(_ row: Pet) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Owner.ID.bind(to: stmt, value: row.ownerID, at: &index)
      try Mood.bind(to: stmt, value: row.mood, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "pet" ("id", "owner_id", "mood") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "owner_id" = "excluded"."owner_id", "mood" = "excluded"."mood" RETURNING "pet"."id", "pet"."owner_id", "pet"."mood""#
  static let upsertUpdatesOnConflict = true
}

extension Pet: Equatable {}

/* Input:

@Table
struct Squad {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var notes: [MembershipNote]
}
*/
struct Squad {
  var userID: User.ID
  var groupID: Group.ID
  var notes: [MembershipNote]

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

  typealias Live = Loom.Live<Squad>

  init(userID: User.ID, groupID: Group.ID, notes: [MembershipNote] = []) {
    self.userID = userID
    self.groupID = groupID
    self.notes = notes
  }

  struct Columns: Loom.ColumnNamespace {
    let userID: LoomCore.ColumnExpression<User.ID>
    let groupID: LoomCore.ColumnExpression<Group.ID>
    init(qualifier: String) {
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.groupID = LoomCore.ColumnExpression("group_id", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Squad
    var userID: User.ID
    var groupID: Group.ID
    init(userID: User.ID, groupID: Group.ID) {
      self.userID = userID
      self.groupID = groupID
    }
    init(_ row: Squad) {
      self.init(userID: row.userID, groupID: row.groupID)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Squad
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
  }
}

extension Squad: Loom.Record {
  static let tableName: String = "squad"
  static let columnNames: [String] = ["user_id", "group_id"]
  static let columns: Columns = Columns(qualifier: "squad")
  static let selectList: String = #""squad"."user_id", "squad"."group_id""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Squad {
    Squad(
      userID: try User.ID.column(of: stmt, at: &index),
      groupID: try Group.ID.column(of: stmt, at: &index),
      notes: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Squad], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.notes, child: MembershipNote.self, inverse: nil, property: "notes", on: database)
  }
}

extension Squad: Loom.Identified {
  static let primaryKeyColumns: [String] = ["user_id", "group_id"]
  static let primaryKeyPredicate: String = #""squad"."user_id" = ? AND "squad"."group_id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "squad"."user_id", "squad"."group_id" FROM "squad" WHERE "squad"."user_id" = ? AND "squad"."group_id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "squad" WHERE "squad"."user_id" = ? AND "squad"."group_id" = ?"#
}

extension Squad: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "squad",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "group_id", storage: .strict(Group.ID.defaultSQLStorageType), nullable: false),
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
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Squad.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "group_id", target: Group.self, keyPath: \Squad.groupID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "squad" ("user_id", "group_id") VALUES (?, ?) RETURNING "squad"."user_id", "squad"."group_id""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "squad" ("user_id", "group_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "squad"."user_id", "squad"."group_id""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try Group.ID.bind(to: stmt, value: draft.groupID, at: &index)
    }
  }
  static func insertBinder(_ row: Squad) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
    }
  }
}

extension Squad: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "squad" WHERE "squad"."user_id" = ? AND "squad"."group_id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"SELECT "squad"."user_id", "squad"."group_id" FROM "squad" WHERE "squad"."user_id" = ? AND "squad"."group_id" = ?"#
  static func updateBinder(_ row: Squad) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "squad" ("user_id", "group_id") VALUES (?, ?) ON CONFLICT ("user_id", "group_id") DO NOTHING RETURNING "squad"."user_id", "squad"."group_id""#
  static let upsertUpdatesOnConflict = false
}

extension Squad: Equatable {}

/* Input:

@Table
struct KeylessChild {
  typealias RawID = Int
  var id: ID
  var keylessID: Keyless.ID
  var text: String
}
*/
struct KeylessChild {
  typealias RawID = Int
  var id: ID
  var keylessID: Keyless.ID
  var text: String

  // Member expansion:

  typealias ID = Loom.EntityID<KeylessChild, Int>
  typealias Live = Loom.Live<KeylessChild>

  init(id: ID, keylessID: Keyless.ID, text: String) {
    self.id = id
    self.keylessID = keylessID
    self.text = text
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let keylessID: LoomCore.ColumnExpression<Keyless.ID>
    let text: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.keylessID = LoomCore.ColumnExpression("keyless_id", of: qualifier)
      self.text = LoomCore.ColumnExpression("text", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = KeylessChild
    var id: ID?
    var keylessID: Keyless.ID
    var text: String
    init(id: ID? = nil, keylessID: Keyless.ID, text: String) {
      self.id = id
      self.keylessID = keylessID
      self.text = text
    }
    init(_ row: KeylessChild) {
      self.init(id: row.id, keylessID: row.keylessID, text: row.text)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = KeylessChild
    var keylessID: Loom.Field<Keyless.ID> = .unset
    var text: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.keylessID { result.append(("\"keyless_id\"", value.managedBinder)) }
      if case .set(let value) = self.text { result.append(("\"text\"", value.managedBinder)) }
      return result
    }
  }
}

extension KeylessChild: Loom.Record {
  static let tableName: String = "keyless_child"
  static let columnNames: [String] = ["id", "keyless_id", "text"]
  static let columns: Columns = Columns(qualifier: "keyless_child")
  static let selectList: String =
    #""keyless_child"."id", "keyless_child"."keyless_id", "keyless_child"."text""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> KeylessChild {
    KeylessChild(
      id: try ID.column(of: stmt, at: &index),
      keylessID: try Keyless.ID.column(of: stmt, at: &index),
      text: try String.column(of: stmt, at: &index)
    )
  }
}

extension KeylessChild: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""keyless_child"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String =
    #"SELECT "keyless_child"."id", "keyless_child"."keyless_id", "keyless_child"."text" FROM "keyless_child" WHERE "keyless_child"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "keyless_child" WHERE "keyless_child"."id" = ?"#
}

extension KeylessChild: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "keyless_child",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "keyless_id", storage: .strict(Keyless.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "text", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["keyless_id"], target: Keyless.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "keyless_id", target: Keyless.self, keyPath: \KeylessChild.keylessID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "keyless_child" ("id", "keyless_id", "text") VALUES (?, ?, ?) RETURNING "keyless_child"."id", "keyless_child"."keyless_id", "keyless_child"."text""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "keyless_child" ("id", "keyless_id", "text") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "keyless_child"."id", "keyless_child"."keyless_id", "keyless_child"."text""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try Keyless.ID.bind(to: stmt, value: draft.keylessID, at: &index)
      try String.bind(to: stmt, value: draft.text, at: &index)
    }
  }
  static func insertBinder(_ row: KeylessChild) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Keyless.ID.bind(to: stmt, value: row.keylessID, at: &index)
      try String.bind(to: stmt, value: row.text, at: &index)
    }
  }
}

extension KeylessChild: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "keyless_child" WHERE "keyless_child"."id" = ? RETURNING 1"#
  static let updateSQL: String =
    #"UPDATE "keyless_child" SET "keyless_id" = ?, "text" = ? WHERE "keyless_child"."id" = ? RETURNING "keyless_child"."id", "keyless_child"."keyless_id", "keyless_child"."text""#
  static func updateBinder(_ row: KeylessChild) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try Keyless.ID.bind(to: stmt, value: row.keylessID, at: &index)
      try String.bind(to: stmt, value: row.text, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "keyless_child" ("id", "keyless_id", "text") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "keyless_id" = "excluded"."keyless_id", "text" = "excluded"."text" RETURNING "keyless_child"."id", "keyless_child"."keyless_id", "keyless_child"."text""#
  static let upsertUpdatesOnConflict = true
}

extension KeylessChild: Equatable {}
