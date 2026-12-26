import Foundation
@_spi(Testing) import LoomCore
import SQLite3
import Testing

@testable import Loom

// MARK: - What the facade suites share

/// Helpers of the `10` §11 suites (`OpenSequenceTests`, `ReadWriteTests`, `EraseOnSchemaChangeTests`).
@DatabaseActor
enum MD {
  /// A table no model declares, for the cases that need "a write" and no schema.
  static let createSQL = #"CREATE TABLE "md_row" ("id" INTEGER PRIMARY KEY, "label" TEXT NOT NULL) STRICT"#
  static let insertSQL = #"INSERT INTO "md_row" ("label") VALUES (?)"#
  static let countSQL = #"SELECT count(*) FROM "md_row""#

  static func insert(_ label: String, on db: Database) async throws {
    try await db.exec(raw: insertSQL, binding: label)
  }

  static func rowCount(_ db: Database) async throws -> Int {
    try await Support.scalar(Int.self, countSQL, on: db)
  }

  /// The two double-quoted-string flags, DML first.
  static func doubleQuotedStrings(_ db: Database) async throws -> [Bool] {
    let flags = try await db.getDoubleQuotedStringLiterals()
    return [flags.dml, flags.ddl]
  }

  static func labels(_ db: Database) async throws -> [String] {
    try await Support.strings(#"SELECT "label" FROM "md_row" ORDER BY "id""#, on: db)
  }

  /// An in-memory database opened by Loom, with the empty table `md_row`.
  static func memoryWithRows() async throws -> Database {
    let db = try await Database.openInMemory(configuration: DatabaseConfiguration())
    try await db.exec(raw: createSQL)
    return db
  }

  /// Creates a database file through LoomCore alone: the table `md_row` with `rows` rows, in `journalMode`,
  /// closed again. Loom did not create it: with a migrator it is an unmanaged database (`09` §6.2).
  static func makeFile(at url: URL, journalMode: Database.JournalMode, rows: Int = 1) async throws {
    let db = try Database.open(url: url)
    defer { db.close() }
    #expect(try await db.setJournalMode(journalMode) == journalMode)
    try await db.exec(raw: createSQL)
    for number in 0..<rows {
      try await insert("row \(number)", on: db)
    }
  }

  /// Creates the running example in a file through Loom, with one `user` row, closed again.
  static func makeManagedFile(
    at url: URL,
    journalMode: Database.JournalMode,
    migrator: Migrator = Support.runningMigrator()
  ) async throws {
    var creating = configuration(journalMode: journalMode, migrator: migrator)
    creating.synchronous = journalMode == .wal ? .normal : .full
    let db = try await Database.open(url: url, configuration: creating)
    try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    db.close()
  }

  nonisolated static func configuration(
    journalMode: Database.JournalMode = .wal,
    busyTimeout: Duration = .seconds(5),
    migrator: Migrator? = nil,
    readOnly: Bool = false
  ) -> DatabaseConfiguration {
    var configuration = DatabaseConfiguration()
    configuration.journalMode = journalMode
    configuration.busyTimeout = busyTimeout
    configuration.migrator = migrator
    configuration.readOnly = readOnly
    return configuration
  }

  // MARK: Files

  nonisolated static func bytes(_ url: URL) throws -> Data {
    try Data(contentsOf: url, options: .uncached)
  }

  /// The `-wal`, `-shm` or `-journal` sibling of a database file.
  nonisolated static func sibling(_ url: URL, _ suffix: String) -> URL {
    URL(fileURLWithPath: url.path(percentEncoded: false) + suffix)
  }

  nonisolated static func exists(_ url: URL, _ suffix: String = "") -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false) + suffix)
  }

  nonisolated static func setPermissions(_ mode: Int, of url: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path(percentEncoded: false))
  }

  /// Bytes 18 and 19 of a database file: the write and read format versions, `01 01` for a rollback journal
  /// and `02 02` for WAL.
  nonisolated static func formatVersions(_ url: URL) throws -> [UInt8] {
    // An empty file has no header yet.
    Array(try bytes(url).dropFirst(18).prefix(2))
  }

  /// The big-endian 32-bit number at `offset` of a database header.
  nonisolated static func headerNumber(_ data: Data, at offset: Int) -> UInt32 {
    data[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
  }

  // MARK: Errors

  /// The `LoomError` `body` throws; records an issue for any other outcome.
  static func loomError(
    _ body: () async throws -> Void,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async -> LoomError? {
    let error = await Support.error(of: body)
    guard let loomError = error as? LoomError else {
      Issue.record("expected a LoomError, got \(String(describing: error))", sourceLocation: sourceLocation)
      return nil
    }
    return loomError
  }

  /// The `LoomORMError` `body` throws; records an issue for any other outcome.
  static func ormError(
    _ body: () async throws -> Void,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async -> LoomORMError? {
    let error = await Support.error(of: body)
    guard let ormError = error as? LoomORMError else {
      Issue.record("expected a LoomORMError, got \(String(describing: error))", sourceLocation: sourceLocation)
      return nil
    }
    return ormError
  }

  /// Opens and closes at once: for the cases that are about `open` failing or not.
  static func openAndClose(_ url: URL, _ configuration: DatabaseConfiguration) async throws {
    try await Database.open(url: url, configuration: configuration).close()
  }
}

struct MDFailure: Error {}

/// A signal one task fires and another waits for.
final class MDSignal: Sendable {
  private let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(of: Void.self)
  }

  func fire() {
    continuation.yield()
    continuation.finish()
  }

  /// Returns when the signal has fired, also when that happened before the call.
  func wait() async {
    for await _ in stream { break }
  }
}

/// The order in which things happened, written from any isolation.
final class MDEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String] = []

  func append(_ event: String) {
    lock.lock()
    defer { lock.unlock() }
    stored.append(event)
  }

  var all: [String] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

/// Holds a `Database` for a closure that outlives the code that made it.
final class MDDatabaseBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Database?

  var database: Database? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      stored = newValue
    }
  }
}

/// A connection driven through SQLite's C API from outside `DatabaseActor`.
///
/// A second LoomCore connection cannot give a lock up while the connection under test waits for it inside
/// SQLite: the busy handler sleeps on `DatabaseActor` (`10` §6.7 rule 5), and every LoomCore call needs that actor.
/// This one stands for the other process of `10` §6.1 step 2.2: it ends its transaction from a queue of its own.
final class MDOutsideConnection: @unchecked Sendable {
  private let handle: OpaquePointer

  init(_ url: URL) throws {
    var pointer: OpaquePointer?
    guard sqlite3_open(url.path(percentEncoded: false), &pointer) == SQLITE_OK, let pointer else {
      sqlite3_close(pointer)
      throw MDFailure()
    }
    handle = pointer
  }

  func exec(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw MDFailure() }
  }

  /// Runs `sql` after `delay`, whatever `DatabaseActor` is doing then.
  func exec(_ sql: String, after delay: DispatchTimeInterval) {
    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
      sqlite3_exec(handle, sql, nil, nil, nil)
    }
  }

  func close() {
    sqlite3_close_v2(handle)
  }
}

// MARK: - The settings of an opened database

/// The open sequence (`10-database-and-configuration.md` §6.1, §6.2; §11 `OpenSequenceTests`). The cases about
/// other connections are in `OpenSequenceTests+Locks.swift`, those about files `open` refuses or must not change
/// in `OpenSequenceTests+Files.swift`.
@DatabaseActor
@Suite struct OpenSequenceTests {
  /// `10` Requirements 1, 2 and 15; §7.
  @Test func fileOpenWithDefaultsReadsBack() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await Database.open(url: url, configuration: DatabaseConfiguration())
    defer { db.close() }
    #expect(try await db.getJournalMode() == .wal)
    #expect(try await db.getSynchronous() == .normal)
    #expect(try await db.getForeignKeys() == true)
    #expect(try await db.getBusyTimeout() == 5000)
    #expect(try await db.getLegacyAlterTable() == false)
    #expect(try await MD.doubleQuotedStrings(db) == [false, false])
    #expect(try db.isReadOnly == false)
  }

  /// `10` Requirement 15: also in memory and read-only.
  @Test func legacyAlterTableAndDoubleQuotedStringsAreOffForEveryConnection() async throws {
    let memory = try await Database.openInMemory(configuration: DatabaseConfiguration())
    defer { memory.close() }
    #expect(try await memory.getLegacyAlterTable() == false)
    #expect(try await MD.doubleQuotedStrings(memory) == [false, false])

    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let readOnly = try await Database.open(url: url, configuration: MD.configuration(readOnly: true))
    defer { readOnly.close() }
    #expect(try readOnly.isReadOnly)
    #expect(try await readOnly.getLegacyAlterTable() == false)
    #expect(try await MD.doubleQuotedStrings(readOnly) == [false, false])
    #expect(try await readOnly.getForeignKeys() == true)
    #expect(try await readOnly.getBusyTimeout() == 5000)

    // What the settings guard against: a connection LoomCore opened has the build's defaults, which are on in
    // Apple's SQLite. (No expectation when a build has them off.)
    let plain = try Database.openInMemory()
    defer { plain.close() }
    let defaults = try await plain.getDoubleQuotedStringLiterals()
    if defaults.dml {
      #expect(defaults.ddl)
    }
  }

  @Test func customValuesAreApplied() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = DatabaseConfiguration()
    configuration.journalMode = .delete
    configuration.synchronous = .full
    configuration.foreignKeys = false
    configuration.busyTimeout = .microseconds(1500)
    configuration.statementCacheCapacity = 2
    let db = try await Database.open(url: url, configuration: configuration)
    #expect(try await db.getJournalMode() == .delete)
    #expect(try await db.getSynchronous() == .full)
    #expect(try await db.getForeignKeys() == false)
    // Rounded up to whole milliseconds (§6.1 step 2.1).
    #expect(try await db.getBusyTimeout() == 2)
    // Not configurable: off whatever else is set.
    #expect(try await db.getLegacyAlterTable() == false)
    #expect(try await MD.doubleQuotedStrings(db) == [false, false])

    // The capacity reached LoomCore: three cached statements in a cache of two evict one.
    db.resetStatementStatistics()
    try await db.cached {
      for number in 1...3 {
        _ = try await db.query(raw: "SELECT \(number)") { stmt, index, _ in try Int.column(of: stmt, at: &index) }
      }
    }
    #expect(db.statementStatistics.cacheEvictions == 1)
    // A database file has a header from its first write on.
    try await db.exec(raw: MD.createSQL)
    db.close()

    // The journal mode is stored in the file; `DELETE` and `FULL` round-trip through a second open.
    #expect(try MD.formatVersions(url) == [1, 1])
    let again = try await Database.open(url: url, configuration: configuration)
    defer { again.close() }
    #expect(try await again.getJournalMode() == .delete)
    #expect(try await again.getSynchronous() == .full)
    #expect(!MD.exists(url, "-wal"))
  }

  /// `10` §6.2.
  @Test func inMemoryOpenReportsMemoryAndAppliesTheRest() async throws {
    var configuration = DatabaseConfiguration()
    // Ignored: `PRAGMA journal_mode` is not issued for an in-memory database.
    configuration.journalMode = .delete
    configuration.synchronous = .full
    configuration.foreignKeys = false
    configuration.busyTimeout = .milliseconds(1500)
    // Accepted and ignored (§6.1).
    configuration.readOnly = true
    let db = try await Database.openInMemory(configuration: configuration)
    defer { db.close() }
    #expect(try await db.getJournalMode() == .memory)
    #expect(try await db.getSynchronous() == .full)
    #expect(try await db.getForeignKeys() == false)
    #expect(try await db.getBusyTimeout() == 1500)
    #expect(try await db.getLegacyAlterTable() == false)
    #expect(try await MD.doubleQuotedStrings(db) == [false, false])
    #expect(try db.isReadOnly == false)
    try await db.exec(raw: MD.createSQL)
    try await MD.insert("a", on: db)

    let defaults = try await Database.openInMemory(configuration: DatabaseConfiguration())
    defer { defaults.close() }
    #expect(try await defaults.getJournalMode() == .memory)
    #expect(try await defaults.getSynchronous() == .normal)
    #expect(try await defaults.getForeignKeys() == true)
    #expect(try await defaults.getBusyTimeout() == 5000)
    // Each call is a database of its own.
    #expect(try await Support.names(ofType: "table", on: defaults).isEmpty)
  }

  // MARK: Double-quoted strings and legacy_alter_table

  /// `10` §6.1 step 2.6, §8: a quoted name that matches no column is an error, never text. Through LoomCore's
  /// `query` until `db.fetch(_:as:)` exists (Phase 4 of `13`).
  @Test func aMisspeltQuotedNameIsAnError() async throws {
    let statement = #"SELECT "nope" FROM "user""#
    let read: @DatabaseActor (Database) async throws -> [String] = { db in
      try await db.query(raw: statement) { stmt, index, _ in try String.column(of: stmt, at: &index) }
    }

    let db = try await Support.memory(Support.runningMigrator())
    defer { db.close() }
    try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    let error = await MD.loomError { _ = try await read(db) }
    #expect(error?.sqlite == .error)
    // The words after these three differ between SQLite versions (`09` §6.11 rule 41).
    #expect(error?.message.hasPrefix("no such column") == true)

    // The default the setting guards against. Skipped when the SQLite build has it off.
    let plain = try Database.openInMemory()
    defer { plain.close() }
    guard try await plain.getDoubleQuotedStringLiterals().dml else { return }
    try await plain.exec(raw: try User.schema.createTableSQL())
    try await plain.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    #expect(try await read(plain) == ["nope"])
  }

  /// `10` §6.1 step 2.6: changing the flag expires every prepared statement, a cached one included, so none keeps
  /// the lenient reading.
  @Test func aFlagChangeReachesPreparedStatements() async throws {
    let statement = #"SELECT "nope" FROM "user""#
    let db = try Database.openInMemory()
    defer { db.close() }
    guard try await db.getDoubleQuotedStringLiterals().dml else { return }
    try await db.exec(raw: try User.schema.createTableSQL())
    try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    let read: @DatabaseActor () async throws -> [String] = {
      try await db.cached {
        try await db.query(raw: statement) { stmt, index, _ in try String.column(of: stmt, at: &index) }
      }
    }

    db.resetStatementStatistics()
    #expect(try await read() == ["nope"])
    #expect(try await read() == ["nope"])
    // The second execution came from the cache: it is that prepared statement the flag has to reach.
    #expect(db.statementStatistics.cacheHits == 1)

    try await db.setDoubleQuotedStringLiterals(dml: false, ddl: false)
    let error = await MD.loomError { _ = try await read() }
    #expect(error?.message.hasPrefix("no such column") == true)
  }

  /// `10` §6.1 step 2.5, Requirement 15: with `legacy_alter_table` off a rename rewrites the foreign keys of the
  /// children. Foreign keys are off by hand so that the rewrite is the setting's doing and not that of
  /// `foreign_keys`, which makes SQLite rewrite them whatever the legacy flag says.
  @Test func renamingATableRewritesTheReferencesOfItsChildren() async throws {
    let db = try await Support.memory(Support.runningMigrator())
    defer { db.close() }
    try await db.setForeignKeys(false)
    #expect(try await Support.storedSQL("user_file", on: db)?.contains(#"REFERENCES "user""#) == true)
    try await db.exec(raw: #"ALTER TABLE "user" RENAME TO "account""#)
    let stored = try #require(try await Support.storedSQL("user_file", on: db))
    #expect(stored.contains(#"REFERENCES "account""#))
    #expect(!stored.contains(#"REFERENCES "user""#))
    #expect(try await db.foreignKeyList("user_file").map(\.table).sorted() == ["account", "file"])

    // The behaviour the setting guards against, where the build has it (Apple's does).
    let plain = try Database.openInMemory()
    defer { plain.close() }
    guard try await plain.getLegacyAlterTable() else { return }
    try await plain.execScript(try Support.release1DDL())
    try await plain.exec(raw: #"ALTER TABLE "user" RENAME TO "account""#)
    #expect(try await Support.storedSQL("user_file", on: plain)?.contains(#"REFERENCES "user""#) == true)
  }

  // MARK: The migrator step

  /// `10` §6.1 step 4.
  @Test func theMigratorRan() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let migrator = Support.runningMigrator()
    let db = try await Database.open(url: url, configuration: Support.configuration(migrator))
    defer { db.close() }
    #expect(try await Support.names(ofType: "table", on: db).contains("_loom_migrations"))
    #expect(try await Support.log(db) == ["_loom_baseline"] + migrator.migrations.map(\.name))
    #expect(try await db.getUserVersion() == Int32(migrator.migrations.count))
    #expect(try await migrator.validateSchema(db).isEmpty)
    #expect(try await migrator.hasCompletedMigrations(db))
    // The run restored what it changed (`09` §6.11).
    #expect(try await db.getForeignKeys() == true)
    #expect(try await db.getLegacyAlterTable() == false)
  }

  /// `10` §6.1: a failure at any step closes the connection before the error leaves `open`.
  @Test func aMigratorFailureClosesTheConnection() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let box = MDDatabaseBox()
    var migrator = Migrator(
      migrations: [Migration("001-fails") { _ in throw MDFailure() }],
      schema: Support.release1Schema
    )
    // The seam hands the suite the connection `open` never returns.
    migrator.hooks.afterClassification = { db in box.database = db }
    try await MD.makeManagedFile(at: url, journalMode: .wal, migrator: Support.release1Migrator())

    let error = await MD.ormError {
      try await MD.openAndClose(url, Support.configuration(migrator))
    }
    #expect(error?.migrationFailure?.name == "001-fails")
    #expect(error?.migrationFailure?.underlying is MDFailure)

    let captured = try #require(box.database)
    let later = await MD.loomError { try await captured.exec(raw: "SELECT 1") }
    #expect(later?.core == .databaseClosed)
    // Closed, and its services with it (§6.8 rule 4).
    #expect(captured.configuration == nil)
  }

  /// `10` §3: the stored configuration; `nil` without Loom, and reading it registers nothing.
  @Test func configurationIsTheValuePassed() async throws {
    var configuration = DatabaseConfiguration()
    configuration.synchronous = .full
    configuration.foreignKeys = false
    configuration.busyTimeout = .milliseconds(1234)
    configuration.statementCacheCapacity = 17
    configuration.migrator = Support.release1Migrator()
    configuration.pollExternalChanges = .seconds(3)
    let db = try await Database.openInMemory(configuration: configuration)
    let stored = try #require(db.configuration)
    #expect(stored.journalMode == .wal)
    #expect(stored.synchronous == .full)
    #expect(stored.foreignKeys == false)
    #expect(stored.busyTimeout == .milliseconds(1234))
    #expect(stored.statementCacheCapacity == 17)
    #expect(stored.migrator?.migrations.isEmpty == true)
    #expect(stored.migrator?.schema.tables.count == 3)
    #expect(stored.pollExternalChanges == .seconds(3))
    #expect(stored.readOnly == false)
    // Registering the service installed no hook (§3).
    #expect(db.isChangeTrackingInstalled == false)
    db.close()
    #expect(db.configuration == nil)

    let plain = try Database.openInMemory()
    defer { plain.close() }
    #expect(plain.configuration == nil)
    #expect(plain.service(ConfigurationService.self) == nil)
  }

  /// `10` Requirement 2: `open` installs no hook and no authorizer. (Raw writes stand in for the CRUD half of the
  /// clause, which is `DatabaseWriteTests.noChangeTrackingAfterOpenAMigrationAndCRUDCalls`.)
  @Test func noChangeTrackingAfterOpenAndAMigration() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let fresh = try await Database.open(url: url, configuration: Support.configuration(Support.release1Migrator()))
    #expect(fresh.isChangeTrackingInstalled == false)
    fresh.close()

    // An open that applies two migrations.
    let db = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    defer { db.close() }
    #expect(try await Support.log(db).count == 3)
    #expect(db.isChangeTrackingInstalled == false)
    try await db.write { db in
      try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    }
    _ = try await db.read { db in try await Support.count("user", on: db) }
    #expect(db.isChangeTrackingInstalled == false)
  }

  // MARK: Journal-mode mismatch, extended codes, overloads

  /// `10` §6.1 step 2.2, through the internal seam: no portable fixture makes SQLite refuse WAL on a local file.
  /// The seam is the comparison; that the connection is closed afterwards is the one `catch` every failure of
  /// `open` goes through (`aMigratorFailureClosesTheConnection`).
  @Test func journalModeMismatchIsUnsupported() async throws {
    let error = await MD.ormError { try Database.checkJournalMode(requested: .wal, applied: .delete) }
    #expect(error?.unsupportedMessage == "journal_mode WAL unavailable; SQLite applied DELETE")
    let other = await MD.ormError { try Database.checkJournalMode(requested: .delete, applied: .memory) }
    #expect(other?.unsupportedMessage == "journal_mode DELETE unavailable; SQLite applied MEMORY")
    for mode in Database.JournalMode.allCases {
      try Database.checkJournalMode(requested: mode, applied: mode)
    }
  }

  /// `10` Requirement 13: the extended code is read per failure; the connection flag is never set, so
  /// `LoomError.sqlite` stays the primary code.
  @Test func extendedCodesWithoutTheConnectionFlag() async throws {
    let db = try await Database.openInMemory(configuration: DatabaseConfiguration())
    defer { db.close() }
    try await db.exec(raw: #"CREATE TABLE "md_unique" ("code" TEXT NOT NULL UNIQUE) STRICT"#)
    try await db.exec(raw: #"INSERT INTO "md_unique" ("code") VALUES ('a')"#)
    let error = await MD.loomError { try await db.exec(raw: #"INSERT INTO "md_unique" ("code") VALUES ('a')"#) }
    #expect(error?.sqlite == .constraint)
    #expect(error?.sqliteExtended == .constraintUnique)
    // With the flag set, `sqlite3_errcode` would answer 2067 and `sqlite` would not be `.constraint`.
    let code = try await db.directAccess { sqlite3_errcode($0) }
    #expect(code == SQLITE_CONSTRAINT)
  }

  /// `10` Requirement 12: without `configuration:` a call is LoomCore's factory, whoever calls. (The DEBUG warning
  /// at the first ORM statement on such a database: `DatabaseWriteTests.theFirstORMStatementOnALoomCoreDatabaseWarnsOnce`.)
  @Test func withoutAConfigurationTheFactoriesAreLoomCores() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }

    let fromAsync = try await mdOpenWithoutConfigurationFromAnAsyncCaller(url: url)
    let fromSync = try mdOpenWithoutConfigurationFromASynchronousCaller(url: url)
    for db in fromAsync + fromSync {
      #expect(db.configuration == nil)
      #expect(try await db.getForeignKeys() == false)
      #expect(try await db.getBusyTimeout() == 0)
      db.close()
    }
    // Not WAL: nothing configured the file.
    #expect(try MD.formatVersions(url) == [1, 1])
  }
}

/// An `async` caller on no actor. The calls resolve to LoomCore's synchronous factories; the `await` is the hop
/// to `DatabaseActor`.
nonisolated private func mdOpenWithoutConfigurationFromAnAsyncCaller(url: URL) async throws -> [Database] {
  let memory = try await Database.openInMemory()
  let file = try await Database.open(url: url)
  try await file.exec(raw: MD.createSQL)
  return [memory, file]
}

/// A synchronous caller: only LoomCore's factories can be called here at all.
@DatabaseActor
private func mdOpenWithoutConfigurationFromASynchronousCaller(url: URL) throws -> [Database] {
  [try Database.openInMemory(), try Database.open(url: url)]
}
