import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - Models

/// `attributes` after a migration dropped `key`, the column `v_custom_data` used to read.
@Table("attributes")
struct MBAttributesWithoutKey {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var value: String
}

/// `v_custom_data` of the release that dropped `attributes.key`.
@View("v_custom_data")
struct MBValueEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "value" AS "other_name" FROM "attributes""#)
}

/// `user` after a migration renamed `name`.
@Table("user")
struct MBRenamedUser {
  typealias RawID = Int
  var id: ID
  var fullName: String
}

/// `v_custom_data` of the release that dropped `attributes` altogether.
@View("v_custom_data")
struct MBUserEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "full_name" AS "other_name" FROM "user""#)
}

/// `v_custom_data` as two other builds define it: the tables are those of the running example.
@View("v_custom_data")
struct MBUpperEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT upper("key") AS "other_name" FROM "attributes""#)
}

@View("v_custom_data")
struct MBLowerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT lower("key") AS "other_name" FROM "attributes""#)
}

/// Definitions that end in something rule 19 removes or keeps.
@View("v_mb_semicolon")
struct MBSemicolonView {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "user";"#)
}

@View("v_mb_newline")
struct MBNewlineView {
  var name: String
  static let definition: ViewDefinition = .sql("SELECT \"name\" FROM \"user\" \t\r\n")
}

@View("v_mb_comment")
struct MBCommentView {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "user" -- every name; of every user"#)
}

@View("v_mb_terminated")
struct MBTerminatedView {
  var name: String
  static let definition: ViewDefinition = .sql("SELECT \"name\" || ';' AS \"name\" FROM \"user\" ; -- done\n/* ; */ ")
}

@View("v_mb_two_statements")
struct MBTwoStatementsView {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "user"; SELECT 2"#)
}

/// A view and one that reads it; their names sort in the other order.
@View("v_mb_z_base")
struct MBBaseView {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "user""#)
}

@View("v_mb_a_derived")
struct MBDerivedView {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "v_mb_z_base""#)
}

@View("v_mb_broken")
struct MBSyntaxErrorView {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELEC "name" FROM"#)
}

/// A parent, its child, and the same two after the parent was renamed.
@Table("mb_author")
struct MBAuthor {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table("mb_book")
struct MBBook {
  typealias RawID = Int
  var id: ID
  var authorID: MBAuthor.ID
  var title: String
}

@Table("mb_writer")
struct MBWriter {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table("mb_book")
struct MBBookOfWriter {
  typealias RawID = Int
  var id: ID
  var authorID: MBWriter.ID
  var title: String
}

// MARK: - Helpers

private struct BodyError: Error, Equatable {}

/// A value a test seam hands back to its test.
@DatabaseActor
private final class Box<Value: Sendable> {
  var value: Value?
}

@DatabaseActor
private enum Fixture {
  static let runningTables: [any TableRecord.Type] = [User.self, File.self, UserFile.self, Attributes.self]
  static let runningViewSQL = #"CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes""#
  static let upperViewSQL = #"CREATE VIEW "v_custom_data" AS SELECT upper("key") AS "other_name" FROM "attributes""#
  static let lowerViewSQL = #"CREATE VIEW "v_custom_data" AS SELECT lower("key") AS "other_name" FROM "attributes""#

  /// The release that is on the device: the running example, created by a fresh install.
  static let deviceMigrator = Migrator(migrations: [], schema: Support.runningSchema)

  static let rows = [
    #"INSERT INTO "user" ("id", "name") VALUES (1, 'Ada')"#,
    #"INSERT INTO "file" ("id", "path") VALUES (X'0A', '/a')"#,
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (X'0B', 1, X'0A', 10, 2)"#,
    #"INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (7, X'0B', 'Color', 'Red')"#,
  ]

  static func run(_ statements: [String], on db: Database) async throws {
    for statement in statements {
      try await db.exec(raw: statement)
    }
  }

  /// A database of the earlier release: every table holds a row, and `v_custom_data` reads `attributes`.
  static func device() async throws -> Database {
    let db = try await Support.memory(deviceMigrator)
    try await run(rows, on: db)
    return db
  }

  /// A migrator of the next release: one migration on top of the device's empty list.
  static func next(
    name: String = "001-next",
    schema: Schema = Support.runningSchema,
    _ body: @escaping Migration.Body
  ) -> Migrator {
    Migrator(migrations: [Migration(name, body)], schema: schema)
  }

  static let touch: Migration.Body = { m in
    try await m.execute(#"UPDATE "user" SET "name" = upper("name")"#)
  }

  // (a) drops the column the view reads.
  static let withoutKeySchema = Schema(
    tables: [User.self, File.self, UserFile.self, MBAttributesWithoutKey.self],
    views: [MBValueEvent.self]
  )
  static let dropKey = next(name: "001-drop-key", schema: withoutKeySchema) { m in
    try await m.alterTable("attributes").dropColumn("key")
  }
  static let valueViewSQL = #"CREATE VIEW "v_custom_data" AS SELECT "value" AS "other_name" FROM "attributes""#

  // (b) drops the table the view reads, then renames a column of another table.
  static let withoutAttributesSchema = Schema(
    tables: [MBRenamedUser.self, File.self, UserFile.self],
    views: [MBUserEvent.self]
  )
  static let dropAttributes = next(name: "001-drop-attributes", schema: withoutAttributesSchema) { m in
    try await m.dropTable("attributes")
    try await m.alterTable("user").renameColumn("name", to: "full_name")
  }
  static let userViewSQL = #"CREATE VIEW "v_custom_data" AS SELECT "full_name" AS "other_name" FROM "user""#

  /// A view that `Schema` does not list, with an `INSTEAD OF` trigger. `view` is the spelling of `CREATE VIEW`,
  /// `on` that of the trigger's `ON` clause.
  static func extraViewSQL(_ view: String = "v_extra") -> String {
    "CREATE VIEW \"\(view)\" AS SELECT \"id\", \"name\" FROM \"user\""
  }
  static func extraTriggerSQL(on view: String = "v_extra") -> String {
    """
    CREATE TRIGGER "trg_extra_insert" INSTEAD OF INSERT ON "\(view)" \
    BEGIN INSERT INTO "user" ("name") VALUES (NEW."name"); END
    """
  }

  static func deviceWithExtraView(_ view: String = "v_extra", triggerOn: String = "v_extra") async throws -> Database {
    let db = try await device()
    try await run([extraViewSQL(view), extraTriggerSQL(on: triggerOn)], on: db)
    return db
  }

  /// Every row of `sqlite_schema` in order: what "exactly as they were" compares.
  static func schemaRows(_ db: Database) async throws -> [String] {
    try await Support.strings(
      """
      SELECT "rowid" || '|' || "type" || '|' || "name" || '|' || "tbl_name" || '|' || coalesce("sql", '') \
      FROM "sqlite_schema" ORDER BY "rowid"
      """,
      on: db
    )
  }

  /// SQLite's message of `error`, taken out of `.migrationFailed` when it is wrapped.
  static func message(of error: (any Error)?) -> String {
    var error = error
    if let failure = (error as? LoomORMError)?.migrationFailure {
      error = failure.underlying
    }
    return (error as? LoomError)?.message ?? ""
  }

  static func unknownMigrations(_ error: (any Error)?) -> [String]? {
    if case .unknownMigrations(let names)? = error as? LoomORMError { return names }
    return nil
  }

  static func isViewStatement(_ sql: String) -> Bool {
    sql.hasPrefix("DROP VIEW") || sql.hasPrefix("CREATE VIEW") || sql.hasPrefix("CREATE TRIGGER")
  }
}

// MARK: - Suite

/// `09-schema-and-migrations.md` §11, the bullets of `MigratorTests` about views: setting them aside (§6.12) and
/// the view step (§6.3 rule 19).
@DatabaseActor
@Suite struct MigratorViewTests {
  // MARK: Views on a device (§6.12 rule 43)

  /// (a) A pending migration drops the column the view reads.
  @Test func migrationDropsTheColumnAViewReads() async throws {
    let db = try await Fixture.device()
    defer { db.close() }
    // What the test guards: with the view in place SQLite refuses the statement of the body.
    let refused = await Support.error { try await db.exec(raw: #"ALTER TABLE "attributes" DROP COLUMN "key""#) }
    #expect(Fixture.message(of: refused).contains("error in view"))

    try await Fixture.dropKey.migrate(db)
    #expect(try await Support.storedSQL("v_custom_data", on: db) == Fixture.valueViewSQL)
    #expect(try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db) == ["Red"])
    #expect(try await db.tableInfo("attributes").map(\.name) == ["id", "user_file_id", "value"])
    #expect(try await Support.log(db) == [Migrator.baselineName, "001-drop-key"])
    #expect(try await Fixture.dropKey.validateSchema(db) == [])
  }

  /// (b) A pending migration drops the view's table, and a later statement renames a column of another table,
  /// for which SQLite compiles every view.
  @Test func migrationDropsTheTableAViewReadsAndRenamesAColumn() async throws {
    let db = try await Fixture.device()
    defer { db.close() }
    let refused = await Support.error {
      try await db.transaction(kind: .exclusive) { db in
        try await db.exec(raw: #"DROP TABLE "attributes""#)
        try await db.exec(raw: #"ALTER TABLE "user" RENAME COLUMN "name" TO "full_name""#)
      }
    }
    #expect(Fixture.message(of: refused).contains("error in view"))
    #expect(try await Support.count("attributes", on: db) == 1)

    try await Fixture.dropAttributes.migrate(db)
    #expect(try await Support.storedSQL("v_custom_data", on: db) == Fixture.userViewSQL)
    #expect(try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db) == ["Ada"])
    #expect(try await Support.storedSQL("attributes", on: db) == nil)
    #expect(try await Support.log(db) == [Migrator.baselineName, "001-drop-attributes"])
    #expect(try await Fixture.dropAttributes.validateSchema(db) == [])
  }

  /// The same histories through `MigrationTesting`: the step it runs sets views aside too (§6.16 rule 53).
  @Test func theSameHistoriesSucceedInMigrationTesting() async throws {
    // The snapshot of the earlier release holds its view.
    let initialSchema = try Support.runningSchema.renderDDL()
    #expect(initialSchema.contains(Fixture.runningViewSQL))

    let first = try await MigrationTesting.database(
      migrator: Fixture.dropKey,
      initialSchema: initialSchema,
      applying: 0
    )
    defer { first.close() }
    try await Fixture.run(Fixture.rows, on: first)
    try await MigrationTesting.applyNext(of: Fixture.dropKey, to: first)
    #expect(try await first.tableInfo("attributes").map(\.name) == ["id", "user_file_id", "value"])
    #expect(try await Support.log(first) == [Migrator.baselineName, "001-drop-key"])
    // No view step ran: the view was put back with the text it had (§6.12 rule 44).
    #expect(try await Support.storedSQL("v_custom_data", on: first) == Fixture.runningViewSQL)

    let second = try await MigrationTesting.database(
      migrator: Fixture.dropAttributes,
      initialSchema: initialSchema,
      applying: 0
    )
    defer { second.close() }
    try await Fixture.run(Fixture.rows, on: second)
    try await MigrationTesting.applyNext(of: Fixture.dropAttributes, to: second)
    #expect(try await second.tableInfo("user").map(\.name) == ["id", "full_name"])
    #expect(try await Support.storedSQL("attributes", on: second) == nil)
    #expect(try await Support.storedSQL("v_custom_data", on: second) == Fixture.runningViewSQL)

    try await MigrationTesting.assertMigratedSchemaMatchesFresh(Fixture.dropKey, initialSchema: initialSchema)
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(Fixture.dropAttributes, initialSchema: initialSchema)
  }

  // MARK: A view outside `Schema` with an `INSTEAD OF` trigger (§6.12 rules 43 and 44)

  @Test func extraViewAndItsTriggerSurviveAMigration() async throws {
    let db = try await Fixture.deviceWithExtraView()
    defer { db.close() }
    let (_, statements) = try await db.recordingExecutedSQL {
      try await Fixture.next(Fixture.touch).migrate(db)
    }
    // The view was set aside for the body: dropped, and created again with its trigger.
    #expect(statements.contains(#"DROP VIEW "v_extra""#))
    #expect(try await Support.storedSQL("v_extra", on: db) == Fixture.extraViewSQL())
    #expect(try await Support.storedSQL("trg_extra_insert", on: db) == Fixture.extraTriggerSQL())
    #expect(try await Support.names(ofType: "view", on: db).sorted() == ["v_custom_data", "v_extra"])

    // The trigger fires.
    try await db.exec(raw: #"INSERT INTO "v_extra" ("name") VALUES ('Grace')"#)
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["ADA", "Grace"])
    #expect(try await Fixture.deviceMigrator.validateSchema(db) == [.extraView("v_extra")])
  }

  @Test func dropViewInABodyDropsTheViewAndItsTriggerForGood() async throws {
    let db = try await Fixture.deviceWithExtraView()
    defer { db.close() }
    try await Fixture.next { m in try await m.dropView("v_extra") }.migrate(db)
    #expect(try await Support.names(ofType: "view", on: db) == ["v_custom_data"])
    #expect(try await Support.names(ofType: "trigger", on: db) == [])
    #expect(try await Support.storedSQL("v_custom_data", on: db) == Fixture.runningViewSQL)
  }

  /// No view exists while a body runs, so a raw `DROP VIEW` finds none (§3.3, `dropView`).
  @Test func rawDropViewInABodyFails() async throws {
    let db = try await Fixture.deviceWithExtraView()
    defer { db.close() }
    let before = try await Fixture.schemaRows(db)
    let error = await Support.error {
      try await Fixture.next { m in try await m.execute(#"DROP VIEW "v_extra""#) }.migrate(db)
    }
    #expect((error as? LoomORMError)?.migrationFailure?.name == "001-next")
    #expect(Fixture.message(of: error).contains("no such view"))
    #expect(try await Fixture.schemaRows(db) == before)
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  /// §6.12 rule 44: a view outside `Schema` keeps its text; when a migration broke it, reading it fails until a
  /// migration drops or replaces it.
  @Test func extraViewBrokenByAMigrationStays() async throws {
    let db = try await Fixture.device()
    defer { db.close() }
    let view = #"CREATE VIEW "v_scratch" AS SELECT "a" FROM "mb_scratch""#
    let trigger = #"CREATE TRIGGER "trg_scratch" INSTEAD OF DELETE ON "v_scratch" BEGIN SELECT 1; END"#
    try await Fixture.run(
      [#"CREATE TABLE "mb_scratch" ("a" TEXT)"#, #"INSERT INTO "mb_scratch" VALUES ('x')"#, view, trigger],
      on: db
    )
    #expect(try await Support.strings(#"SELECT "a" FROM "v_scratch""#, on: db) == ["x"])

    try await Fixture.next { m in try await m.dropTable("mb_scratch") }.migrate(db)
    #expect(try await Support.storedSQL("v_scratch", on: db) == view)
    #expect(try await Support.storedSQL("trg_scratch", on: db) == trigger)
    let reading = await Support.error { _ = try await Support.strings(#"SELECT "a" FROM "v_scratch""#, on: db) }
    #expect(Fixture.message(of: reading).contains("no such table"))
    #expect(try await Fixture.deviceMigrator.validateSchema(db) == [.extraView("v_scratch")])
  }

  /// §6.12 rule 43: `tbl_name` holds the spelling of the trigger's `ON` clause. Compared byte for byte the
  /// trigger is not read, `DROP VIEW` removes it, and nothing puts it back.
  @Test func triggerWhoseOnClauseSpellsTheViewInAnotherCaseSurvives() async throws {
    let db = try await Fixture.deviceWithExtraView("V_Extra", triggerOn: "v_extra")
    defer { db.close() }
    #expect(
      try await Support.strings(#"SELECT "tbl_name" FROM "sqlite_schema" WHERE "type" = 'trigger'"#, on: db)
        == ["v_extra"]
    )
    try await Fixture.next(Fixture.touch).migrate(db)
    #expect(try await Support.storedSQL("V_Extra", on: db) == Fixture.extraViewSQL("V_Extra"))
    #expect(try await Support.storedSQL("trg_extra_insert", on: db) == Fixture.extraTriggerSQL(on: "v_extra"))
    #expect(try await Support.names(ofType: "view", on: db).sorted() == ["V_Extra", "v_custom_data"])
  }

  /// §6.18 rule 59: the name given to `dropView` is matched without regard to ASCII case.
  @Test func dropViewMatchesTheNameWithoutRegardToCase() async throws {
    let db = try await Fixture.deviceWithExtraView("V_Extra", triggerOn: "v_extra")
    defer { db.close() }
    try await Fixture.next { m in try await m.dropView("v_extra") }.migrate(db)
    #expect(try await Support.names(ofType: "view", on: db) == ["v_custom_data"])
    #expect(try await Support.names(ofType: "trigger", on: db) == [])
  }

  /// §3.3: with `ifNotExists`, nothing happens when a view of that name was set aside when the body started.
  @Test func createViewIfNotExistsLeavesASetAsideViewToBePutBack() async throws {
    let db = try await Fixture.deviceWithExtraView("V_Extra", triggerOn: "v_extra")
    defer { db.close() }
    let (_, statements) = try await db.recordingExecutedSQL {
      try await Fixture.next { m in
        try await m.createView("V_EXTRA", sql: #"SELECT "id" FROM "user""#, ifNotExists: true)
      }.migrate(db)
    }
    #expect(!statements.contains { $0.contains(#"CREATE VIEW "V_EXTRA""#) })
    #expect(try await Support.storedSQL("V_Extra", on: db) == Fixture.extraViewSQL("V_Extra"))
    #expect(try await Support.storedSQL("trg_extra_insert", on: db) == Fixture.extraTriggerSQL(on: "v_extra"))
    #expect(try await Support.names(ofType: "view", on: db).sorted() == ["V_Extra", "v_custom_data"])
  }

  /// §6.12 rule 44: a view is not put back when an object of that name exists now, and then it does not get its
  /// triggers back either.
  @Test func viewTheBodyReplacedIsNotPutBack() async throws {
    let db = try await Fixture.deviceWithExtraView("V_Extra", triggerOn: "v_extra")
    defer { db.close() }
    try await Fixture.next { m in
      try await m.createView("v_extra", sql: #"SELECT "id" FROM "user""#)
    }.migrate(db)
    #expect(try await Support.storedSQL("v_extra", on: db) == #"CREATE VIEW "v_extra" AS SELECT "id" FROM "user""#)
    #expect(try await Support.names(ofType: "view", on: db).sorted() == ["v_custom_data", "v_extra"])
    #expect(try await Support.names(ofType: "trigger", on: db) == [])
  }

  // MARK: Failures

  /// §6.12 rule 44: a rollback restores the views together with everything else.
  @Test func failingMigrationLeavesTheViewsExactlyAsTheyWere() async throws {
    let db = try await Fixture.deviceWithExtraView("V_Extra", triggerOn: "v_extra")
    defer { db.close() }
    let before = try await Fixture.schemaRows(db)
    let version = try await Support.schemaVersion(db)
    let failing = Fixture.next { m in
      try await m.dropView("V_Extra")
      try await m.createView("v_mb_new", sql: #"SELECT "id" FROM "user""#)
      try await m.alterTable("user").renameColumn("name", to: "full_name")
      throw BodyError()
    }
    let error = await Support.error { try await failing.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "001-next")
    #expect(failure.underlying is BodyError)
    #expect(try await Fixture.schemaRows(db) == before)
    #expect(try await Support.schemaVersion(db) == version)
    #expect(try await Support.log(db) == [Migrator.baselineName])
    #expect(try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db) == ["Color"])
    #expect(try await db.getForeignKeys())
  }

  /// §6.12 rule 45, a pinned limit: a trigger whose body reads a view cannot be compiled while the views are set
  /// aside, and SQLite compiles every trigger for `RENAME COLUMN`.
  @Test func renameColumnFailsWhileATriggerReadsAView() async throws {
    let db = try await Fixture.deviceWithExtraView()
    defer { db.close() }
    try await db.exec(
      raw: """
        CREATE TRIGGER "trg_file_insert" AFTER INSERT ON "file" \
        BEGIN UPDATE "user" SET "name" = (SELECT max("name") FROM "v_extra"); END
        """
    )
    let before = try await Fixture.schemaRows(db)
    let renaming = Fixture.next { m in
      // Another table than the trigger's and the view's.
      try await m.alterTable("attributes").renameColumn("value", to: "content")
    }
    let error = await Support.error { try await renaming.migrate(db) }
    #expect((error as? LoomORMError)?.migrationFailure?.name == "001-next")
    #expect(Fixture.message(of: error).contains("error in trigger"))
    #expect(try await Fixture.schemaRows(db) == before)
  }

  // MARK: `rename(to:)` on a LoomCore connection (§6.11 rule 41)

  /// On Apple's SQLite a connection LoomCore opened has `legacy_alter_table` on. With it on and foreign keys off,
  /// a rename rewrites no `REFERENCES` clause; the run turns it off.
  @Test(arguments: [true, false])
  func renameOfAParentTableOnALoomCoreConnection(childHasRows: Bool) async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try Database.open(url: url)
    defer { db.close() }
    // The setting the run has to turn off: Apple's build has it on by default (`09` §11, introduction).
    let legacy = try await db.getLegacyAlterTable()
    #expect(legacy)
    try await db.setForeignKeys(true)

    try await Migrator(migrations: [], schema: Schema(tables: [MBAuthor.self, MBBook.self])).migrate(db)
    try await db.exec(raw: #"INSERT INTO "mb_author" ("id", "name") VALUES (1, 'Ada')"#)
    if childHasRows {
      try await db.exec(raw: #"INSERT INTO "mb_book" ("id", "author_id", "title") VALUES (1, 1, 'Notes')"#)
    }

    let renaming = Migrator(
      migrations: [Migration("001-rename-author") { m in try await m.alterTable("mb_author").rename(to: "mb_writer") }],
      schema: Schema(tables: [MBWriter.self, MBBookOfWriter.self])
    )
    try await renaming.migrate(db)

    #expect(try await db.foreignKeyList("mb_book").map(\.table) == ["mb_writer"])
    #expect(try await Support.storedSQL("mb_book", on: db)?.contains(#"REFERENCES "mb_writer""#) == true)
    // Foreign keys are enforced again, so the insert resolves the parent table.
    #expect(try await db.getForeignKeys())
    try await db.exec(raw: #"INSERT INTO "mb_book" ("id", "author_id", "title") VALUES (2, 1, 'More notes')"#)
    #expect(try await Support.count("mb_book", on: db) == (childHasRows ? 2 : 1))
    let orphan = await Support.error {
      try await db.exec(raw: #"INSERT INTO "mb_book" ("id", "author_id", "title") VALUES (3, 99, 'Orphan')"#)
    }
    #expect((orphan as? LoomError)?.sqlite == .constraint)
    #expect(try await db.getLegacyAlterTable() == legacy)
    #expect(try await renaming.validateSchema(db) == [])
  }

  // MARK: The view step (§6.3 rule 19)

  /// A database that has no view of `Schema` gets them, in the order of `Schema.views`.
  @Test func viewStepCreatesTheViewsInOrder() async throws {
    let db = try await Support.memory(Support.release1Migrator())
    defer { db.close() }
    try await db.exec(raw: #"INSERT INTO "user" ("id", "name") VALUES (1, 'Ada')"#)
    #expect(try await Support.names(ofType: "view", on: db) == [])

    let migrator = Migrator(
      migrations: [],
      schema: Schema(tables: Support.release1Schema.tables, views: [MBBaseView.self, MBDerivedView.self])
    )
    let (_, statements) = try await db.recordingExecutedSQL { try await migrator.migrate(db) }
    #expect(try await Support.names(ofType: "view", on: db) == ["v_mb_z_base", "v_mb_a_derived"])
    #expect(
      try await Support.storedSQL("v_mb_a_derived", on: db)
        == #"CREATE VIEW "v_mb_a_derived" AS SELECT "name" FROM "v_mb_z_base""#
    )
    #expect(try await Support.strings(#"SELECT "name" FROM "v_mb_a_derived""#, on: db) == ["Ada"])
    // All drops and creates of one run share one exclusive transaction.
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    #expect(
      statements.filter { $0.hasPrefix("CREATE VIEW") }
        == [
          #"CREATE VIEW "v_mb_z_base" AS SELECT "name" FROM "user""#,
          #"CREATE VIEW "v_mb_a_derived" AS SELECT "name" FROM "v_mb_z_base""#,
        ]
    )
  }

  /// A view whose definition changed is replaced, and the `INSTEAD OF` triggers the dropped view had are
  /// re-created with their original text, whatever case their `ON` clause spells the view's name in.
  @Test func viewStepReplacesAChangedViewAndKeepsItsTriggers() async throws {
    let db = try await Fixture.device()
    defer { db.close() }
    let lower = #"CREATE TRIGGER "trg_event_insert" INSTEAD OF INSERT ON "v_custom_data" BEGIN SELECT 1; END"#
    let upper = #"CREATE TRIGGER "trg_event_delete" INSTEAD OF DELETE ON "V_CUSTOM_DATA" BEGIN SELECT 2; END"#
    try await Fixture.run([lower, upper], on: db)
    let version = try await Support.schemaVersion(db)

    let changed = Migrator(migrations: [], schema: Schema(tables: Fixture.runningTables, views: [MBUpperEvent.self]))
    try await changed.migrate(db)
    #expect(try await Support.storedSQL("v_custom_data", on: db) == Fixture.upperViewSQL)
    #expect(try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db) == ["COLOR"])
    #expect(try await Support.storedSQL("trg_event_insert", on: db) == lower)
    #expect(try await Support.storedSQL("trg_event_delete", on: db) == upper)
    #expect(try await Support.names(ofType: "trigger", on: db) == ["trg_event_insert", "trg_event_delete"])
    #expect(try await Support.schemaVersion(db) != version)
    // The triggers still fire in place of the statement.
    try await db.exec(raw: #"DELETE FROM "v_custom_data""#)
    #expect(try await Support.count("attributes", on: db) == 1)
  }

  /// A view whose stored text equals the rendered one is left untouched: an up-to-date database is opened
  /// without a write (§6.3 rule 22). The stored text has no terminating `;` and no trailing whitespace, and so
  /// has the rendered one.
  @Test func viewStepLeavesEqualViewsUntouched() async throws {
    let db = try await Support.memory(Support.release1Migrator())
    defer { db.close() }
    let migrator = Migrator(
      migrations: [],
      schema: Schema(
        tables: Support.release1Schema.tables,
        views: [MBSemicolonView.self, MBNewlineView.self, MBCommentView.self, MBTerminatedView.self]
      )
    )
    try await migrator.migrate(db)
    #expect(
      try await Support.storedSQL("v_mb_semicolon", on: db)
        == #"CREATE VIEW "v_mb_semicolon" AS SELECT "name" FROM "user""#
    )
    #expect(
      try await Support.storedSQL("v_mb_newline", on: db) == #"CREATE VIEW "v_mb_newline" AS SELECT "name" FROM "user""#
    )
    // A `;` inside a comment or a string literal ends nothing, and the comment is kept (§6.1 rule 8).
    #expect(
      try await Support.storedSQL("v_mb_comment", on: db)
        == #"CREATE VIEW "v_mb_comment" AS SELECT "name" FROM "user" -- every name; of every user"#
    )
    #expect(
      try await Support.storedSQL("v_mb_terminated", on: db)
        == #"CREATE VIEW "v_mb_terminated" AS SELECT "name" || ';' AS "name" FROM "user""#
    )

    let version = try await Support.schemaVersion(db)
    let (_, statements) = try await db.recordingExecutedSQL { try await migrator.migrate(db) }
    #expect(try await Support.schemaVersion(db) == version)
    // When no view differs, no transaction is opened and nothing is written.
    #expect(!statements.contains("BEGIN EXCLUSIVE TRANSACTION"))
    #expect(!statements.contains(where: Fixture.isViewStatement))

    // The same holds for views a fresh install created.
    let fresh = try await Support.memory(migrator)
    defer { fresh.close() }
    let freshVersion = try await Support.schemaVersion(fresh)
    try await migrator.migrate(fresh)
    #expect(try await Support.schemaVersion(fresh) == freshVersion)
  }

  /// Anything but whitespace and comments after the first `;` is refused before anything starts (§6.14 rule 49).
  @Test func viewDefinitionWithASecondStatementIsUnsupported() async throws {
    let schema = Schema(tables: Support.release1Schema.tables, views: [MBBaseView.self, MBTwoStatementsView.self])
    let migrator = Migrator(migrations: [], schema: schema)

    let existing = try await Support.memory(Support.release1Migrator())
    defer { existing.close() }
    let version = try await Support.schemaVersion(existing)
    let (error, statements) = await existing.recordingExecutedSQL {
      await Support.error { try await migrator.migrate(existing) }
    }
    #expect((error as? LoomORMError)?.unsupportedMessage == "view definition must be one SELECT statement")
    #expect(try await Support.schemaVersion(existing) == version)
    #expect(try await Support.names(ofType: "view", on: existing) == [])
    #expect(!statements.contains { $0.hasPrefix("BEGIN EXCLUSIVE") })

    // An empty database stays empty.
    let empty = try await Support.memory()
    defer { empty.close() }
    let onEmpty = await Support.error { try await migrator.migrate(empty) }
    #expect((onEmpty as? LoomORMError)?.unsupportedMessage == "view definition must be one SELECT statement")
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: empty) == 0)
  }

  // MARK: The view step under its lock (§6.13 rule 46)

  /// A file of the running example with one row per table, and two connections to it.
  private static func twoConnections(_ url: URL) async throws -> (first: Database, second: Database) {
    let first = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    try await Fixture.run(Fixture.rows, on: first)
    let second = try await Database.open(url: url, configuration: Support.configuration())
    return (first, second)
  }

  private static let upperBuild = Migrator(
    migrations: Support.runningMigrator().migrations,
    schema: Schema(tables: Fixture.runningTables, views: [MBUpperEvent.self])
  )

  /// Between this run's first read of the views and its `BEGIN`, a connection of the same build replaces the
  /// view. The step works from what it reads under its lock and writes nothing more.
  @Test func viewStepFindsTheViewReplacedByTheSameBuild() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let (first, second) = try await Self.twoConnections(url)
    defer {
      first.close()
      second.close()
    }
    let before = try await Support.schemaVersion(first)

    let build = Self.upperBuild
    let afterOther = Box<Int>()
    var seamed = build
    seamed.hooks.beforeViewStepTransaction = { _ in
      try await build.migrate(second)
      afterOther.value = try await Support.schemaVersion(second)
    }
    let (_, statements) = try await first.recordingExecutedSQL { try await seamed.migrate(first) }

    // The other connection changed the schema once; this run changed nothing after it.
    let changed = try #require(afterOther.value)
    #expect(changed != before)
    #expect(try await Support.schemaVersion(first) == changed)
    // It did take the lock and read again, and found nothing to replace.
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    #expect(!statements.contains(where: Fixture.isViewStatement))
    #expect(try await Support.storedSQL("v_custom_data", on: first) == Fixture.upperViewSQL)
  }

  /// A connection of a newer build applies a migration and its own view text meanwhile. This run must not replace
  /// that view with its own: it starts again at classification and fails as any older build does.
  @Test func viewStepLeavesTheViewOfANewerBuildAlone() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let (first, second) = try await Self.twoConnections(url)
    defer {
      first.close()
      second.close()
    }

    let newer = Migrator(
      migrations: Support.runningMigrator().migrations + [Migration("003-newer") { _ in }],
      schema: Schema(tables: Fixture.runningTables, views: [MBLowerEvent.self])
    )
    var seamed = Self.upperBuild
    let seamRan = Box<Bool>()
    seamed.hooks.beforeViewStepTransaction = { _ in
      seamRan.value = true
      try await newer.migrate(second)
    }
    let (error, statements) = await first.recordingExecutedSQL {
      await Support.error { try await seamed.migrate(first) }
    }
    #expect(seamRan.value == true)
    #expect(Fixture.unknownMigrations(error) == ["003-newer"])
    #expect(!statements.contains(where: Fixture.isViewStatement))
    #expect(try await Support.storedSQL("v_custom_data", on: first) == Fixture.lowerViewSQL)
    #expect(
      try await Support.log(first)
        == [Migrator.baselineName, "001-create-attributes", "002-lowercase-attribute-keys", "003-newer"]
    )
    #expect(try await first.getForeignKeys())
  }

  // MARK: Two builds on one file (§6.3 rule 19, last item)

  /// Two builds with one migration list and different definitions of a view each replace it when they open the
  /// file: the pinned cost of rule 19. A migration, even an empty one, makes the older build refuse the file.
  @Test func twoBuildsWithOneListReplaceEachOthersView() async throws {
    let buildA = Fixture.deviceMigrator
    let buildB = Migrator(migrations: [], schema: Schema(tables: Fixture.runningTables, views: [MBUpperEvent.self]))
    let db = try await Fixture.device()
    defer { db.close() }

    var version = try await Support.schemaVersion(db)
    for (build, text) in [
      (buildB, Fixture.upperViewSQL), (buildA, Fixture.runningViewSQL), (buildB, Fixture.upperViewSQL),
      (buildA, Fixture.runningViewSQL),
    ] {
      try await build.migrate(db)
      let next = try await Support.schemaVersion(db)
      #expect(next != version)
      #expect(try await Support.storedSQL("v_custom_data", on: db) == text)
      version = next
    }

    var releasedB = buildB
    releasedB.migrations = [Migration("001-view-changed") { _ in }]
    try await releasedB.migrate(db)
    #expect(try await Support.storedSQL("v_custom_data", on: db) == Fixture.upperViewSQL)
    version = try await Support.schemaVersion(db)

    let error = await Support.error { try await buildA.migrate(db) }
    #expect(Fixture.unknownMigrations(error) == ["001-view-changed"])
    #expect(try await Support.storedSQL("v_custom_data", on: db) == Fixture.upperViewSQL)
    #expect(try await Support.schemaVersion(db) == version)
  }

  // MARK: View step errors (§6.14 rule 48)

  /// A definition SQLite cannot parse fails the step, which rolls back: the view the step had already replaced
  /// is as before.
  @Test func viewDefinitionWithASyntaxErrorFailsTheViewStep() async throws {
    let db = try await Fixture.deviceWithExtraView()
    defer { db.close() }
    let before = try await Fixture.schemaRows(db)
    let version = try await Support.schemaVersion(db)

    let migrator = Migrator(
      migrations: [],
      schema: Schema(tables: Fixture.runningTables, views: [MBUpperEvent.self, MBSyntaxErrorView.self])
    )
    let (error, statements) = await db.recordingExecutedSQL {
      await Support.error { try await migrator.migrate(db) }
    }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Migrator.viewsName)
    #expect((failure.underlying as? LoomError)?.message.contains("syntax error") == true)
    // The first view had been replaced inside the step.
    #expect(statements.contains(Fixture.upperViewSQL))
    #expect(statements.last { $0.hasSuffix("TRANSACTION") } == "ROLLBACK TRANSACTION")
    #expect(try await Fixture.schemaRows(db) == before)
    #expect(try await Support.schemaVersion(db) == version)
    #expect(try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db) == ["Color"])
  }
}
