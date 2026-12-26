import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `09` §11, `MigratorTests`: the connection settings of a run (§6.11), cancellation (§6.14 rule 48), the restore
/// and its test seams (§6.11 rule 42) and the statement cache (§6.3 rule 18).
extension MigratorTests {
  /// The three settings of §6.11 rule 40 as one value.
  struct MASettings: Equatable, Sendable {
    var foreignKeys: Bool
    var legacyAlterTable: Bool
    var doubleQuotedDML: Bool
    var doubleQuotedDDL: Bool

    @DatabaseActor
    init(of db: Database) async throws {
      foreignKeys = try await db.getForeignKeys()
      legacyAlterTable = try await db.getLegacyAlterTable()
      (doubleQuotedDML, doubleQuotedDDL) = try await db.getDoubleQuotedStringLiterals()
    }

    init(foreignKeys: Bool, legacyAlterTable: Bool, doubleQuotedStrings: Bool) {
      self.foreignKeys = foreignKeys
      self.legacyAlterTable = legacyAlterTable
      doubleQuotedDML = doubleQuotedStrings
      doubleQuotedDDL = doubleQuotedStrings
    }
  }

  /// A migration that reads the settings through the test's own reference to the database and creates a table.
  private func readingSettings(_ name: String, of db: Database, into box: MABox<MASettings?>) -> Migration {
    Migration(name) { m in
      box.value = try await MASettings(of: db)
      try await m.createTable("ma_settings") { t in
        t.column("id", .integer)
        t.primaryKey("id")
      }
    }
  }

  // MARK: Settings (§6.11)

  @Test func foreignKeysAreOffInsideABodyAndRestoredToOn() async throws {
    let db = try await MAFixture.release1Database()
    let before = try await MASettings(of: db)
    // What `open` applies (`10` §6.1 step 2).
    #expect(before == MASettings(foreignKeys: true, legacyAlterTable: false, doubleQuotedStrings: false))
    let inside = MABox<MASettings?>(nil)
    let migrator = Migrator(
      migrations: [readingSettings("001-settings", of: db, into: inside)],
      schema: Support.release1Schema
    )
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(inside.value == MASettings(foreignKeys: false, legacyAlterTable: false, doubleQuotedStrings: false))
    #expect(try await MASettings(of: db) == before)
    // Only `foreign_keys` differed from what the run needs, so it is the only setting the run changes before its
    // end (rule 40). The restore is then three calls, of which two are statements: `setForeignKeys` and
    // `setLegacyAlterTable`, in this order, each with the value read at the start (rule 42).
    #expect(
      statements.filter { $0.hasPrefix("PRAGMA") && $0.contains("=") && !$0.hasPrefix("PRAGMA user_version") }
        == ["PRAGMA foreign_keys = 0", "PRAGMA foreign_keys = 1", "PRAGMA legacy_alter_table = 0"]
    )
    #expect(Array(statements.suffix(2)) == ["PRAGMA foreign_keys = 1", "PRAGMA legacy_alter_table = 0"])
    try await MAFixture.expectVersionMatchesLog(db)
  }

  @Test func foreignKeysStayOffOnAConnectionThatHadThemOff() async throws {
    var configuration = Support.configuration(Support.release1Migrator())
    configuration.foreignKeys = false
    let db = try await Database.openInMemory(configuration: configuration)
    try await db.execScript(MAFixture.release1Rows)
    #expect(try await db.getForeignKeys() == false)
    let inside = MABox<MASettings?>(nil)
    let migrator = Migrator(
      migrations: [readingSettings("001-settings", of: db, into: inside)],
      schema: Support.release1Schema
    )
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(inside.value?.foreignKeys == false)
    #expect(try await db.getForeignKeys() == false)
    // A setting is changed only when it differs from what the run needs.
    #expect(!statements.contains { $0.hasPrefix("PRAGMA foreign_keys =") })
    #expect(try await Support.log(db) == ["_loom_baseline", "001-settings"])
  }

  /// On Apple's SQLite a connection LoomCore opened has `legacy_alter_table` and double-quoted string literals on
  /// (`09` §11, introduction).
  @Test func loomCoreConnectionHasItsSettingsOffInsideABodyAndBackAfterwards() async throws {
    let db = try Database.openInMemory()
    let before = try await MASettings(of: db)
    #expect(before == MASettings(foreignKeys: false, legacyAlterTable: true, doubleQuotedStrings: true))

    // The fresh install runs under the same settings and restores them.
    try await Support.release1Migrator().migrate(db)
    #expect(try await MASettings(of: db) == before)
    try await db.execScript(MAFixture.release1Rows)

    let inside = MABox<MASettings?>(nil)
    let migrator = Migrator(
      migrations: [readingSettings("001-settings", of: db, into: inside)],
      schema: Support.release1Schema
    )
    try await migrator.migrate(db)
    #expect(inside.value == MASettings(foreignKeys: false, legacyAlterTable: false, doubleQuotedStrings: false))
    #expect(try await MASettings(of: db) == before)

    // With enforcement on before the run, it is on again after it.
    try await db.setForeignKeys(true)
    var next = migrator
    next.migrations.append(MAFixture.extraTable("002-more", "ma_more"))
    try await next.migrate(db)
    #expect(
      try await MASettings(of: db) == MASettings(foreignKeys: true, legacyAlterTable: true, doubleQuotedStrings: true)
    )
    try await MAFixture.expectVersionMatchesLog(db)
  }

  @Test func runWithoutPendingMigrationsRecordsNoSettingStatement() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let migrator = Support.runningMigrator()
    let db = try await Database.open(url: url, configuration: Support.configuration(migrator))
    defer { db.close() }
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    // The settings are read (§5.2) and none is written.
    #expect(statements.contains("PRAGMA foreign_keys"))
    #expect(statements.contains("PRAGMA legacy_alter_table"))
    #expect(!statements.contains { $0.hasPrefix("PRAGMA") && $0.contains("=") })
    #expect(!statements.contains { MAFixture.isWrite($0) })
  }

  // MARK: Cancellation (§6.14 rule 48)

  /// Runs `migrate` in a task and cancels it from outside the actor once `started` is set: the statement that
  /// runs then holds `DatabaseActor`, so the test's own task cannot cancel it.
  private func cancelling(
    _ migrator: Migrator,
    on db: Database,
    when started: MAFlag,
    after delay: Duration
  ) async -> Result<Void, any Error> {
    let task = Task { @DatabaseActor in try await migrator.migrate(db) }
    let canceller = Task.detached {
      while !started.isSet {
        try? await Task.sleep(for: .milliseconds(1))
      }
      try? await Task.sleep(for: delay)
      task.cancel()
    }
    let result = await task.result
    await canceller.value
    return result
  }

  private func expectCancellation(_ result: Result<Void, any Error>) {
    switch result {
    case .success:
      Issue.record("migrate succeeded")
    case .failure(let error):
      // Never `.migrationFailed`, whatever error the interrupted step produced.
      #expect(error is CancellationError, "unexpected \(error)")
    }
  }

  /// The body is inside one long statement when the task is cancelled: LoomCore interrupts it.
  @Test(.timeLimit(.minutes(2))) func cancellationInsideALongStatementOfABody() async throws {
    let db = try await MAFixture.release1Database()
    let started = MAFlag()
    let migrator = Migrator(
      migrations: [
        MAFixture.extraTable("001-a", "ma_one"),
        Migration("002-long") { m in
          try await m.createTable("ma_long") { t in
            t.column("id", .integer)
            t.primaryKey("id")
          }
          try await m.execute(#"UPDATE "user" SET "name" = 'changed'"#)
          started.set()
          _ = try await m.fetch(
            """
            WITH RECURSIVE "c"("x") AS (SELECT 1 UNION ALL SELECT "x" + 1 FROM "c" WHERE "x" < 1000000000) \
            SELECT count(*) FROM "c"
            """,
            as: Int.self
          )
        },
      ],
      schema: Support.release1Schema
    )
    expectCancellation(await cancelling(migrator, on: db, when: started, after: .milliseconds(20)))

    // The migration is rolled back; the one before it stays.
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a"])
    #expect(try await Support.storedSQL("ma_long", on: db) == nil)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    try await MAFixture.expectVersionMatchesLog(db)
    // The restore ran although the task was cancelled (rule 42).
    #expect(try await db.getForeignKeys())
    #expect(db.isInTransaction == false)
  }

  /// The body is suspended outside SQLite when the task is cancelled, and throws `CancellationError` itself.
  @Test(.timeLimit(.minutes(2))) func cancellationWhileABodyIsSuspended() async throws {
    let db = try Database.openInMemory()
    try await Support.release1Migrator().migrate(db)
    try await db.execScript(MAFixture.release1Rows)
    try await db.setForeignKeys(true)
    let before = try await MASettings(of: db)
    let started = MAFlag()
    let migrator = Migrator(
      migrations: [
        Migration("001-long") { m in
          try await m.execute(#"UPDATE "user" SET "name" = 'changed'"#)
          started.set()
          try await Task.sleep(for: .seconds(60))
        }
      ],
      schema: Support.release1Schema
    )
    expectCancellation(await cancelling(migrator, on: db, when: started, after: .milliseconds(5)))
    #expect(try await Support.log(db) == ["_loom_baseline"])
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    #expect(try await db.getUserVersion() == 0)
    // All three settings are back on the LoomCore connection.
    #expect(try await MASettings(of: db) == before)
    #expect(before == MASettings(foreignKeys: true, legacyAlterTable: true, doubleQuotedStrings: true))
  }

  /// The step never starts: its `BEGIN EXCLUSIVE` waits for another connection's write lock. With LoomCore's
  /// cancellable busy wait the cancellation ends the wait; without it the wait ends in `.busy` after the busy
  /// timeout and `migrate` finds the task cancelled. Either way the error is `CancellationError`.
  @Test(.timeLimit(.minutes(2))) func cancellationDuringALockWait() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(Support.release1Migrator())
    configuration.busyTimeout = .milliseconds(200)
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    #expect(try await db.getJournalMode() == .wal)

    // A second connection holds the write lock of the WAL file.
    let other = try Database.open(url: url)
    defer { other.close() }
    try await other.exec(raw: "BEGIN IMMEDIATE")
    try await other.exec(raw: #"INSERT INTO "user" ("name") VALUES ('held')"#)

    let classified = MAFlag()
    var migrator = Migrator(
      migrations: [MAFixture.extraTable("001-a", "ma_one")],
      schema: Support.release1Schema
    )
    migrator.hooks.afterClassification = { _ in classified.set() }
    expectCancellation(await cancelling(migrator, on: db, when: classified, after: .milliseconds(20)))

    try await other.exec(raw: "ROLLBACK")
    #expect(try await Support.log(db) == ["_loom_baseline"])
    #expect(try await Support.storedSQL("ma_one", on: db) == nil)
    #expect(try await db.getForeignKeys())
    // Nothing was written, and a later run succeeds.
    migrator.hooks.afterClassification = nil
    try await migrator.migrate(db)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a"])
  }

  // MARK: A failing step and the settings (§6.11 rule 42)

  private func failingSecond() -> Migrator {
    Migrator(
      migrations: [
        MAFixture.extraTable("001-a", "ma_one"),
        Migration("002-fails") { m in
          try await m.execute(#"UPDATE "user" SET "name" = 'changed'"#)
          throw MAError()
        },
      ],
      schema: Support.release1Schema
    )
  }

  @Test func failureInTheSecondOfTwoPendingMigrationsLeavesForeignKeysOn() async throws {
    let db = try await MAFixture.release1Database()
    let before = try await MASettings(of: db)
    let (error, statements) = await MAFixture.recording(db) {
      await Support.error { try await self.failingSecond().migrate(db) }
    }
    #expect((error as? LoomORMError)?.migrationFailure?.name == "002-fails")
    #expect(try await MASettings(of: db) == before)
    #expect(before.foreignKeys)
    // Restored when `migrate` ends, not between its steps (rule 17).
    let toggles = statements.filter { $0.hasPrefix("PRAGMA foreign_keys =") }
    #expect(toggles == ["PRAGMA foreign_keys = 0", "PRAGMA foreign_keys = 1"])
    // The restore is the last thing the run does: `setForeignKeys`, then `setLegacyAlterTable` (rule 42).
    #expect(Array(statements.suffix(2)) == ["PRAGMA foreign_keys = 1", "PRAGMA legacy_alter_table = 0"])
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a"])
    try await MAFixture.expectVersionMatchesLog(db)
  }

  @Test func failureInTheSecondOfTwoPendingMigrationsLeavesALoomCoreConnectionAsItWas() async throws {
    let db = try Database.openInMemory()
    try await Support.release1Migrator().migrate(db)
    try await db.execScript(MAFixture.release1Rows)
    try await db.setForeignKeys(true)
    let before = try await MASettings(of: db)
    #expect(before == MASettings(foreignKeys: true, legacyAlterTable: true, doubleQuotedStrings: true))

    let error = await Support.error { try await self.failingSecond().migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "002-fails")
    #expect(failure.underlying as? MAError == MAError())
    #expect(try await MASettings(of: db) == before)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a"])
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
  }

  // MARK: Restore, with the test seams (§6.11 rule 42)

  @Test func databaseClosedAfterTheLastStepThrowsTheRestoreError() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await Database.open(url: url, configuration: Support.configuration(Support.release1Migrator()))
    var migrator = MAFixture.threeTables()
    migrator.hooks.beforeRestore = { db in db.close() }
    let error = await Support.error { try await migrator.migrate(db) }
    // The run had no error of its own: a caller is never handed a successful result on a connection that still
    // has enforcement off.
    #expect((error as? LoomError)?.core == .databaseClosed, "unexpected \(String(describing: error))")

    // The steps had committed before.
    let reopened = try await Database.open(url: url, configuration: Support.configuration())
    defer { reopened.close() }
    #expect(try await Support.log(reopened) == ["_loom_baseline", "001-a", "002-b", "003-c"])
    try await MAFixture.expectVersionMatchesLog(reopened)
  }

  @Test func failedStepIsThrownWhenTheRestoreFailsToo() async throws {
    let db = try Database.openInMemory()
    try await Support.release1Migrator().migrate(db)
    try await db.execScript(MAFixture.release1Rows)
    var migrator = failingSecond()
    // The database is closed in the middle of the restore: the calls after it fail with `.databaseClosed`.
    migrator.hooks.restoreLegacyAlterTable = { db, _ in
      db.close()
      throw LoomError.core(.databaseClosed, message: "closed by the test")
    }
    let (error, warnings) = await Support.recordingWarnings {
      await Support.error { try await migrator.migrate(db) }
    }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "002-fails")
    #expect(failure.underlying as? MAError == MAError())
    // The restore's error is logged, not thrown (DEBUG builds, like every warning of Loom).
    #if DEBUG
    #expect(warnings.count == 1)
    #expect(warnings.first?.contains("could not be restored") == true)
    #endif
  }

  @Test func otherSettingsAreRestoredWhenSetLegacyAlterTableThrows() async throws {
    let db = try Database.openInMemory()
    try await Support.release1Migrator().migrate(db)
    try await db.execScript(MAFixture.release1Rows)
    try await db.setForeignKeys(true)
    let attempted = MABox<Bool?>(nil)
    var migrator = MAFixture.threeTables()
    migrator.hooks.restoreLegacyAlterTable = { _, value in
      attempted.value = value
      throw MAError(tag: "legacy")
    }
    let error = await Support.error { try await migrator.migrate(db) }
    // The first error thrown is the restore's error, and `migrate` throws it when it had none of its own.
    #expect(error as? MAError == MAError(tag: "legacy"))
    // The call was made with the value read at the start.
    #expect(attempted.value == true)
    // Each of the three calls is attempted even when an earlier one threw; the setting whose call failed keeps
    // the value the run gave it.
    #expect(
      try await MASettings(of: db) == MASettings(foreignKeys: true, legacyAlterTable: false, doubleQuotedStrings: true)
    )
    #expect(try await Support.log(db) == ["_loom_baseline", "001-a", "002-b", "003-c"])
  }

  // MARK: Statement cache (§6.3 rule 18)

  @Test func statementCacheIsClearedByARunThatCommitsAStep() async throws {
    let db = try await MAFixture.release1Database()
    /// Runs one cached statement and returns how many prepares and cache hits it cost.
    func probe() async throws -> [Int] {
      let before = db.statementStatistics
      let count = try await db.cached { try await Support.scalar(Int.self, #"SELECT count(*) FROM "user""#, on: db) }
      #expect(count == 1)
      let after = db.statementStatistics
      return [after.prepares - before.prepares, after.cacheHits - before.cacheHits]
    }
    #expect(try await probe() == [1, 0])
    #expect(try await probe() == [0, 1])

    // A migration commits: the statement is prepared again afterwards.
    let migrator = MAFixture.threeTables()
    try await migrator.migrate(db)
    #expect(try await probe() == [1, 0])

    // An up-to-date run commits nothing and leaves the cache as it is.
    try await migrator.migrate(db)
    #expect(try await probe() == [0, 1])

    // A run that fails before any step commits leaves it too.
    var failing = migrator
    failing.migrations.append(Migration("004-fails") { _ in throw MAError() })
    #expect(await Support.error { try await failing.migrate(db) } != nil)
    #expect(try await probe() == [0, 1])

    // A fresh install is a step that commits.
    let fresh = try await Support.memory()
    _ = try await fresh.cached { try await Support.scalar(Int.self, "SELECT 1", on: fresh) }
    let before = fresh.statementStatistics
    try await Support.release1Migrator().migrate(fresh)
    let between = fresh.statementStatistics
    _ = try await fresh.cached { try await Support.scalar(Int.self, "SELECT 1", on: fresh) }
    let after = fresh.statementStatistics
    #expect(between.prepares > before.prepares)
    #expect(after.prepares - between.prepares == 1)
    #expect(after.cacheHits == between.cacheHits)
  }
}
