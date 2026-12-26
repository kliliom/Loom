import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `09-schema-and-migrations.md` §11, `MigratorTests`: the fresh install, `seed`, the replay, a failing migration,
/// the log against the list and the unmanaged database. The settings of a run, cancellation, the restore and the
/// statement cache are in `MigratorTests+Settings.swift`; the checks and guards of a step in
/// `MigratorTests+Guards.swift`. The view cases and the two-connection cases have suites of their own.
@DatabaseActor
@Suite struct MigratorTests {
  // MARK: Fresh install (§6.3 rule 15)

  @Test func freshInstallCreatesTheSchemaAndRecordsEveryMigration() async throws {
    let counter = MACounter()
    let migrator = Migrator(
      migrations: [
        MAFixture.extraTable("001-a", "ma_one", counting: counter),
        MAFixture.extraTable("002-b", "ma_two", counting: counter),
        MAFixture.extraTable("003-c", "ma_three", counting: counter),
      ],
      schema: Support.runningSchema
    )
    let db = try await Support.memory()
    try await migrator.migrate(db)

    // The baseline row at position -1 and one row per migration with `position` = index.
    let rows = try await db.query(
      raw: #"SELECT "name", "position", "applied_at" FROM "_loom_migrations" ORDER BY "position""#
    ) { stmt, index, _ in
      (
        name: try String.column(of: stmt, at: &index),
        position: try Int.column(of: stmt, at: &index),
        appliedAt: try Double.column(of: stmt, at: &index)
      )
    }
    #expect(rows.map(\.name) == ["_loom_baseline", "001-a", "002-b", "003-c"])
    #expect(rows.map(\.position) == [-1, 0, 1, 2])
    #expect(rows.allSatisfy { abs($0.appliedAt - Date().timeIntervalSince1970) < 600 })
    #expect(try await db.getUserVersion() == 3)

    // The log, then the tables in dependency order with their indexes, then the views (§6.1 rule 8).
    #expect(
      try await Support.names(ofType: "table", on: db)
        == ["_loom_migrations", "user", "file", "user_file", "attributes"]
    )
    #expect(
      try await Support.names(ofType: "index", on: db).filter { !$0.hasPrefix("sqlite_autoindex") }
        == ["idx_user_file_user_id", "idx_user_file_file_id", "idx_attributes_user_file_id"]
    )
    #expect(try await Support.names(ofType: "view", on: db) == ["v_custom_data"])
    #expect(
      try await Support.storedSQL("v_custom_data", on: db)
        == #"CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes""#
    )

    // No migration body ran: what the bodies create is not there (§6.9 rule 35).
    #expect(counter.value == 0)
    #expect(try await Support.storedSQL("ma_one", on: db) == nil)
    #expect(try await migrator.hasCompletedMigrations(db))
  }

  @Test func freshInstallWithoutMigrationsWritesTheBaselineRow() async throws {
    let db = try await Support.memory()
    try await Support.release1Migrator().migrate(db)
    #expect(try await Support.log(db) == ["_loom_baseline"])
    #expect(try await db.getUserVersion() == 0)
    #expect(try await Support.names(ofType: "table", on: db) == ["_loom_migrations", "user", "file", "user_file"])
  }

  @Test func freshInstallIsOneExclusiveTransaction() async throws {
    let db = try await Support.memory()
    let migrator = Support.runningMigrator()
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    let begin = try #require(statements.firstIndex(of: "BEGIN EXCLUSIVE TRANSACTION"))
    let commit = try #require(statements[begin...].firstIndex(of: "COMMIT TRANSACTION"))
    let step = statements[begin...commit]
    // `user_version` is written inside the creating transaction, after the log rows (rule 20).
    #expect(step.filter { $0.hasPrefix(#"INSERT INTO "_loom_migrations""#) }.count == 3)
    #expect(step.last { $0.hasPrefix("PRAGMA") } == "PRAGMA user_version = 2")
    #expect(step.filter { $0.hasPrefix("CREATE TABLE") }.count == 5)
    #expect(!statements.contains("ROLLBACK TRANSACTION"))
    // A fresh install changes `foreign_keys` in neither direction (§6.11 rule 40).
    #expect(!statements.contains { $0.hasPrefix("PRAGMA foreign_keys =") })
    // The view step finds every view as rendered and writes nothing (rule 15).
    #expect(!statements[(commit + 1)...].contains { MAFixture.isWrite($0) })
  }

  /// The release 1 → release 2 case: without the baseline row the release 1 database would look unmanaged
  /// (§6.2 rule 11).
  @Test func databaseCreatedWithoutMigrationsAppliesTheFirstOne() async throws {
    let db = try await MAFixture.release1Database()
    #expect(try await Support.log(db) == ["_loom_baseline"])

    let release2 = Migrator(
      migrations: [Support.createAttributes],
      schema: Schema(tables: [User.self, File.self, UserFile.self, Attributes.self])
    )
    try await release2.migrate(db)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-create-attributes"])
    #expect(try await db.getUserVersion() == 1)
    #expect(try await Support.storedSQL("attributes", on: db) != nil)
    #expect(try await Support.storedSQL("idx_attributes_user_file_id", on: db) != nil)
    #expect(try await Support.count("user", on: db) == 1)
    #expect(try await release2.validateSchema(db).isEmpty)
  }

  // MARK: `seed` (§6.9)

  @Test func seedRunsOnFreshInstallsOnly() async throws {
    let counter = MACounter()
    var migrator = Support.runningMigrator()
    migrator.seed = { db in
      counter.value += 1
      try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('root')"#)
    }

    let fresh = try await Support.memory()
    try await migrator.migrate(fresh)
    #expect(counter.value == 1)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: fresh) == ["root"])
    // A second run finds the database managed: `seed` does not run again.
    try await migrator.migrate(fresh)
    #expect(counter.value == 1)
    #expect(try await Support.count("user", on: fresh) == 1)

    // A database that existed before is migrated, not seeded.
    let existing = try await MAFixture.release1Database()
    try await migrator.migrate(existing)
    #expect(counter.value == 1)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: existing) == ["ada"])
    try await MAFixture.expectVersionMatchesLog(existing)
  }

  /// `seed` runs against the current schema, with every table, index and view in place, and its calls join the
  /// creating transaction (§6.9 rule 38). The view is read with a raw statement here; the plan's "it can read a
  /// `ViewRecord`", with rows written through `db.insert`, is `SeedWriteTests.seedInsertsRowsAndReadsAViewRecord`.
  @Test func seedSeesTheCurrentSchemaInsideTheCreatingTransaction() async throws {
    let seen = MABox<[String]>([])
    let inTransaction = MABox(false)
    var migrator = Support.runningMigrator()
    migrator.seed = { db in
      inTransaction.value = db.isInTransaction
      try await db.execScript(MAFixture.release1Rows)
      try await db.exec(raw: MAFixture.attributeRow)
      seen.value = try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db)
      seen.value += try await Support.names(ofType: "index", on: db).filter { $0.hasPrefix("idx_") }
    }
    let db = try await Support.memory()
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(inTransaction.value)
    #expect(seen.value == ["Color", "idx_user_file_user_id", "idx_user_file_file_id", "idx_attributes_user_file_id"])

    // After the views, before the foreign-key check and the log rows (§5.2).
    let begin = try #require(statements.firstIndex(of: "BEGIN EXCLUSIVE TRANSACTION"))
    let view = try #require(statements.firstIndex { $0.hasPrefix("CREATE VIEW") })
    let seedRow = try #require(statements.firstIndex(of: MAFixture.attributeRow))
    let check = try #require(statements.firstIndex { $0.contains("foreign_key_check") })
    let baseline = try #require(statements.firstIndex { $0.hasPrefix(#"INSERT INTO "_loom_migrations""#) })
    let commit = try #require(statements[begin...].firstIndex(of: "COMMIT TRANSACTION"))
    let order = [begin, view, seedRow, check, baseline, commit]
    #expect(order == order.sorted())
    #expect(try await Support.count("attributes", on: db) == 1)
  }

  @Test func throwingSeedLeavesAFileWithoutAnyTable() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await Database.open(url: url, configuration: Support.configuration())
    defer { db.close() }
    var migrator = Support.runningMigrator()
    migrator.seed = { db in
      try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('root')"#)
      throw MAError()
    }
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Migrator.baselineName)
    #expect(failure.underlying as? MAError == MAError())
    // The creating transaction rolled back: no table, `_loom_migrations` included.
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db) == 0)
    #expect(try await db.getUserVersion() == 0)

    // The file is still fresh: the same migrator without the fault installs it.
    migrator.seed = nil
    try await migrator.migrate(db)
    #expect(try await Support.log(db).first == "_loom_baseline")
  }

  /// On a connection `open` returned, `foreign_keys` is on and the statement itself fails (§6.9 rule 38). The seed
  /// writes with LoomCore's `exec`, so the underlying error is SQLite's constraint failure as LoomCore reports it;
  /// `.foreignKeyViolation` is what `db.insert` maps that failure to (`SeedWriteTests`, the case of the same name).
  @Test func seedRowWithoutItsParentFailsOnAnEnforcingConnection() async throws {
    let db = try await Support.memory()
    #expect(try await db.getForeignKeys())
    var migrator = Support.runningMigrator()
    migrator.seed = { db in try await db.exec(raw: MAFixture.orphanAttribute(7)) }
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Migrator.baselineName)
    if let mapped = failure.underlying as? LoomORMError {
      guard case .foreignKeyViolation = mapped else {
        Issue.record("unexpected \(mapped)")
        return
      }
    } else {
      #expect((failure.underlying as? LoomError)?.sqlite == .constraint)
    }
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db) == 0)
    #expect(try await db.getForeignKeys())
  }

  /// On a LoomCore connection `foreign_keys` is off and only the check after `seed` finds the row.
  @Test func seedRowWithoutItsParentFailsTheCheckOnALoomCoreConnection() async throws {
    let db = try Database.openInMemory()
    #expect(try await db.getForeignKeys() == false)
    var migrator = Support.runningMigrator()
    migrator.seed = { db in try await db.exec(raw: MAFixture.orphanAttribute(7)) }
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Migrator.baselineName)
    #expect(
      failure.underlying as? LoomORMError
        == .foreignKeyViolation(message: "foreign key check failed: 1 row; (attributes, 7, user_file)")
    )
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db) == 0)
    #expect(try await db.getForeignKeys() == false)
  }

  /// Pins that the check is what refuses the row.
  @Test func seedRowWithoutItsParentCommitsWithoutTheCheck() async throws {
    let db = try Database.openInMemory()
    var migrator = Support.runningMigrator()
    migrator.foreignKeyCheck = false
    migrator.seed = { db in try await db.exec(raw: MAFixture.orphanAttribute(7)) }
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(!statements.contains { $0.contains("foreign_key_check") })
    #expect(try await Support.count("attributes", on: db) == 1)
    #expect(try await Support.log(db).count == 3)
  }

  // MARK: Replay (§6.3 rules 16 and 17)

  @Test func replayAppliesOnlyUnappliedMigrations() async throws {
    let counters = [MACounter(), MACounter(), MACounter()]
    let migrations = [
      MAFixture.extraTable("001-a", "ma_one", counting: counters[0]),
      MAFixture.extraTable("002-b", "ma_two", counting: counters[1]),
      MAFixture.extraTable("003-c", "ma_three", counting: counters[2]),
    ]
    let db = try await MAFixture.release1Database()
    try await Migrator(migrations: [migrations[0]], schema: Support.release1Schema).migrate(db)
    #expect(counters.map(\.value) == [1, 0, 0])
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a"])
    try await MAFixture.expectVersionMatchesLog(db)

    let migrator = Migrator(migrations: migrations, schema: Support.release1Schema)
    try await migrator.migrate(db)
    #expect(counters.map(\.value) == [1, 1, 1])
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a", "002-b", "003-c"])
    #expect(
      try await Support.strings(
        #"SELECT CAST("position" AS TEXT) FROM "_loom_migrations" ORDER BY "position""#,
        on: db
      ) == ["-1", "0", "1", "2"]
    )
    try await MAFixture.expectVersionMatchesLog(db)

    // Nothing is pending now: no body runs again.
    try await migrator.migrate(db)
    #expect(counters.map(\.value) == [1, 1, 1])
    #expect(try await Support.count("user", on: db) == 1)
  }

  @Test func replayOfThreeMigrationsIsThreeExclusiveTransactions() async throws {
    let db = try await MAFixture.release1Database()
    let migrator = MAFixture.threeTables()
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }

    let begins = statements.indices.filter { statements[$0].hasPrefix("BEGIN") }
    let exclusive = begins.filter { statements[$0] == "BEGIN EXCLUSIVE TRANSACTION" }
    #expect(exclusive.count == 3)
    for (number, start) in exclusive.enumerated() {
      // Up to the next statement that starts with `BEGIN`.
      let end = begins.first { $0 > start } ?? statements.endIndex
      let marks = statements[(start + 1)..<end].compactMap { statement -> String? in
        if statement.hasPrefix(#"INSERT INTO "_loom_migrations""#) { return "log" }
        if statement.hasPrefix("PRAGMA user_version") { return statement }
        if statement == "COMMIT TRANSACTION" { return "commit" }
        return nil
      }
      #expect(marks == ["log", "PRAGMA user_version = \(number + 1)", "commit"])
    }
    #expect(!statements.contains("ROLLBACK TRANSACTION"))
    // Every other transaction of the run is the deferred one of a `read {}`.
    #expect(begins.filter { !exclusive.contains($0) }.allSatisfy { statements[$0] == "BEGIN DEFERRED TRANSACTION" })

    // `foreign_keys` goes off once, before the first step, and back on once, when the run ends and not between
    // its steps (rule 17, rule 42).
    #expect(statements.filter { $0 == "PRAGMA foreign_keys = 0" }.count == 1)
    #expect(statements.filter { $0 == "PRAGMA foreign_keys = 1" }.count == 1)
    let off = try #require(statements.firstIndex(of: "PRAGMA foreign_keys = 0"))
    let on = try #require(statements.firstIndex(of: "PRAGMA foreign_keys = 1"))
    #expect(off < exclusive[0])
    #expect(on > (statements.lastIndex(of: "COMMIT TRANSACTION") ?? .max))
    #expect(!statements[on...].contains { $0.hasPrefix("SELECT") || $0.hasPrefix("BEGIN") })
    try await MAFixture.expectVersionMatchesLog(db)
  }

  // MARK: A failing migration (§6.3 rule 17, §6.14 rule 48)

  @Test func secondOfThreeMigrationsThrows() async throws {
    let third = MACounter()
    let migrator = Migrator(
      migrations: [
        MAFixture.extraTable("001-a", "ma_one"),
        Migration("002-b") { m in
          try await m.createTable("ma_two") { t in
            t.column("id", .integer)
            t.primaryKey("id")
          }
          try await m.execute(#"UPDATE "user" SET "name" = 'changed'"#)
          throw MAError()
        },
        MAFixture.extraTable("003-c", "ma_three", counting: third),
      ],
      schema: Support.release1Schema
    )
    let db = try await MAFixture.release1Database()
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "002-b")
    #expect(failure.underlying as? MAError == MAError())

    // Migration 1 stays applied: its log row and its schema change.
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a"])
    #expect(try await Support.storedSQL("ma_one", on: db) != nil)
    // Nothing of migration 2 remains, and migration 3 did not run.
    #expect(try await Support.storedSQL("ma_two", on: db) == nil)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    #expect(third.value == 0)
    #expect(try await Support.storedSQL("ma_three", on: db) == nil)
    #expect(try await db.getUserVersion() == 1)
    try await MAFixture.expectVersionMatchesLog(db)
    #expect(try await db.getForeignKeys())
    #expect(try await migrator.hasCompletedMigrations(db) == false)
  }

  // MARK: The log against the list (§6.3 rule 16, §6.7)

  /// Runs `migrator` on a database whose log holds "001-a", "002-b" and "003-c" and returns the error, after
  /// checking that the run changed neither the schema nor the log nor `user_version`.
  private func errorOnMigratedDatabase(names: [String]) async throws -> LoomORMError? {
    let db = try await MAFixture.release1Database()
    try await MAFixture.threeTables().migrate(db)
    let tables = ["001-a": "ma_one", "002-b": "ma_two", "003-c": "ma_three"]
    let migrator = Migrator(
      migrations: names.map { MAFixture.extraTable($0, tables[$0] ?? "ma_other") },
      schema: Support.release1Schema
    )
    let version = try await Support.schemaVersion(db)
    let (error, statements) = await MAFixture.recording(db) { await Support.error { try await migrator.migrate(db) } }
    #expect(try await Support.schemaVersion(db) == version)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a", "002-b", "003-c"])
    #expect(try await db.getUserVersion() == 3)
    #expect(!statements.contains { MAFixture.isWrite($0) })
    #expect(try await db.getForeignKeys())
    return error as? LoomORMError
  }

  @Test func listThatIsAProperPrefixOfTheLogIsUnknownMigrations() async throws {
    #expect(try await errorOnMigratedDatabase(names: ["001-a", "002-b"]) == .unknownMigrations(["003-c"]))
    #expect(try await errorOnMigratedDatabase(names: ["001-a"]) == .unknownMigrations(["002-b", "003-c"]))
    #expect(try await errorOnMigratedDatabase(names: []) == .unknownMigrations(["001-a", "002-b", "003-c"]))
  }

  @Test func renamedMigrationIsAHistoryMismatch() async throws {
    #expect(
      try await errorOnMigratedDatabase(names: ["001-a", "002-renamed", "003-c"])
        == .migrationHistoryMismatch(expected: "002-renamed", found: "002-b")
    )
    // Also when the list is shorter than the log: the difference comes before its end (§6.7 rule 33).
    #expect(
      try await errorOnMigratedDatabase(names: ["001-a", "002-renamed"])
        == .migrationHistoryMismatch(expected: "002-renamed", found: "002-b")
    )
  }

  @Test func swappedMigrationsAreAHistoryMismatchAtTheFirstPosition() async throws {
    #expect(
      try await errorOnMigratedDatabase(names: ["001-a", "003-c", "002-b"])
        == .migrationHistoryMismatch(expected: "003-c", found: "002-b")
    )
    #expect(
      try await errorOnMigratedDatabase(names: ["002-b", "001-a", "003-c", "004-d"])
        == .migrationHistoryMismatch(expected: "002-b", found: "001-a")
    )
  }

  /// Migration names are not SQL names: they are compared exactly (§6.18 rule 59).
  @Test func nameThatDiffersInLetterCaseIsAHistoryMismatch() async throws {
    #expect(
      try await errorOnMigratedDatabase(names: ["001-A", "002-b", "003-c"])
        == .migrationHistoryMismatch(expected: "001-A", found: "001-a")
    )
  }

  // MARK: Unmanaged database (§6.2 rule 10)

  /// `migrate` on a database that holds `ddl` and no log row throws `.unmanagedDatabase` and writes nothing.
  private func expectUnmanaged(_ ddl: [String], logTable: Bool = false) async throws {
    let db = try await Support.memory()
    for statement in ddl {
      try await db.exec(raw: statement)
    }
    let version = try await Support.schemaVersion(db)
    let migrator = Support.runningMigrator()
    let (error, statements) = await MAFixture.recording(db) { await Support.error { try await migrator.migrate(db) } }
    #expect(error as? LoomORMError == .unmanagedDatabase)
    #expect(try await Support.schemaVersion(db) == version)
    #expect(!statements.contains { MAFixture.isWrite($0) })
    let logTables = try await Support.scalar(
      Int.self,
      #"SELECT count(*) FROM "sqlite_schema" WHERE "name" = '_loom_migrations'"#,
      on: db
    )
    #expect(logTables == (logTable ? 1 : 0))
    if logTable {
      #expect(try await Support.log(db).isEmpty)
    }
    #expect(try await db.getUserVersion() == 0)
    #expect(try await migrator.hasCompletedMigrations(db) == false)
  }

  @Test func userTableWithoutALogIsUnmanaged() async throws {
    try await expectUnmanaged([#"CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#])
  }

  @Test func databaseThatHoldsOnlyAViewIsUnmanaged() async throws {
    try await expectUnmanaged([#"CREATE VIEW "v_only" AS SELECT 1 AS "one""#])
  }

  @Test func emptyLogTableNextToAUserTableIsUnmanaged() async throws {
    try await expectUnmanaged(
      [Migrator.createLogSQL, #"CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#],
      logTable: true
    )
  }

  /// The other side of the classification: an empty log table and nothing else is a fresh database.
  @Test func emptyLogTableAloneIsFresh() async throws {
    let db = try await Support.memory()
    try await db.exec(raw: Migrator.createLogSQL)
    try await Support.runningMigrator().migrate(db)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    try await MAFixture.expectVersionMatchesLog(db)
  }
}

// MARK: - What the `MigratorTests` files share

struct MAError: Error, Equatable {
  var tag = "boom"
}

/// A counter that migration bodies and seeds increment.
@DatabaseActor
final class MACounter {
  var value = 0
}

/// A value a body or a hook hands back to its test.
@DatabaseActor
final class MABox<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}

/// A flag set on the actor and read from a detached task, which is how a test cancels a task that holds the actor.
final class MAFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = false

  func set() {
    lock.lock()
    defer { lock.unlock() }
    stored = true
  }

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

@DatabaseActor
enum MAFixture {
  static let fileID = "x'000102030405060708090A0B0C0D0E0F'"
  static let userFileID = "x'101112131415161718191A1B1C1D1E1F'"

  /// One row in each table of release 1.
  static let release1Rows = """
    INSERT INTO "user" ("id", "name") VALUES (1, 'ada');
    INSERT INTO "file" ("id", "path") VALUES (\(fileID), '/a');
    INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (\(userFileID), 1, \(fileID), 3, 2);
    """
  /// A row of `attributes` whose parent is the `user_file` row of `release1Rows`.
  static let attributeRow =
    #"INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (1, \#(userFileID), 'Color', 'Red')"#

  /// A row of `attributes` without a parent row.
  static func orphanAttribute(_ id: Int) -> String {
    #"INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (\#(id), x'FF', 'k', 'v')"#
  }

  /// A migration that creates a table `Schema` does not list, which validation reports as a warning.
  static func extraTable(_ name: String, _ table: String, counting counter: MACounter? = nil) -> Migration {
    Migration(name) { m in
      counter?.value += 1
      try await m.createTable(table) { t in
        t.column("id", .integer)
        t.column("note", .text, nullable: true)
        t.primaryKey("id")
      }
    }
  }

  /// Three pending migrations for a release 1 database, with no view to replace.
  static func threeTables() -> Migrator {
    Migrator(
      migrations: [
        extraTable("001-a", "ma_one"), extraTable("002-b", "ma_two"), extraTable("003-c", "ma_three"),
      ],
      schema: Support.release1Schema
    )
  }

  /// An in-memory database as release 1 created it through `open`, with one row per table.
  static func release1Database() async throws -> Database {
    let db = try await Support.memory(Support.release1Migrator())
    try await db.execScript(release1Rows)
    return db
  }

  /// An in-memory database of the present release as `open` created it, with rows in every table.
  static func runningDatabase() async throws -> Database {
    let db = try await Support.memory(Support.runningMigrator())
    try await db.execScript(release1Rows)
    try await db.exec(raw: attributeRow)
    return db
  }

  /// A connection LoomCore opened, holding the present release with rows in every table. `legacy_alter_table` and
  /// the double-quoted-string flags are as the library has them, and `foreign_keys` is off.
  static func runningLoomCoreDatabase() async throws -> Database {
    let db = try Database.openInMemory()
    try await Support.runningMigrator().migrate(db)
    try await db.execScript(release1Rows)
    try await db.exec(raw: attributeRow)
    return db
  }

  /// The present release with one more migration.
  static func runningMigrator(adding migrations: Migration...) -> Migrator {
    var migrator = Support.runningMigrator()
    migrator.migrations += migrations
    return migrator
  }

  /// Runs `body` and returns the statements it stepped on `db`, each with its white space collapsed: LoomCore
  /// renders the value of a pragma with spaces around it (`PRAGMA user_version =  2 `).
  static func recording<T: Sendable>(
    _ db: Database,
    _ body: @DatabaseActor () async throws -> T
  ) async rethrows -> (T, [String]) {
    let (result, statements) = try await db.recordingExecutedSQL(body)
    return (result, statements.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") })
  }

  /// Whether a recorded statement writes to the file or changes a setting: everything but a `SELECT`, a pragma
  /// that only reads, and the transaction statements of a `read {}`.
  static func isWrite(_ statement: String) -> Bool {
    if statement.hasPrefix("SELECT") { return false }
    if statement.hasPrefix("PRAGMA") { return statement.contains("=") }
    return statement != "BEGIN DEFERRED TRANSACTION" && statement != "COMMIT TRANSACTION"
  }

  /// `user_version` equals the number of log rows without the baseline at every commit (Requirement 13).
  static func expectVersionMatchesLog(
    _ db: Database,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let log = try await Support.log(db)
    #expect(Int(try await db.getUserVersion()) == log.count - 1, sourceLocation: sourceLocation)
  }

  /// The names of a table's columns.
  static func columns(of table: String, on db: Database) async throws -> [String] {
    try await Support.strings(#"SELECT "name" FROM pragma_table_info('\#(table)') ORDER BY "cid""#, on: db)
  }
}
