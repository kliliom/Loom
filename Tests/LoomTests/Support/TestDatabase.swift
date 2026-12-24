import Foundation
import Loom
@_spi(Testing) import LoomCore
import Testing

/// What the Phase 1 suites share (`13-roadmap.md` Phase 1; `05-relationships.md` §11): a LoomCore
/// in-memory database whose tables come from `createTableSQL()` and `createIndexSQL()`, rows
/// written with the generated `insertSQL` and binders, and by-key statements executed directly.
/// Nothing here uses the migrator, the write methods or `Query`, which later phases deliver.
@DatabaseActor
enum TestDatabase {
  /// The running example in dependency order.
  static let runningTables: [any TableRecord.Type] = [User.self, File.self, UserFile.self, Attributes.self]

  /// An in-memory database with `tables` created in the order given, parents first.
  static func open(_ tables: [any TableRecord.Type] = [], foreignKeys: Bool = true) async throws -> Database {
    let db = try Database.openInMemory()
    try await db.setForeignKeys(foreignKeys)
    try await create(tables, on: db)
    return db
  }

  static func create(_ tables: [any TableRecord.Type], on db: Database) async throws {
    for table in tables {
      let schema = table.schema
      try await db.exec(raw: try schema.createTableSQL())
      for index in schema.createIndexSQL() {
        try await db.exec(raw: index)
      }
    }
  }

  static func createView(_ view: any ViewRecord.Type, on db: Database) async throws {
    guard case .sql(let select) = view.definition else { return }
    try await db.exec(raw: "CREATE VIEW \(quotedSQLIdentifier(view.tableName)) AS \(select)")
  }

  // MARK: Generated statements

  /// Runs `sql`, which returns rows of `T`, with `binder`.
  static func rows<T: Record>(
    _ sql: String,
    as type: T.Type = T.self,
    binder: @escaping Database.ManagedBinder = { _, _ in },
    on db: Database
  ) async throws -> [T] {
    try await db.query(raw: sql, binder: binder) { stmt, index, _ in
      try T.read(from: stmt, startingAt: &index)
    }
  }

  @discardableResult
  static func insert<D: DraftProtocol>(_ draft: D, on db: Database) async throws -> D.OwningRecord {
    let inserted: [D.OwningRecord] = try await rows(
      D.OwningRecord.insertSQL,
      binder: D.OwningRecord.insertBinder(draft),
      on: db
    )
    return try #require(inserted.first)
  }

  @discardableResult
  static func insert<T: TableRecord>(row: T, on db: Database) async throws -> T {
    let inserted: [T] = try await rows(T.insertSQL, binder: T.insertBinder(row), on: db)
    return try #require(inserted.first)
  }

  static func insertIfAbsent<D: DraftProtocol>(_ draft: D, on db: Database) async throws -> D.OwningRecord? {
    let inserted: [D.OwningRecord] = try await rows(
      D.OwningRecord.insertIfAbsentSQL,
      binder: D.OwningRecord.insertBinder(draft),
      on: db
    )
    return inserted.first
  }

  static func find<T: Identified>(_ type: T.Type, id: T.ID, on db: Database) async throws -> T? {
    try await rows(T.selectByIDSQL, binder: { stmt, index in try id.bind(to: stmt, at: &index) }, on: db).first
  }

  static func exists<T: Identified>(_ type: T.Type, id: T.ID, on db: Database) async throws -> Bool {
    let found = try await db.query(
      raw: T.existsByIDSQL,
      binder: { stmt, index in try id.bind(to: stmt, at: &index) },
      stepper: { stmt, index, _ in try Int.column(of: stmt, at: &index) }
    )
    return !found.isEmpty
  }

  static func update<T: IdentifiedTableRecord>(_ row: T, on db: Database) async throws -> T? {
    try await rows(T.updateSQL, binder: T.updateBinder(row), on: db).first
  }

  static func upsert<T: IdentifiedTableRecord>(_ row: T, on db: Database) async throws -> T? {
    try await rows(T.upsertSQL, binder: T.insertBinder(row), on: db).first
  }

  /// `true` when a row was deleted.
  static func delete<T: IdentifiedTableRecord>(_ type: T.Type, id: T.ID, on db: Database) async throws -> Bool {
    let deleted = try await db.query(
      raw: T.deleteByIDSQL,
      binder: { stmt, index in try id.bind(to: stmt, at: &index) },
      stepper: { stmt, index, _ in try Int.column(of: stmt, at: &index) }
    )
    return !deleted.isEmpty
  }

  /// The suite helper of `05-relationships.md` §11: `SELECT <selectList> FROM "<t>" [WHERE <sql>]
  /// ORDER BY <order>` followed by `T.loadRelationships(into:on:)`.
  static func loadAll<T: Record>(
    _ type: T.Type,
    where predicate: String? = nil,
    orderBy order: String = "rowid",
    loadingRelationships: Bool = true,
    on db: Database
  ) async throws -> [T] {
    var sql = "SELECT \(T.selectList) FROM \(quotedSQLIdentifier(T.tableName))"
    if let predicate {
      sql += " WHERE \(predicate)"
    }
    sql += " ORDER BY \(order)"
    var result: [T] = try await rows(sql, on: db)
    if loadingRelationships {
      try await T.loadRelationships(into: &result, on: db)
    }
    return result
  }

  // MARK: Raw reads

  /// The single value a statement returns, decoded as `V`.
  static func scalar<V: Bindable>(_ type: V.Type = V.self, _ sql: String, on db: Database) async throws -> V {
    let values = try await db.query(raw: sql) { stmt, index, _ in try V.column(of: stmt, at: &index) }
    return try #require(values.first)
  }

  static func strings(_ sql: String, on db: Database) async throws -> [String] {
    try await db.query(raw: sql) { stmt, index, _ in try String.column(of: stmt, at: &index) }
  }

  /// The error `body` throws, or `nil`.
  static func error(of body: () async throws -> Void) async -> (any Error)? {
    do {
      try await body()
      return nil
    } catch {
      return error
    }
  }
}

// MARK: - Running example rows

@DatabaseActor
struct RunningRows {
  var users: [User] = []
  var files: [File] = []
  var userFiles: [UserFile] = []
  var attributes: [Attributes] = []

  /// Two users, two files, three user files of the first user over the two files, and
  /// attributes on the first and the third user file, inserted out of key order.
  static func insert(on db: Database) async throws -> RunningRows {
    var rows = RunningRows()
    rows.users.append(try await TestDatabase.insert(User.Draft(name: "ada"), on: db))
    rows.users.append(try await TestDatabase.insert(User.Draft(name: "bob"), on: db))
    rows.files.append(try await TestDatabase.insert(File.Draft(path: "/a"), on: db))
    rows.files.append(try await TestDatabase.insert(File.Draft(path: "/b"), on: db))
    let owner = rows.users[0].id
    for (file, size) in [(0, 10), (1, 20), (0, 30)] {
      rows.userFiles.append(
        try await TestDatabase.insert(
          UserFile.Draft(userID: owner, fileID: rows.files[file].id, size: size, count: 2),
          on: db
        )
      )
    }
    for (userFile, id, key) in [(0, 3, "c"), (2, 2, "b"), (0, 1, "a")] {
      rows.attributes.append(
        try await TestDatabase.insert(
          Attributes.Draft(
            id: Attributes.ID(id),
            userFileID: rows.userFiles[userFile].id,
            key: key,
            value: "v\(id)"
          ),
          on: db
        )
      )
    }
    return rows
  }
}
