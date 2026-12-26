import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - Helpers

/// A service that asks for change tracking: while it is registered LoomCore has its update, commit and rollback
/// hooks and its authorizer on the connection.
private final class ChangeCounter: Database.Service {
  var changes = 0

  override class var usesChangeTracking: Bool { true }

  override func rowDidChange(_ change: Database.RowChange) {
    changes += 1
  }
}

/// Lets one task wait until another says so. Everything here runs on `DatabaseActor`.
@DatabaseActor
private final class Gate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    for waiter in waiters {
      waiter.resume()
    }
    waiters = []
  }
}

/// A value a test seam or a task hands back to its test.
@DatabaseActor
private final class Box<Value: Sendable> {
  var value: Value?
}

@DatabaseActor
private enum Fixture {
  /// One table with one row that the pending migration increments: how often the body ran is what it holds.
  static let schema = Schema(tables: [Counter.self])
  static let first = Migration("001-first") { _ in }
  static let bumpSQL = #"UPDATE "counter" SET "hits" = "hits" + 1"#
  static let bumpName = "002-bump"
  static let fullLog = [Migrator.baselineName, "001-first", bumpName]

  /// The release that created the file.
  static let release1 = Migrator(migrations: [first], schema: schema)

  /// The release with "002" pending. `inside` runs in the body after its statement, while the transaction of
  /// the step is open.
  static func release2(inside: (@DatabaseActor @Sendable () async throws -> Void)? = nil) -> Migrator {
    let bump = Migration(bumpName) { m in
      try await m.execute(SQLStatement(stringLiteral: bumpSQL))
      try await inside?()
    }
    return Migrator(migrations: [first, bump], schema: schema)
  }

  static func configuration(_ journalMode: Database.JournalMode, busyTimeout: Duration) -> DatabaseConfiguration {
    var configuration = DatabaseConfiguration()
    configuration.journalMode = journalMode
    configuration.busyTimeout = busyTimeout
    return configuration
  }

  /// A connection without a migrator: `open` applies the settings and migrates nothing.
  static func connection(
    _ url: URL,
    _ journalMode: Database.JournalMode,
    busyTimeout: Duration = .seconds(5)
  ) async throws -> Database {
    try await Database.open(url: url, configuration: configuration(journalMode, busyTimeout: busyTimeout))
  }

  /// Creates the file as release 1 left it, with the counter row at zero.
  static func createRelease1File(_ url: URL, _ journalMode: Database.JournalMode) async throws {
    var configuration = configuration(journalMode, busyTimeout: .seconds(5))
    configuration.migrator = release1
    let db = try await Database.open(url: url, configuration: configuration)
    try await db.exec(raw: #"INSERT INTO "counter" ("id", "hits") VALUES (1, 0)"#)
    db.close()
  }

  static func hits(_ db: Database) async throws -> Int {
    try await Support.scalar(Int.self, #"SELECT "hits" FROM "counter" WHERE "id" = 1"#, on: db)
  }

  /// A statement that writes to the file or changes its schema.
  static func isWrite(_ sql: String) -> Bool {
    ["CREATE", "DROP", "ALTER", "INSERT", "UPDATE", "DELETE", "PRAGMA user_version"].contains { sql.hasPrefix($0) }
  }

  /// `migrator` with a seam that lets `other` run once, after this run's first classification: both have then
  /// classified the same file before either writes.
  static func seamed(
    _ migrator: Migrator,
    lettingRun other: @escaping @DatabaseActor @Sendable () async throws -> Void
  ) -> (migrator: Migrator, ran: Box<Bool>) {
    let ran = Box<Bool>()
    var seamed = migrator
    seamed.hooks.afterClassification = { _ in
      // The run classifies again after a restart; the other connection acts once.
      guard ran.value == nil else { return }
      ran.value = true
      try await other()
    }
    return (seamed, ran)
  }

  /// Starts `migrate` on `db` with a body that stays inside its step until `release` opens, and returns once the
  /// body is there: `db` then holds its exclusive transaction with the body's write in it.
  static func migrationHeldInsideItsStep(on db: Database, release: Gate) async -> Task<Void, any Error> {
    let entered = Gate()
    let slow = release2 {
      entered.open()
      await release.wait()
    }
    let task = Task {
      do {
        try await slow.migrate(db)
      } catch {
        // Never leave the test waiting for a body that did not start.
        entered.open()
        throw error
      }
    }
    await entered.wait()
    return task
  }
}

// MARK: - Suite

/// `09-schema-and-migrations.md` §11, the bullets of `MigratorTests` about concurrent openers (§6.13) and about
/// change tracking.
///
/// Every `Database` of the process runs on one actor, and a wait for a lock inside SQLite holds it. A second
/// connection can therefore act only where the first gives the actor up: at a test seam, or in a body that awaits
/// something else than its `MigrationContext`.
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct MigratorConcurrencyTests {
  // MARK: Two connections, both classified before either writes (§6.13 rule 46)

  /// Fresh file: A creates the schema, then B proceeds. B's creating transaction classifies again under its
  /// lock, finds the file managed, and writes nothing.
  @Test(arguments: [Database.JournalMode.wal, .delete])
  func secondConnectionFindsAFreshFileCreated(journalMode: Database.JournalMode) async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let a = try await Fixture.connection(url, journalMode)
    let b = try await Fixture.connection(url, journalMode)
    defer {
      a.close()
      b.close()
    }
    let migrator = Fixture.release2()
    let afterA = Box<Int>()
    let (seamed, ran) = Fixture.seamed(migrator) {
      try await migrator.migrate(a)
      afterA.value = try await Support.schemaVersion(a)
    }
    let (_, statements) = try await b.recordingExecutedSQL { try await seamed.migrate(b) }

    #expect(ran.value == true)
    // B began its creating transaction and found the work done.
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    #expect(statements.filter(Fixture.isWrite) == [])
    #expect(try await Support.schemaVersion(b) == afterA.value)
    #expect(try await Support.log(b) == Fixture.fullLog)
    #expect(try await b.getUserVersion() == 2)
    // A fresh install runs no body.
    #expect(try await Support.count("counter", on: b) == 0)
    #expect(try await migrator.hasCompletedMigrations(b))
  }

  /// Pending "002": A applies it, then B proceeds. B reads the log again under its lock, starts over and finds
  /// the database up to date; the body ran once.
  @Test(arguments: [Database.JournalMode.wal, .delete])
  func secondConnectionFindsThePendingMigrationApplied(journalMode: Database.JournalMode) async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await Fixture.createRelease1File(url, journalMode)
    let a = try await Fixture.connection(url, journalMode)
    let b = try await Fixture.connection(url, journalMode)
    defer {
      a.close()
      b.close()
    }
    #expect(try await b.getJournalMode() == journalMode)
    let migrator = Fixture.release2()
    let (seamed, ran) = Fixture.seamed(migrator) { try await migrator.migrate(a) }
    let (_, statements) = try await b.recordingExecutedSQL { try await seamed.migrate(b) }

    #expect(ran.value == true)
    #expect(try await Fixture.hits(b) == 1)
    #expect(try await Support.log(b) == Fixture.fullLog)
    #expect(
      try await Support.scalar(Int.self, #"SELECT count(*) FROM "_loom_migrations" WHERE "name" = '002-bump'"#, on: b)
        == 1
    )
    #expect(try await b.getUserVersion() == 2)
    // B began the step it had planned, and neither ran the body nor wrote a log row.
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    #expect(statements.filter(Fixture.isWrite) == [])
    #expect(try await b.getForeignKeys())
  }

  // MARK: A wait that outlasts the busy timeout (§6.13 rule 47)

  /// WAL: B reads while A is inside its step, plans the same migration, and waits at `BEGIN EXCLUSIVE`. The
  /// error of a step is wrapped (§6.14 rule 48).
  @Test func busyInWALModeIsWrappedAsAFailedMigration() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await Fixture.createRelease1File(url, .wal)
    let a = try await Fixture.connection(url, .wal)
    let b = try await Fixture.connection(url, .wal, busyTimeout: .milliseconds(100))
    defer {
      a.close()
      b.close()
    }
    let release = Gate()
    let running = await Fixture.migrationHeldInsideItsStep(on: a, release: release)

    let (error, statements) = await b.recordingExecutedSQL {
      await Support.error { try await Fixture.release2().migrate(b) }
    }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Fixture.bumpName)
    #expect((failure.underlying as? LoomError)?.sqlite == .busy)
    #expect(LoomORMError.isBusy(try #require(error)))
    // Nothing was written by the connection that failed.
    #expect(statements.filter(Fixture.isWrite) == [])
    #expect(statements.contains("BEGIN EXCLUSIVE TRANSACTION"))
    #expect(try await b.getForeignKeys())
    // A's write is not committed yet, and B's snapshot does not have it.
    #expect(try await Fixture.hits(b) == 0)

    release.open()
    try await running.value
    #expect(try await Fixture.hits(b) == 1)
    #expect(try await Support.log(b) == Fixture.fullLog)
    // A later run succeeds and has nothing to do.
    try await Fixture.release2().migrate(b)
    #expect(try await Fixture.hits(b) == 1)
  }

  /// Rollback journal: an exclusive lock shuts out readers too, so B waits at its classification read, which is
  /// outside a step. Nothing wraps that error (§6.14 rule 49).
  @Test func busyInDeleteModeIsABareLoomError() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await Fixture.createRelease1File(url, .delete)
    let a = try await Fixture.connection(url, .delete)
    let b = try await Fixture.connection(url, .delete, busyTimeout: .milliseconds(100))
    defer {
      a.close()
      b.close()
    }
    #expect(try await b.getJournalMode() == .delete)
    let release = Gate()
    let running = await Fixture.migrationHeldInsideItsStep(on: a, release: release)

    let (error, statements) = await b.recordingExecutedSQL {
      await Support.error { try await Fixture.release2().migrate(b) }
    }
    #expect((error as? LoomError)?.sqlite == .busy)
    #expect(!(error is LoomORMError))
    // One test for both shapes.
    #expect(LoomORMError.isBusy(try #require(error)))
    #expect(statements.filter(Fixture.isWrite) == [])
    #expect(!statements.contains("BEGIN EXCLUSIVE TRANSACTION"))

    release.open()
    try await running.value
    #expect(try await Fixture.hits(b) == 1)
    #expect(try await Support.log(b) == Fixture.fullLog)
    try await Fixture.release2().migrate(b)
    #expect(try await Fixture.hits(b) == 1)
  }

  // MARK: Two `Database` instances in one process (§6.13 rule 47, last item)

  /// No seam: a step whose body awaits nothing but the DSL holds the actor from `BEGIN` to `COMMIT`
  /// (Requirement 24), so the other instance runs before the step or after it and finds the lock free.
  @Test func twoInstancesInOneProcessApplyAMigrationOnce() async throws {
    for _ in 0..<5 {
      let url = Support.temporaryURL()
      defer { Support.removeDirectory(of: url) }
      try await Fixture.createRelease1File(url, .wal)
      let a = try await Fixture.connection(url, .wal)
      let b = try await Fixture.connection(url, .wal)
      defer {
        a.close()
        b.close()
      }
      let migrator = Fixture.release2()
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await migrator.migrate(a) }
        group.addTask { try await migrator.migrate(b) }
        try await group.waitForAll()
      }
      #expect(try await Fixture.hits(a) == 1)
      #expect(try await Support.log(a) == Fixture.fullLog)
      #expect(try await Support.log(b) == Fixture.fullLog)
      #expect(try await a.getForeignKeys())
      #expect(try await b.getForeignKeys())
    }
  }

  /// The pinned hazard: a body that awaits something else gives the actor up with its transaction open. The
  /// other instance's `BEGIN EXCLUSIVE` then waits inside SQLite and holds the actor, the suspended body cannot
  /// resume to commit, and the wait can only end in `.busy` after the whole busy timeout.
  @Test func bodyThatSleepsStallsTheSecondInstanceForItsWholeBusyTimeout() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await Fixture.createRelease1File(url, .wal)
    let a = try await Fixture.connection(url, .wal)
    let b = try await Fixture.connection(url, .wal, busyTimeout: .milliseconds(300))
    defer {
      a.close()
      b.close()
    }
    let clock = ContinuousClock()
    let entered = Gate()
    let sleeping = Fixture.release2 {
      entered.open()
      try await Task.sleep(for: .milliseconds(200))
    }
    let committed = Box<ContinuousClock.Instant>()
    let first = Task {
      do {
        try await sleeping.migrate(a)
        committed.value = clock.now
      } catch {
        entered.open()
        throw error
      }
    }
    await entered.wait()

    let start = clock.now
    let error = await Support.error { try await Fixture.release2().migrate(b) }
    let failed = clock.now
    #expect(LoomORMError.isBusy(try #require(error)))
    #expect((error as? LoomORMError)?.migrationFailure?.name == Fixture.bumpName)
    // Not before the busy timeout, although the body it waited for sleeps for 200 ms only.
    #expect(failed - start >= .milliseconds(300))

    // The first resumed and committed only when the wait had ended.
    try await first.value
    let commit = try #require(committed.value)
    #expect(commit - start >= .milliseconds(300))
    #expect(try await Fixture.hits(b) == 1)
    #expect(try await Support.log(b) == Fixture.fullLog)
  }

  // MARK: Change tracking

  /// With change tracking installed LoomCore has an authorizer on the connection; `DROP TABLE` and the table
  /// rebuild pass it (`12`, the drop exemption).
  @Test func dropAndRebuildSucceedWhileChangeTrackingIsInstalled() async throws {
    let db = try await Support.memory(Support.release1Migrator())
    defer { db.close() }
    let counter = db.getService(ChangeCounter.self)
    for statement in [
      #"CREATE TABLE "mb_scratch" ("id" INTEGER PRIMARY KEY, "note" TEXT)"#,
      #"INSERT INTO "mb_scratch" ("note") VALUES ('a'), ('b')"#,
      #"INSERT INTO "user" ("id", "name") VALUES (1, 'Ada'), (2, 'Grace')"#,
      #"INSERT INTO "file" ("id", "path") VALUES (X'0A', '/a')"#,
      #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (X'0B', 2, X'0A', 10, 2)"#,
    ] {
      try await db.exec(raw: statement)
    }
    #expect(counter.changes == 6)

    let migrator = Migrator(
      migrations: [
        Migration("001-drop-scratch") { m in try await m.dropTable("mb_scratch") },
        Migration("002-rebuild-user") { m in
          try await m.rebuildTable(
            "user",
            { t in
              t.column("id", .integer)
              t.column("name", .text)
              t.primaryKey("id")
            },
            copying: [.column("id", to: "id"), .column("name", to: "name")]
          )
        },
      ],
      schema: Support.release1Schema
    )
    try await migrator.migrate(db)

    #expect(try await Support.log(db) == [Migrator.baselineName, "001-drop-scratch", "002-rebuild-user"])
    #expect(try await Support.storedSQL("mb_scratch", on: db) == nil)
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["Ada", "Grace"])
    // The child rows of the rebuilt parent are there, and the key still holds.
    #expect(try await Support.count("user_file", on: db) == 1)
    #expect(try await db.foreignKeyCheck().isEmpty)
    #expect(try await db.getForeignKeys())
    #expect(try await migrator.validateSchema(db) == [])
    // Tracking stayed installed through the run: the copy of the rebuild was reported.
    #expect(db.service(ChangeCounter.self) === counter)
    #expect(counter.changes > 6)
  }
}
