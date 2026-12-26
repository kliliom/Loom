import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What the Phase 2 suites share (`09-schema-and-migrations.md` §11, `10-database-and-configuration.md` §11).
@DatabaseActor
enum Support {
  // MARK: The running example and its history (`09` §5.3)

  /// Release 1: `User`, `File`, `UserFile`; no migration.
  static let release1Schema = Schema(tables: [User.self, File.self, UserFile.self])
  /// Release 3, the present shape.
  static let runningSchema = Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self]
  )

  /// The DDL of the first shipped version: the `initialSchema` of the replay helpers.
  static func release1DDL() throws -> String { try release1Schema.renderDDL() }

  static let createAttributes = Migration("001-create-attributes") { m in
    try await m.createTable("attributes") { t in
      t.column("id", .integer)
      t.column("user_file_id", .blob)
      t.column("key", .text)
      t.column("value", .text)
      t.primaryKey("id")
      t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"])
    }
  }
  static let lowercaseAttributeKeys = Migration("002-lowercase-attribute-keys") { m in
    try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)
  }

  /// The migrator of release 1: no migrations.
  static func release1Migrator() -> Migrator { Migrator(migrations: [], schema: release1Schema) }
  /// The migrator of release 3: the two worked migrations.
  static func runningMigrator() -> Migrator {
    Migrator(migrations: [createAttributes, lowercaseAttributeKeys], schema: runningSchema)
  }

  // MARK: Databases

  /// A file URL in a directory of its own under the temporary directory.
  nonisolated static func temporaryURL(_ name: String = "db.sqlite") -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("loom-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent(name)
  }

  /// Removes the directory `temporaryURL()` created for `url`.
  nonisolated static func removeDirectory(of url: URL) {
    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
  }

  /// A configuration with `migrator` and everything else at its default.
  nonisolated static func configuration(_ migrator: Migrator? = nil) -> DatabaseConfiguration {
    var configuration = DatabaseConfiguration()
    configuration.migrator = migrator
    return configuration
  }

  /// An in-memory database opened by Loom, migrated by `migrator` when one is given.
  static func memory(_ migrator: Migrator? = nil) async throws -> Database {
    try await Database.openInMemory(configuration: configuration(migrator))
  }

  // MARK: Reads

  /// The single value a statement returns, decoded as `V`.
  static func scalar<V: Bindable>(_ type: V.Type = V.self, _ sql: String, on db: Database) async throws -> V {
    let values = try await db.query(raw: sql) { stmt, index, _ in try V.column(of: stmt, at: &index) }
    return try #require(values.first)
  }

  /// The first column of every row, as text.
  static func strings(_ sql: String, on db: Database) async throws -> [String] {
    try await db.query(raw: sql) { stmt, index, _ in try String.column(of: stmt, at: &index) }
  }

  static func count(_ table: String, on db: Database) async throws -> Int {
    try await scalar(Int.self, "SELECT count(*) FROM \(quotedSQLIdentifier(table))", on: db)
  }

  /// `PRAGMA schema_version`: changes with every change of the schema.
  static func schemaVersion(_ db: Database) async throws -> Int {
    try await scalar(Int.self, "PRAGMA schema_version", on: db)
  }

  /// The names of the objects of one type in `sqlite_schema`, in the order they were created.
  static func names(ofType type: String, on db: Database) async throws -> [String] {
    try await strings(#"SELECT "name" FROM "sqlite_schema" WHERE "type" = '\#(type)' ORDER BY "rowid""#, on: db)
  }

  /// The stored text of one object, `nil` when it does not exist.
  static func storedSQL(_ name: String, on db: Database) async throws -> String? {
    try await db.query(
      raw: #"SELECT "sql" FROM "sqlite_schema" WHERE "name" = ? COLLATE NOCASE"#,
      binding: name
    ) { stmt, index, _ in try String?.column(of: stmt, at: &index) }.first.flatMap { $0 }
  }

  /// The names in the migration log in the order of `position`, the baseline row included.
  static func log(_ db: Database) async throws -> [String] {
    try await strings(#"SELECT "name" FROM "_loom_migrations" ORDER BY "position""#, on: db)
  }

  // MARK: Errors and warnings

  /// The error `body` throws, or `nil`.
  static func error(of body: () async throws -> Void) async -> (any Error)? {
    do {
      try await body()
      return nil
    } catch {
      return error
    }
  }

  /// Runs `body` and returns the warnings Loom logged in its task meanwhile (DEBUG builds).
  static func recordingWarnings<T: Sendable>(
    _ body: @DatabaseActor () async throws -> T
  ) async rethrows -> (T, [String]) {
    let box = WarningBox()
    let sink: @Sendable (String) -> Void = { box.append($0) }
    let result = try await LoomLog.$sink.withValue(sink) {
      try await body()
    }
    return (result, box.messages)
  }
}

/// Collects warnings from any isolation.
final class WarningBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String] = []

  func append(_ message: String) {
    lock.lock()
    defer { lock.unlock() }
    stored.append(message)
  }

  var messages: [String] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

extension LoomORMError {
  /// The `underlying` error of `.migrationFailed`, `nil` for every other case.
  var migrationFailure: (name: String, underlying: any Error)? {
    if case .migrationFailed(let name, let underlying) = self { return (name, underlying) }
    return nil
  }

  /// The differences of `.schemaMismatch`, `nil` for every other case.
  var schemaDifferences: [SchemaDifference]? {
    if case .schemaMismatch(let differences) = self { return differences }
    return nil
  }

  /// The message of `.unsupported`, `nil` for every other case.
  var unsupportedMessage: String? {
    if case .unsupported(let message) = self { return message }
    return nil
  }
}
