import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `09` §11, `MigratorTests`: the non-destructive policy (§6.6), errors outside a step (§6.14 rule 49), the
/// double-quoted-string setting at work (§6.11 rule 41), the foreign-key check and its message (§6.3 rule 17,
/// step 5), the transaction-control guard (§6.17 rule 57), `user_version` (rule 20), `hasCompletedMigrations`,
/// the refusals of rules 12 and 13, the name preconditions and the up-to-date run of rule 22.
extension MigratorTests {
  // MARK: Non-destructive (§6.6 rule 32)

  @Test func objectsOutsideSchemaSurviveWithTheirRows() async throws {
    let db = try await MAFixture.release1Database()
    try await db.execScript(
      """
      CREATE TABLE "ma_extra" ("id" INTEGER PRIMARY KEY, "note" TEXT);
      INSERT INTO "ma_extra" ("note") VALUES ('one'), ('two');
      ALTER TABLE "user" ADD COLUMN "nickname" TEXT;
      UPDATE "user" SET "nickname" = 'countess';
      CREATE INDEX "idx_ma_user_name" ON "user" ("name");
      CREATE VIEW "v_ma_extra" AS SELECT "name", "nickname" FROM "user";
      """
    )
    let viewSQL = try #require(try await Support.storedSQL("v_ma_extra", on: db))
    let indexSQL = try #require(try await Support.storedSQL("idx_ma_user_name", on: db))

    @DatabaseActor func expectEverythingIsThere(sourceLocation: SourceLocation = #_sourceLocation) async throws {
      #expect(
        try await Support.strings(#"SELECT "note" FROM "ma_extra" ORDER BY "id""#, on: db) == ["one", "two"],
        sourceLocation: sourceLocation
      )
      #expect(
        try await Support.strings(#"SELECT "nickname" FROM "user""#, on: db) == ["countess"],
        sourceLocation: sourceLocation
      )
      #expect(try await Support.storedSQL("idx_ma_user_name", on: db) == indexSQL, sourceLocation: sourceLocation)
      #expect(try await Support.storedSQL("v_ma_extra", on: db) == viewSQL, sourceLocation: sourceLocation)
      #expect(
        try await Support.strings(#"SELECT "nickname" FROM "v_ma_extra""#, on: db) == ["countess"],
        sourceLocation: sourceLocation
      )
      #expect(try await Support.count("user_file", on: db) == 1, sourceLocation: sourceLocation)
    }

    // With pending migrations.
    let migrator = Support.runningMigrator()
    try await migrator.migrate(db)
    #expect(try await Support.log(db).count == 3)
    try await expectEverythingIsThere()
    // Without.
    try await migrator.migrate(db)
    try await expectEverythingIsThere()

    // Extra columns, tables, indexes and views are warnings, never errors.
    let warnings = try await migrator.validateSchema(db)
    #expect(warnings.allSatisfy { $0.isWarning })
    #expect(warnings.contains(.extraTable("ma_extra")))
    #expect(warnings.contains(.extraColumn(table: "user", column: "nickname")))
    #expect(warnings.contains(.extraIndex(table: "user", name: "idx_ma_user_name")))
    #expect(warnings.contains(.extraView("v_ma_extra")))
    #expect(warnings.count == 4)
    try await MAFixture.expectVersionMatchesLog(db)
  }

  // MARK: Errors outside a step (§6.14 rule 49)

  @Test func migrateOnAClosedDatabaseThrowsTheLoomErrorUnwrapped() async throws {
    let db = try await MAFixture.release1Database()
    db.close()
    let error = await Support.error { try await Support.runningMigrator().migrate(db) }
    #expect((error as? LoomError)?.core == .databaseClosed, "unexpected \(String(describing: error))")
  }

  @Test func foreignKeyToATableWithoutAPrimaryKeyIsUnsupportedAndTheFileStaysEmpty() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await Database.open(url: url, configuration: Support.configuration())
    defer { db.close() }
    let migrator = Migrator(migrations: [], schema: Schema(tables: [LogLine.self, MAKeylessChild.self]))
    let (error, statements) = await MAFixture.recording(db) { await Support.error { try await migrator.migrate(db) } }
    #expect(
      error as? LoomORMError
        == .unsupported(#"Foreign key "ma_keyless_child"."line_id" references "log_line", which has no primary key"#)
    )
    // Nothing was started (§6.3 rule 15).
    #expect(!statements.contains { MAFixture.isWrite($0) })
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db) == 0)
    #expect(try await Support.schemaVersion(db) == 0)
  }

  // MARK: Misspelt quoted column (§6.11 rule 41)

  @Test(arguments: [false, true])
  func misspeltQuotedColumnFailsTheMigration(onLoomCoreConnection: Bool) async throws {
    let db =
      onLoomCoreConnection ? try await MAFixture.runningLoomCoreDatabase() : try await MAFixture.runningDatabase()
    if onLoomCoreConnection {
      // What the lenient reading does, and why the run turns it off: the token is a text constant.
      #expect(try await db.getDoubleQuotedStringLiterals() == (dml: true, ddl: true))
    }
    let migrator = MAFixture.runningMigrator(
      adding: Migration("003-misspelt") { m in
        try await m.execute(#"UPDATE "attributes" SET "key" = lower("kee")"#)
      }
    )
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "003-misspelt")
    // No more of SQLite's message than these words (§11, introduction).
    #expect((failure.underlying as? LoomError)?.message.contains("no such column") == true)
    #expect(try await Support.strings(#"SELECT "key" FROM "attributes""#, on: db) == ["Color"])
    #expect(try await Support.log(db).count == 3)
    try await MAFixture.expectVersionMatchesLog(db)
  }

  // MARK: The foreign-key check (§6.3 rule 17, step 5)

  /// The triples of a `foreign key check failed` message.
  private func triples(of message: String) -> [String] {
    guard let separator = message.range(of: "; ") else { return [] }
    var list = String(message[separator.upperBound...])
    if list.hasSuffix(", …") { list.removeLast(3) }
    return list.components(separatedBy: "), (").map { part in
      "(" + part.trimmingCharacters(in: CharacterSet(charactersIn: "()")) + ")"
    }
  }

  private func foreignKeyViolationMessage(_ migrator: Migrator, on db: Database, name: String) async throws -> String {
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == name)
    guard case .foreignKeyViolation(let message)? = failure.underlying as? LoomORMError else {
      Issue.record("unexpected \(failure.underlying)")
      return ""
    }
    return message
  }

  @Test func oneOrphanFailsTheCheckAndTheMigrationLeavesNothing() async throws {
    let db = try await MAFixture.runningDatabase()
    let migrator = MAFixture.runningMigrator(
      adding: Migration("003-orphan") { m in
        try await m.alterTable("user").addColumn("nickname", .text)
        // Enforcement is off inside a body, so the statement itself succeeds (rule 31).
        try await m.execute(SQLStatement(sql: MAFixture.orphanAttribute(7), binders: []))
      }
    )
    let message = try await foreignKeyViolationMessage(migrator, on: db, name: "003-orphan")
    #expect(message == "foreign key check failed: 1 row; (attributes, 7, user_file)")
    // Neither the migration's changes nor a log row for it remain.
    #expect(try await Support.strings(#"SELECT CAST("id" AS TEXT) FROM "attributes""#, on: db) == ["1"])
    #expect(try await MAFixture.columns(of: "user", on: db) == ["id", "name"])
    #expect(try await Support.log(db) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    try await MAFixture.expectVersionMatchesLog(db)
    #expect(try await db.getForeignKeys())
  }

  @Test func elevenOrphansAreCountedAndTenAreListed() async throws {
    // On a LoomCore connection enforcement is off, so the orphans can exist before the run.
    let db = try await MAFixture.runningLoomCoreDatabase()
    for id in 101...111 {
      try await db.exec(raw: MAFixture.orphanAttribute(id))
    }
    let reported = try await db.query(raw: #"SELECT "table", "rowid", "parent" FROM pragma_foreign_key_check"#) {
      stmt,
      index,
      _ in
      "(\(try String.column(of: stmt, at: &index)), \(try Int.column(of: stmt, at: &index)), "
        + "\(try String.column(of: stmt, at: &index)))"
    }
    #expect(reported.count == 11)
    let migrator = MAFixture.runningMigrator(adding: Migration("003-noop") { _ in })
    let message = try await foreignKeyViolationMessage(migrator, on: db, name: "003-noop")
    // Ten triples in the order of `pragma_foreign_key_check`, and a final `, …`.
    #expect(message == "foreign key check failed: 11 rows; " + reported.prefix(10).joined(separator: ", ") + ", …")
    #expect(triples(of: message) == Array(reported.prefix(10)))
    #expect(try await Support.log(db).count == 3)

    // Ten orphans are all listed, without the ellipsis.
    try await db.exec(raw: #"DELETE FROM "attributes" WHERE "id" = 111"#)
    let ten = try await foreignKeyViolationMessage(migrator, on: db, name: "003-noop")
    #expect(ten == "foreign key check failed: 10 rows; " + reported.prefix(10).joined(separator: ", "))
  }

  @Test func orphanInAWithoutRowIDTableIsReportedWithADash() async throws {
    let db = try await MAFixture.runningLoomCoreDatabase()
    try await db.execScript(
      """
      CREATE TABLE "ma_wr" ("code" TEXT PRIMARY KEY, "user_id" INTEGER REFERENCES "user" ("id")) WITHOUT ROWID;
      INSERT INTO "ma_wr" ("code", "user_id") VALUES ('a', 1), ('b', 99);
      """
    )
    let migrator = MAFixture.runningMigrator(adding: Migration("003-noop") { _ in })
    let message = try await foreignKeyViolationMessage(migrator, on: db, name: "003-noop")
    #expect(message == "foreign key check failed: 1 row; (ma_wr, -, user)")
  }

  /// The order in which SQLite reports rows of different tables is not the same on 3.54.0 and 3.43.2, so the test
  /// compares the count and the set of triples.
  @Test func orphansInTwoTablesAreAllReported() async throws {
    let db = try await MAFixture.runningLoomCoreDatabase()
    try await db.execScript(
      """
      CREATE TABLE "ma_wr" ("code" TEXT PRIMARY KEY, "user_id" INTEGER REFERENCES "user" ("id")) WITHOUT ROWID;
      INSERT INTO "ma_wr" ("code", "user_id") VALUES ('b', 99);
      """
    )
    try await db.exec(raw: MAFixture.orphanAttribute(7))
    try await db.exec(raw: MAFixture.orphanAttribute(8))
    let migrator = MAFixture.runningMigrator(adding: Migration("003-noop") { _ in })
    let message = try await foreignKeyViolationMessage(migrator, on: db, name: "003-noop")
    #expect(message.hasPrefix("foreign key check failed: 3 rows; ("))
    #expect(
      Set(triples(of: message)) == ["(attributes, 7, user_file)", "(attributes, 8, user_file)", "(ma_wr, -, user)"]
    )
    #expect(triples(of: message).count == 3)
  }

  @Test func withoutTheCheckAnOrphanCommits() async throws {
    let db = try await MAFixture.runningDatabase()
    var migrator = MAFixture.runningMigrator(
      adding: Migration("003-orphan") { m in
        try await m.execute(SQLStatement(sql: MAFixture.orphanAttribute(7), binders: []))
      }
    )
    migrator.foreignKeyCheck = false
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(!statements.contains { $0.contains("foreign_key_check") })
    #expect(try await Support.count("attributes", on: db) == 2)
    #expect(try await Support.log(db).last == "003-orphan")
  }

  // MARK: Transaction control (§6.17 rule 57)

  static let transactionControlMessage =
    "a migration body cannot run BEGIN, COMMIT, END or ROLLBACK; the migrator owns the transaction"

  @Test func scriptWithCommitFailsWithNothingCommitted() async throws {
    let db = try await MAFixture.runningDatabase()
    let migrator = MAFixture.runningMigrator(
      adding: Migration("003-script") { m in
        try await m.executeScript(
          """
          ALTER TABLE "user" ADD COLUMN "nickname" TEXT;
          COMMIT;
          UPDATE "user" SET "name" = 'changed';
          """
        )
      }
    )
    let (error, statements) = await MAFixture.recording(db) { await Support.error { try await migrator.migrate(db) } }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "003-script")
    // LoomCore refuses the script before it runs (`12` §6.6).
    #expect((failure.underlying as? LoomError)?.core == .invalidScript)
    // The step rolled back, whatever part of the script had run.
    #expect(!statements.contains { $0.uppercased().hasPrefix("COMMIT") && $0 != "COMMIT TRANSACTION" })
    #expect(statements.last { $0.hasSuffix("TRANSACTION") } == "ROLLBACK TRANSACTION")
    #expect(try await MAFixture.columns(of: "user", on: db) == ["id", "name"])
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    #expect(try await Support.log(db).count == 3)
    try await MAFixture.expectVersionMatchesLog(db)
  }

  @Test(arguments: ["COMMIT", "  /* x */ end transaction", ";ROLLBACK", "BEGIN", "fetch COMMIT"])
  func transactionControlInABodyIsRefused(statement: String) async throws {
    let db = try await MAFixture.runningDatabase()
    let migrator = MAFixture.runningMigrator(
      adding: Migration("003-control") { m in
        try await m.alterTable("user").addColumn("nickname", .text)
        if statement == "fetch COMMIT" {
          _ = try await m.fetch("COMMIT", as: Int.self)
        } else {
          try await m.execute(SQLStatement(sql: statement, binders: []))
        }
      }
    )
    let (error, statements) = await MAFixture.recording(db) { await Support.error { try await migrator.migrate(db) } }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "003-control")
    #expect(failure.underlying as? LoomORMError == .unsupported(Self.transactionControlMessage))

    // The column is not there afterwards, and there is no log row.
    #expect(statements.contains { $0.hasPrefix(#"ALTER TABLE "user" ADD COLUMN"#) })
    #expect(try await MAFixture.columns(of: "user", on: db) == ["id", "name"])
    #expect(try await Support.log(db) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    try await MAFixture.expectVersionMatchesLog(db)

    // The statement never reached SQLite: every recorded `COMMIT` or `ROLLBACK` is LoomCore's own.
    let ends = statements.filter {
      $0.uppercased().hasPrefix("COMMIT") || $0.uppercased().hasPrefix("ROLLBACK") || $0.uppercased().hasPrefix("END")
    }
    #expect(ends.allSatisfy { $0 == "COMMIT TRANSACTION" || $0 == "ROLLBACK TRANSACTION" })
    #expect(!statements.contains { $0.contains("/* x */") || $0.hasPrefix(";") || $0 == "BEGIN" })
    // The transaction of the step ends with `ROLLBACK TRANSACTION`.
    let begin = try #require(statements.lastIndex(of: "BEGIN EXCLUSIVE TRANSACTION"))
    let end = statements[begin...].first { $0 == "COMMIT TRANSACTION" || $0 == "ROLLBACK TRANSACTION" }
    #expect(end == "ROLLBACK TRANSACTION")
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
  }

  @Test func savepointsAndExplainCommitRunInABody() async throws {
    let db = try await MAFixture.runningDatabase()
    let migrator = MAFixture.runningMigrator(
      adding: Migration("003-savepoint") { m in
        try await m.execute("SAVEPOINT s")
        try await m.execute(#"UPDATE "user" SET "name" = 'changed'"#)
        try await m.execute("ROLLBACK TO s")
        try await m.execute(#"UPDATE "attributes" SET "value" = 'Blue'"#)
        try await m.execute("RELEASE s")
        // Ends nothing: `EXPLAIN` compiles the statement and executes none of it.
        try await m.execute("EXPLAIN COMMIT")
        _ = try await m.fetch("EXPLAIN ROLLBACK", as: Int.self)
        // A keyword is a whole run of identifier characters: `COMMITTED` is not `COMMIT`.
        try await m.execute(#"CREATE TABLE "ma_committed" ("COMMITTED" INTEGER)"#)
        try await m.execute(#"/* COMMIT */ -- ROLLBACK\#n UPDATE "ma_committed" SET "COMMITTED" = 1"#)
      }
    )
    try await migrator.migrate(db)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    #expect(try await Support.strings(#"SELECT "value" FROM "attributes""#, on: db) == ["Blue"])
    #expect(try await Support.log(db).last == "003-savepoint")
    try await MAFixture.expectVersionMatchesLog(db)
  }

  /// The LoomCore behaviour the guard stands for: LoomCore does not inspect statements, executes the `COMMIT`,
  /// and fails the scope at its next statement. What ran before the `COMMIT` stays.
  @Test func pinnedCommitInsideALoomCoreTransaction() async throws {
    let db = try await MAFixture.release1Database()
    let next = MABox<(any Error)?>(nil)
    let error = await Support.error {
      try await db.transaction { db in
        try await db.exec(raw: #"UPDATE "user" SET "name" = 'committed'"#)
        try await db.exec(raw: "COMMIT")
        do {
          try await db.exec(raw: #"UPDATE "user" SET "name" = 'after'"#)
        } catch {
          next.value = error
          throw error
        }
      }
    }
    #expect((next.value as? LoomError)?.core == .transactionScopeLost, "unexpected \(String(describing: next.value))")
    #expect((error as? LoomError)?.core == .transactionScopeLost)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["committed"])
    #expect(db.isInTransaction == false)
  }

  // MARK: `user_version` (§6.3 rule 20)

  @Test func userVersionChangedByHandIsLeftAloneUntilTheNextMigrationCommits() async throws {
    let db = try await MAFixture.runningDatabase()
    #expect(try await db.getUserVersion() == 2)
    try await db.setUserVersion(42)

    // A run that has nothing to apply never reads or writes the value: the log decides.
    let migrator = Support.runningMigrator()
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    #expect(!statements.contains { $0.hasPrefix("PRAGMA user_version") })
    #expect(try await db.getUserVersion() == 42)

    // A failing migration does not set it right either: the write is part of the step.
    let failing = MAFixture.runningMigrator(adding: Migration("003-fails") { _ in throw MAError() })
    #expect(await Support.error { try await failing.migrate(db) } != nil)
    #expect(try await db.getUserVersion() == 42)

    // The next migration that commits does.
    try await MAFixture.runningMigrator(adding: MAFixture.extraTable("003-more", "ma_more")).migrate(db)
    #expect(try await db.getUserVersion() == 3)
    try await MAFixture.expectVersionMatchesLog(db)
  }

  // MARK: `hasCompletedMigrations` (§3.2)

  @Test func hasCompletedMigrationsComparesTheLogWithTheList() async throws {
    let db = try await MAFixture.runningDatabase()
    let version = try await Support.schemaVersion(db)
    // Up to date.
    #expect(try await Support.runningMigrator().hasCompletedMigrations(db))
    // A pending migration.
    #expect(
      try await MAFixture.runningMigrator(adding: MAFixture.extraTable("003-more", "ma_more"))
        .hasCompletedMigrations(db) == false
    )
    // An unknown name in the log: the list is shorter, or names another migration.
    #expect(
      try await Migrator(migrations: [Support.createAttributes], schema: Support.runningSchema)
        .hasCompletedMigrations(db) == false
    )
    #expect(
      try await Migrator(
        migrations: [Support.createAttributes, Migration("002-other") { _ in }],
        schema: Support.runningSchema
      ).hasCompletedMigrations(db) == false
    )
    #expect(try await Support.release1Migrator().hasCompletedMigrations(db) == false)
    #expect(try await Support.schemaVersion(db) == version)

    // A database with no migrations and its baseline row is complete for an empty list.
    let release1 = try await MAFixture.release1Database()
    #expect(try await Support.release1Migrator().hasCompletedMigrations(release1))
  }

  @Test func hasCompletedMigrationsWithoutALogTableCreatesNone() async throws {
    let db = try await Support.memory()
    try await db.exec(raw: #"CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#)
    let version = try await Support.schemaVersion(db)
    let (completed, statements) = try await MAFixture.recording(db) {
      try await Support.runningMigrator().hasCompletedMigrations(db)
    }
    #expect(completed == false)
    #expect(try await Support.release1Migrator().hasCompletedMigrations(db) == false)
    #expect(!statements.contains { MAFixture.isWrite($0) })
    #expect(try await Support.storedSQL("_loom_migrations", on: db) == nil)
    #expect(try await Support.schemaVersion(db) == version)

    // An empty file, and a log table without rows.
    let empty = try await Support.memory()
    #expect(try await Support.release1Migrator().hasCompletedMigrations(empty) == false)
    try await empty.exec(raw: Migrator.createLogSQL)
    #expect(try await Support.release1Migrator().hasCompletedMigrations(empty) == false)
  }

  /// A file in a rollback-journal mode that the present release created, closed again.
  private func runningFile(at url: URL) async throws {
    var configuration = Support.configuration(Support.runningMigrator())
    // A WAL file cannot be opened read-only without its `-wal` file (`10` §3).
    configuration.journalMode = .delete
    let db = try await Database.open(url: url, configuration: configuration)
    db.close()
  }

  @Test func hasCompletedMigrationsWorksOnAReadOnlyDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await runningFile(at: url)

    var configuration = Support.configuration(Support.runningMigrator())
    configuration.journalMode = .delete
    configuration.readOnly = true
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    #expect(try db.isReadOnly)
    #expect(try await Support.runningMigrator().hasCompletedMigrations(db))
    #expect(
      try await MAFixture.runningMigrator(adding: Migration("003-more") { _ in }).hasCompletedMigrations(db) == false
    )

    let core = try Database.open(url: url, readOnly: true)
    defer { core.close() }
    #expect(try await Support.runningMigrator().hasCompletedMigrations(core))
  }

  // MARK: Rules 12 and 13

  @Test func migrateInsideATransactionIsUnsupported() async throws {
    let db = try await MAFixture.release1Database()
    let migrator = Support.runningMigrator()
    let (error, statements) = await MAFixture.recording(db) {
      await Support.error {
        try await db.transaction { db in
          try await migrator.migrate(db)
        }
      }
    }
    // Unwrapped, and before anything ran: not even the settings were read.
    #expect(error as? LoomORMError == .unsupported("migrate must not run inside a transaction"))
    #expect(statements == ["BEGIN DEFERRED TRANSACTION", "ROLLBACK TRANSACTION"])
    #expect(try await Support.log(db) == ["_loom_baseline"])
    #expect(try await db.getForeignKeys())

    // The same inside `write {}` and inside a nested scope.
    let nested = await Support.error {
      try await db.write { db in
        try await db.transaction { db in try await migrator.migrate(db) }
      }
    }
    #expect(nested as? LoomORMError == .unsupported("migrate must not run inside a transaction"))
  }

  /// A transaction held by another task is not an error: `migrate`'s statements wait for it at the gate.
  @Test(.timeLimit(.minutes(2))) func migrateWaitsForATransactionOfAnotherTask() async throws {
    let db = try await MAFixture.release1Database()
    let entered = MABox(false)
    let finished = MABox(false)
    let holder = Task { @DatabaseActor in
      try await db.transaction(kind: .immediate) { db in
        try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('grace')"#)
        entered.value = true
        try await Task.sleep(for: .milliseconds(150))
        finished.value = true
      }
    }
    while !entered.value {
      await Task.yield()
    }
    // The calling task is not inside that transaction.
    #expect(db.isInTransaction == false)
    #expect(finished.value == false)
    try await Support.runningMigrator().migrate(db)
    #expect(finished.value)
    try await holder.value
    #expect(try await Support.log(db) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    #expect(try await Support.count("user", on: db) == 2)
    #expect(try await db.getForeignKeys())
  }

  @Test func migrateOnAReadOnlyDatabaseIsUnsupported() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await runningFile(at: url)
    // A migrator with a pending migration: nothing of it may run.
    let migrator = MAFixture.runningMigrator(adding: MAFixture.extraTable("003-more", "ma_more"))

    var configuration = Support.configuration()
    configuration.journalMode = .delete
    configuration.readOnly = true
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    let (error, statements) = await MAFixture.recording(db) { await Support.error { try await migrator.migrate(db) } }
    #expect(error as? LoomORMError == .unsupported("migrate on a read-only database"))
    #expect(statements.isEmpty)

    // Also for a read-only connection LoomCore opened.
    let core = try Database.open(url: url, readOnly: true)
    defer { core.close() }
    let coreError = await Support.error { try await migrator.migrate(core) }
    #expect(coreError as? LoomORMError == .unsupported("migrate on a read-only database"))
    #expect(try await Support.log(core) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    // The settings of the read-only LoomCore connection were not touched.
    #expect(try await core.getLegacyAlterTable())
  }

  // MARK: Names (Requirement 22)

  // Exit tests exist only where a test can start a process: not on an iOS simulator.
  #if os(macOS)
  @Test func duplicateMigrationNameTraps() async {
    await #expect(processExitsWith: .failure) {
      _ = Migrator(
        migrations: [Migration("001-a") { _ in }, Migration("002-b") { _ in }, Migration("001-a") { _ in }],
        schema: Schema(tables: [])
      )
    }
  }

  /// `migrate` checks the names again, because the array can be changed after `init` (§3.2).
  @Test func duplicateMigrationNameAddedAfterInitTrapsInMigrate() async {
    await #expect(processExitsWith: .failure) {
      await Task { @DatabaseActor in
        var migrator = Migrator(migrations: [Migration("001-a") { _ in }], schema: Schema(tables: []))
        migrator.migrations.append(Migration("001-a") { _ in })
        // Without the trap the process exits normally and the test fails.
        guard let db = try? Database.openInMemory() else { return }
        try? await migrator.migrate(db)
      }.value
    }
  }

  @Test func emptyMigrationNameTraps() async {
    await #expect(processExitsWith: .failure) {
      _ = Migration("") { _ in }
    }
  }

  @Test func migrationNameWithTheReservedPrefixTraps() async {
    await #expect(processExitsWith: .failure) {
      _ = Migration("_loom_baseline") { _ in }
    }
    await #expect(processExitsWith: .failure) {
      _ = Migration("_loom_") { _ in }
    }
  }
  #endif

  /// The prefix is compared exactly, like every migration name: only `_loom_` is reserved.
  @Test func namesNextToTheReservedPrefixAreAccepted() async throws {
    let migrator = Migrator(
      migrations: [Migration("_Loom_x") { _ in }, Migration("loom_") { _ in }, Migration(" ") { _ in }],
      schema: Schema(tables: [])
    )
    let db = try await Support.memory()
    try await migrator.migrate(db)
    #expect(try await Support.log(db) == ["_loom_baseline", "_Loom_x", "loom_", " "])
  }

  // MARK: An up-to-date run (§6.3 rule 22)

  @Test(.timeLimit(.minutes(2))) func upToDateMigrateSucceedsWhileAnotherConnectionHoldsTheWriteLock() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let migrator = Support.runningMigrator()
    var configuration = Support.configuration(migrator)
    configuration.busyTimeout = .milliseconds(100)
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    #expect(try await db.getJournalMode() == .wal)

    let other = try Database.open(url: url)
    defer { other.close() }
    try await other.exec(raw: "BEGIN IMMEDIATE")
    try await other.exec(raw: #"INSERT INTO "user" ("name") VALUES ('held')"#)

    // Pins that the lock is held: a write on this connection fails with `.busy`.
    let blocked = await Support.error { try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('x')"#) }
    #expect(LoomORMError.isBusy(try #require(blocked)))

    let version = try await Support.schemaVersion(db)
    let (_, statements) = try await MAFixture.recording(db) { try await migrator.migrate(db) }
    // No write transaction, no write, no schema-cookie change.
    #expect(statements.isEmpty == false)
    #expect(statements.filter { MAFixture.isWrite($0) } == [])
    #expect(!statements.contains { $0.hasPrefix("BEGIN") && $0 != "BEGIN DEFERRED TRANSACTION" })
    #expect(try await migrator.hasCompletedMigrations(db))

    try await other.exec(raw: "ROLLBACK")
    #expect(try await Support.schemaVersion(db) == version)
    #expect(try await Support.count("user", on: db) == 0)
  }
}

// MARK: - A foreign key to a table without a primary key

/// A table record whose foreign key targets `LogLine`, which has no primary key. Written by hand: the macros
/// infer a foreign key from a column typed `X.ID`, and a keyless record has no `ID` (`02` §6.9).
struct MAKeylessChild: Equatable, Sendable {
  var lineID: Int

  struct Columns: ColumnNamespace {
    let lineID: ColumnExpression<Int>
    init(qualifier: String) {
      lineID = ColumnExpression("line_id", of: qualifier)
    }
  }

  struct Draft: DraftProtocol {
    typealias OwningRecord = MAKeylessChild
    var lineID: Int
  }

  struct Patch: PatchProtocol {
    typealias OwningRecord = MAKeylessChild
    var lineID: Field<Int> = .unset
    init() {}
    var assignments: [(column: String, binder: Database.ManagedBinder)] {
      if case .set(let value) = lineID { return [("\"line_id\"", value.managedBinder)] }
      return []
    }
  }
}

extension MAKeylessChild: Record {
  static let tableName = "ma_keyless_child"
  static let columnNames = ["line_id"]
  static let columns = Columns(qualifier: "ma_keyless_child")
  static let selectList = #""ma_keyless_child"."line_id""#

  @DatabaseActor
  static func read(from stmt: borrowing StatementHandle, startingAt index: inout ManagedIndex) throws -> Self {
    MAKeylessChild(lineID: try Int.column(of: stmt, at: &index))
  }
}

extension MAKeylessChild: TableRecord {
  static let schema = TableSchema(
    name: "ma_keyless_child",
    columns: [ColumnSchema(name: "line_id", storage: .integer, nullable: false)],
    primaryKey: [],
    foreignKeys: [ForeignKeySchema(columns: ["line_id"], target: LogLine.self, onDelete: .restrict, onUpdate: .cascade)]
  )
  static let foreignKeys: [ForeignKeyDescriptor] = []
  static let insertSQL = #"INSERT INTO "ma_keyless_child" ("line_id") VALUES (?) RETURNING \#(selectList)"#
  static let insertIfAbsentSQL =
    #"INSERT INTO "ma_keyless_child" ("line_id") VALUES (?) ON CONFLICT DO NOTHING RETURNING \#(selectList)"#
  static func insertBinder(_ draft: Draft) -> Database.ManagedBinder {
    { stmt, index in try Int.bind(to: stmt, value: draft.lineID, at: &index) }
  }
  static func insertBinder(_ row: MAKeylessChild) -> Database.ManagedBinder {
    { stmt, index in try Int.bind(to: stmt, value: row.lineID, at: &index) }
  }
}
