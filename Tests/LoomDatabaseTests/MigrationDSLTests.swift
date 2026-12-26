import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import SQLite3
import Testing

@testable import Loom

/// What `RebuildTableTests`, `MigrationDSLTests` and `MigrationTestingTests` share: a database in the state of a
/// device, and one migration body applied to it by the migrator's own step (`09` §6.16 rules 53 and 54).
@DatabaseActor
enum MC {
  /// What one step did: the error it threw, if any, and every statement it ran.
  struct Step {
    var error: (any Error)?
    /// The whole recording, normalised.
    var recording: [String]

    /// The statements the body ran: what the step recorded between the read that sets the views aside and the
    /// foreign-key check, or the rollback when the body threw (`09` §5.2).
    var body: [String] {
      guard let start = recording.firstIndex(where: { $0.hasPrefix(#"SELECT "type", "name", "tbl_name", "sql""#) })
      else { return [] }
      let rest = recording[(start + 1)...]
      let end = rest.firstIndex { $0.contains("pragma_foreign_key_check") || $0.hasPrefix("ROLLBACK") }
      return Array(rest[..<(end ?? rest.endIndex)])
    }

    /// The `underlying` error of the `.migrationFailed` the step threw.
    var underlying: (any Error)? { (error as? LoomORMError)?.migrationFailure?.underlying }
    /// The message of the `.unsupported` the body threw.
    var unsupported: String? { (underlying as? LoomORMError)?.unsupportedMessage }
    /// SQLite's message, when the body failed in SQLite.
    var sqliteMessage: String? { (underlying as? LoomError)?.message }

    /// The recorded statements that start with `prefix`.
    func statements(startingWith prefix: String) -> [String] { recording.filter { $0.hasPrefix(prefix) } }
  }

  /// An in-memory database with the settings `open` applies that holds `setup`, a script of DDL and rows, and a log
  /// with its baseline row: a device before its next migration.
  static func database(_ setup: String) async throws -> Database {
    try await MigrationTesting.database(
      migrator: Migrator(migrations: [], schema: Schema(tables: [])),
      initialSchema: setup,
      applying: 0
    )
  }

  /// Applies `body` to `db` as its next migration and returns what happened. The step is the one `migrate` runs:
  /// exclusive transaction, views set aside, foreign-key check, log row.
  static func attempt(
    on db: Database,
    foreignKeyCheck: Bool = true,
    _ body: @escaping Migration.Body
  ) async throws -> Step {
    // The log must be a prefix of the list (rule 54): the migrations applied so far, then this one.
    let applied = try await Support.log(db).filter { $0 != Migrator.baselineName }
    var migrator = Migrator(
      migrations: applied.map { name in Migration(name) { _ in } } + [Migration("step-\(applied.count + 1)", body)],
      schema: Schema(tables: [])
    )
    migrator.foreignKeyCheck = foreignKeyCheck
    let attempted = migrator
    let (error, recording) = await db.recordingExecutedSQL { () -> (any Error)? in
      do {
        try await MigrationTesting.applyNext(of: attempted, to: db)
        return nil
      } catch {
        return error
      }
    }
    return Step(error: error, recording: recording.map(normalizedSQL))
  }

  /// Applies `body` and requires that it committed.
  @discardableResult
  static func apply(
    on db: Database,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ body: @escaping Migration.Body
  ) async throws -> Step {
    let step = try await attempt(on: db, body)
    if let error = step.error {
      Issue.record("the migration failed: \(error)", sourceLocation: sourceLocation)
      throw error
    }
    return step
  }

  /// Every row of a statement as text, its first `columns` columns joined by `|` and `NULL` written out.
  static func rows(_ sql: String, columns: Int = 1, on db: Database) async throws -> [String] {
    try await db.query(raw: sql) { stmt, index, _ in
      var fields: [String] = []
      for _ in 0..<columns {
        // LoomCore decodes a column as the storage class it has, so each class is tried in turn.
        let start = index
        if let text = try? Optional<String?>.some(String?.column(of: stmt, at: &index)) {
          fields.append(text ?? "NULL")
          continue
        }
        index = start
        if let integer = try? Int64.column(of: stmt, at: &index) {
          fields.append(String(integer))
          continue
        }
        index = start
        if let real = try? Double.column(of: stmt, at: &index) {
          fields.append(String(real))
          continue
        }
        index = start
        fields.append("x'" + (try Data.column(of: stmt, at: &index)).map { String(format: "%02X", $0) }.joined() + "'")
      }
      return fields.joined(separator: "|")
    }
  }

  /// The names of the indexes of `table` that have a stored text, in the order they were created.
  static func indexes(of table: String, on db: Database) async throws -> [String] {
    try await db.query(
      raw: """
        SELECT "name" FROM "sqlite_schema" WHERE "type" = 'index' AND "tbl_name" = ? COLLATE NOCASE \
        AND "sql" IS NOT NULL ORDER BY "rowid"
        """,
      binding: table
    ) { stmt, index, _ in try String.column(of: stmt, at: &index) }
  }
}

/// A value a migration body hands to its test.
final class MCBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

/// `09-schema-and-migrations.md` §11, `MigrationDSLTests`: what each call of the migration DSL executes. The
/// `addColumn` cases are in `MigrationDSLTests+AddColumn.swift`, foreign-key columns and `dropColumn` in
/// `MigrationDSLTests+Alter.swift`, the isolation declarations in `MigrationIsolationTests.swift`.
@DatabaseActor
@Suite struct MigrationDSLTests {
  /// A parent table with two rows.
  static let userSetup = """
    CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT;
    INSERT INTO "user" ("id", "name") VALUES (1, 'Ada'), (2, 'Plato');

    """

  // MARK: createTable and TableBuilder

  @Test func createTableRendersEveryBuilderDeclaration() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.createTable("item") { t in
        t.column("id", .integer)
        t.column("owner_id", .integer)
        t.column("parent_id", .integer, nullable: true)
        t.column("code", .text, unique: true)
        t.column("label", .text, default: "'x'")
        t.column("ratio", .real, nullable: true, default: "1.0")
        t.column("payload", .blob, nullable: true)
        t.column("extra", .any, nullable: true)
        t.primaryKey("id", autoincrement: true)
        t.foreignKey(["owner_id"], references: "user", columns: ["id"])
        t.foreignKey(
          ["parent_id"],
          references: "item",
          columns: ["id"],
          onDelete: .setNull,
          onUpdate: .noAction,
          index: false
        )
        t.check(#"length("label") > 0"#)
        t.check(#""ratio" >= 0"#)
        t.index("label")
        t.index("ratio", "label", unique: true)
        t.index("code", "label", name: "by_code")
      }
    }

    // §6.1 rules 1 to 6: columns in declaration order, the rowid alias inline with `AUTOINCREMENT`, foreign keys,
    // then checks, the table option; the declared indexes in order, then the index of the foreign key that has one.
    #expect(
      step.body == [
        """
        CREATE TABLE "item" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "owner_id" INTEGER NOT NULL, \
        "parent_id" INTEGER, "code" TEXT NOT NULL UNIQUE, "label" TEXT NOT NULL DEFAULT 'x', \
        "ratio" REAL DEFAULT 1.0, "payload" BLOB, "extra" ANY, \
        FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE, \
        FOREIGN KEY ("parent_id") REFERENCES "item" ("id") ON DELETE SET NULL ON UPDATE NO ACTION, \
        CHECK (length("label") > 0), CHECK ("ratio" >= 0)) STRICT
        """,
        #"CREATE INDEX "idx_item_label" ON "item" ("label")"#,
        #"CREATE UNIQUE INDEX "uq_item_ratio_label" ON "item" ("ratio", "label")"#,
        #"CREATE INDEX "by_code" ON "item" ("code", "label")"#,
        #"CREATE INDEX "idx_item_owner_id" ON "item" ("owner_id")"#,
      ]
    )

    // The table works as declared.
    try await db.exec(raw: #"INSERT INTO "item" ("owner_id", "code") VALUES (1, 'a')"#)
    let rows = try await MC.rows(#"SELECT "id", "label", "ratio", "parent_id" FROM "item""#, columns: 4, on: db)
    #expect(rows == ["1|x|1.0|NULL"])
    let table = try #require(try await db.tableList().first { $0.name == "item" })
    #expect(table.strict && !table.withoutRowid)
    let emptyLabel = await Support.error {
      try await db.exec(raw: #"INSERT INTO "item" ("owner_id", "code", "label") VALUES (1, 'b', '')"#)
    }
    #expect((emptyLabel as? LoomError)?.sqlite == .constraint)
    #expect(try await db.foreignKeyList("item").map(\.from).sorted() == ["owner_id", "parent_id"])
  }

  @Test func createTableRendersCompositeKeysUniquesAndTableOptions() async throws {
    let db = try await MC.database("")
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      // A table-level key: its columns render `NOT NULL` whatever `nullable` says (§6.1 rule 2).
      try await m.createTable("pair") { t in
        t.column("a", .integer)
        t.column("b", .text, nullable: true)
        t.column("c", .text)
        t.column("d", .text)
        t.primaryKey("a", "b")
        t.unique("c", "d")
      }
      // A key that is not an integer is a table constraint as well.
      try await m.createTable("setting", withoutRowID: true) { t in
        t.column("id", .text)
        t.column("value", .any, nullable: true)
        t.primaryKey("id")
      }
      // Outside STRICT tables an `.any` column has no type name (§6.1 rule 7).
      try await m.createTable("loose", strict: false) { t in
        t.column("id", .integer)
        t.column("raw", .any)
        t.primaryKey("id")
      }
      try await m.createTable("loose_keyed", strict: false, withoutRowID: true) { t in
        t.column("id", .integer)
        t.primaryKey("id")
      }
    }

    #expect(
      step.body == [
        """
        CREATE TABLE "pair" ("a" INTEGER NOT NULL, "b" TEXT NOT NULL, "c" TEXT NOT NULL, "d" TEXT NOT NULL, \
        PRIMARY KEY ("a", "b"), UNIQUE ("c", "d")) STRICT
        """,
        #"CREATE TABLE "setting" ("id" TEXT NOT NULL, "value" ANY, PRIMARY KEY ("id")) WITHOUT ROWID, STRICT"#,
        #"CREATE TABLE "loose" ("id" INTEGER PRIMARY KEY, "raw" NOT NULL)"#,
        // The inline form is chosen from the key column's storage, also in a `WITHOUT ROWID` table (§6.1 rule 2).
        #"CREATE TABLE "loose_keyed" ("id" INTEGER PRIMARY KEY) WITHOUT ROWID"#,
      ]
    )
    let tables = try await db.tableList()
    func options(_ name: String) throws -> [Bool] {
      let table = try #require(tables.first { $0.name == name })
      return [table.strict, table.withoutRowid]
    }
    #expect(try options("pair") == [true, false])
    #expect(try options("setting") == [true, true])
    #expect(try options("loose") == [false, false])
    #expect(try options("loose_keyed") == [false, true])
    #expect(try await db.indexList("pair").map(\.origin).sorted() == ["pk", "u"])
    // BLOB affinity: the text is stored as given, where `ANY` outside a STRICT table would store the integer 123.
    try await db.exec(raw: #"INSERT INTO "loose" ("raw") VALUES ('00123')"#)
    #expect(try await MC.rows(#"SELECT "raw", typeof("raw") FROM "loose""#, columns: 2, on: db) == ["00123|text"])
  }

  @Test func foreignKeyCreatesTheIndexAndHonoursIndexFalse() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.createTable("indexed") { t in
        t.column("id", .integer)
        t.column("user_id", .integer)
        t.primaryKey("id")
        t.foreignKey(["user_id"], references: "user", columns: ["id"])
      }
      try await m.createTable("unindexed") { t in
        t.column("id", .integer)
        t.column("user_id", .integer)
        t.primaryKey("id")
        t.foreignKey(["user_id"], references: "user", columns: ["id"], index: false)
      }
      // The columns lead the primary key, a unique column and a declared index: no further index (§6.1 rule 6).
      try await m.createTable("covered") { t in
        t.column("user_id", .integer)
        t.column("seat", .integer)
        t.column("owner_id", .integer, unique: true)
        t.column("editor_id", .integer)
        t.column("label", .text)
        t.primaryKey("user_id", "seat")
        t.foreignKey(["user_id"], references: "user", columns: ["id"])
        t.foreignKey(["owner_id"], references: "user", columns: ["id"])
        t.foreignKey(["editor_id"], references: "user", columns: ["id"])
        t.index("editor_id", "label")
      }
      // A composite key gets one index over its columns, named after all of them.
      try await m.createTable("seat_note") { t in
        t.column("id", .integer)
        t.column("user_id", .integer)
        t.column("seat", .integer)
        t.primaryKey("id")
        t.foreignKey(["user_id", "seat"], references: "covered", columns: ["user_id", "seat"])
      }
    }

    #expect(
      step.body.filter { $0.contains("INDEX") } == [
        #"CREATE INDEX "idx_indexed_user_id" ON "indexed" ("user_id")"#,
        #"CREATE INDEX "idx_covered_editor_id_label" ON "covered" ("editor_id", "label")"#,
        #"CREATE INDEX "idx_seat_note_user_id_seat" ON "seat_note" ("user_id", "seat")"#,
      ]
    )
    #expect(try await MC.indexes(of: "indexed", on: db) == ["idx_indexed_user_id"])
    #expect(try await MC.indexes(of: "unindexed", on: db).isEmpty)
    #expect(try await db.foreignKeyList("unindexed").map(\.from) == ["user_id"])
    #expect(try await MC.indexes(of: "covered", on: db) == ["idx_covered_editor_id_label"])
    #expect(Set(try await db.foreignKeyList("seat_note").map(\.id)).count == 1)
  }

  // MARK: Tables, indexes and views

  @Test func dropTableAndIndexOperationsRender() async throws {
    let db = try await MC.database(
      Self.userSetup + """
        CREATE TABLE "old" ("a" TEXT) STRICT;
        INSERT INTO "old" ("a") VALUES ('x');
        CREATE INDEX "idx_old_a" ON "old" ("a");
        CREATE INDEX "by_name" ON "user" ("name");
        """
    )
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.dropIndex("by_name")
      try await m.dropIndex("never_there", ifExists: true)
      try await m.createIndex("idx_user_name", on: "user", columns: ["name"])
      try await m.createIndex("idx_user_name", on: "user", columns: ["name"], ifNotExists: true)
      try await m.createIndex("uq_user_name_id", on: "user", columns: ["name", "id"], unique: true)
      try await m.createIndex("uq_user_id_name", on: "user", columns: ["id", "name"], unique: true, ifNotExists: true)
      try await m.dropTable("old")
      try await m.dropTable("never_there", ifExists: true)
    }

    #expect(
      step.body == [
        #"DROP INDEX "by_name""#,
        #"DROP INDEX IF EXISTS "never_there""#,
        #"CREATE INDEX "idx_user_name" ON "user" ("name")"#,
        #"CREATE INDEX IF NOT EXISTS "idx_user_name" ON "user" ("name")"#,
        #"CREATE UNIQUE INDEX "uq_user_name_id" ON "user" ("name", "id")"#,
        #"CREATE UNIQUE INDEX IF NOT EXISTS "uq_user_id_name" ON "user" ("id", "name")"#,
        #"DROP TABLE "old""#,
        #"DROP TABLE IF EXISTS "never_there""#,
      ]
    )
    #expect(try await MC.indexes(of: "user", on: db) == ["idx_user_name", "uq_user_name_id", "uq_user_id_name"])
    #expect(
      try await db.indexList("user").filter(\.unique).map(\.name).sorted() == [
        "uq_user_id_name", "uq_user_name_id",
      ]
    )
    #expect(try await Support.storedSQL("old", on: db) == nil)
    #expect(try await Support.storedSQL("idx_old_a", on: db) == nil)
  }

  @Test func dropOperationsWithoutIfExistsFailOnAMissingObject() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let table = try await MC.attempt(on: db) { m in try await m.dropTable("never_there") }
    #expect(try #require(table.sqliteMessage).contains("no such table"))
    let index = try await MC.attempt(on: db) { m in try await m.dropIndex("never_there") }
    #expect(try #require(index.sqliteMessage).contains("no such index"))
    let view = try await MC.attempt(on: db) { m in try await m.dropView("never_there") }
    #expect(try #require(view.sqliteMessage).contains("no such view"))
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  @Test func viewOperationsRender() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let created = try await MC.apply(on: db) { m in
      try await m.createView("v_names", sql: #"SELECT "name" FROM "user""#)
      try await m.createView("v_ids", sql: #"SELECT "id" FROM "user""#, ifNotExists: true)
      // A view of that name exists: nothing happens, whatever the text and the letter case (§6.18 rule 59).
      try await m.createView("V_IDS", sql: #"SELECT 1 AS "id""#, ifNotExists: true)
    }
    // `ifNotExists` looks for an object of the name first; that read is the only other statement.
    #expect(
      created.body.filter { !$0.hasPrefix("SELECT") } == [
        #"CREATE VIEW "v_names" AS SELECT "name" FROM "user""#,
        #"CREATE VIEW "v_ids" AS SELECT "id" FROM "user""#,
      ]
    )
    // Views outside `Schema` stay as the body left them.
    #expect(try await Support.names(ofType: "view", on: db) == ["v_names", "v_ids"])
    #expect(try await MC.rows(#"SELECT "name" FROM "v_names" ORDER BY 1"#, on: db) == ["Ada", "Plato"])

    let dropped = try await MC.apply(on: db) { m in
      // Set aside when the body started: `dropView` keeps it from being put back (§6.12 rule 44).
      try await m.dropView("v_names")
      try await m.dropView("never_there", ifExists: true)
      // Created by this body: an ordinary `DROP VIEW`.
      try await m.createView("v_scratch", sql: "SELECT 1 AS \"one\"")
      try await m.dropView("v_scratch")
    }
    #expect(dropped.body.filter { $0.hasPrefix("DROP VIEW") }.count == 5)
    #expect(dropped.body.contains(#"DROP VIEW IF EXISTS "never_there""#))
    #expect(dropped.body.contains(#"DROP VIEW "v_scratch""#))
    #expect(try await Support.names(ofType: "view", on: db) == ["v_ids"])
  }

  // MARK: Statements

  @Test func executeBindsInterpolatedValues() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    // Spliced into the text, this value would end the statement and drop the table.
    let hostile = #"x'); DROP TABLE "user"; --"#
    let id = 7
    let step = try await MC.apply(on: db) { m in
      try await m.execute(#"INSERT INTO "user" ("id", "name") VALUES (\#(id), \#(hostile))"#)
      try await m.execute(#"UPDATE "user" SET "name" = upper("name") WHERE "id" = \#(1)"#)
    }

    #expect(
      step.body == [
        #"INSERT INTO "user" ("id", "name") VALUES (?, ?)"#,
        #"UPDATE "user" SET "name" = upper("name") WHERE "id" = ?"#,
      ]
    )
    #expect(!step.recording.contains { $0.contains("DROP TABLE") || $0.contains("x')") })
    let rows = try await MC.rows(#"SELECT "id", "name" FROM "user" ORDER BY "id""#, columns: 2, on: db)
    #expect(rows == ["1|ADA", "2|Plato", "7|\(hostile)"])
  }

  @Test func executeScriptRunsEveryStatementAsWritten() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.executeScript(
        """
        CREATE TABLE "audit" ("text" TEXT NOT NULL) STRICT;
        CREATE TRIGGER "user_ai" AFTER INSERT ON "user" BEGIN
          INSERT INTO "audit" ("text") VALUES (NEW."name");
        END;
        INSERT INTO "user" ("name") VALUES ('Hypatia');
        """
      )
    }

    #expect(step.body.count == 3)
    #expect(step.body.first?.hasPrefix(#"CREATE TABLE "audit""#) == true)
    #expect(step.body.last?.contains(#"INSERT INTO "user" ("name") VALUES ('Hypatia')"#) == true)
    #expect(try await MC.rows(#"SELECT "text" FROM "audit""#, on: db) == ["Hypatia"])
    #expect(try await Support.names(ofType: "trigger", on: db) == ["user_ai"])
  }

  @Test func fetchReadsRowsDuringADataMigration() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let pairs = MCBox<[String]>([])
    let ids = MCBox<[Int]>([])
    let step = try await MC.apply(on: db) { m in
      let minimum = 0
      let rows = try await m.fetch(
        #"SELECT "id", "name" FROM "user" WHERE "id" > \#(minimum) ORDER BY "id""#,
        as: (Int, String).self
      )
      pairs.value = rows.map { "\($0.0):\($0.1)" }
      ids.value = try await m.fetch(#"SELECT "id" FROM "user" ORDER BY "id" DESC"#, as: Int.self)
      // What a data migration is for: a value computed in Swift from each row, bound back.
      for (id, name) in rows {
        try await m.execute(#"UPDATE "user" SET "name" = \#(String(name.reversed())) WHERE "id" = \#(id)"#)
      }
    }

    #expect(pairs.value == ["1:Ada", "2:Plato"])
    #expect(ids.value == [2, 1])
    #expect(step.body.first == #"SELECT "id", "name" FROM "user" WHERE "id" > ? ORDER BY "id""#)
    #expect(try await MC.rows(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["adA", "otalP"])
  }

  // MARK: AlterTable

  @Test func alterTableOperationsRender() async throws {
    let db = try await MC.database(
      Self.userSetup + """
        CREATE INDEX "idx_user_name" ON "user" ("name");
        CREATE TABLE "post" (
          "id" INTEGER PRIMARY KEY, "user_id" INTEGER NOT NULL, "obsolete" TEXT,
          FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
        ) STRICT;
        INSERT INTO "post" ("id", "user_id", "obsolete") VALUES (1, 1, 'x');
        """
    )
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.alterTable("user").addColumn("email", .text)
      try await m.alterTable("user").addColumn("visits", .integer, nullable: false, default: "0")
      try await m.alterTable("user").renameColumn("name", to: "full_name")
      try await m.alterTable("post").dropColumn("obsolete")
      try await m.alterTable("user").rename(to: "account")
    }

    // `addColumn` reads `tableList` before a column with a default (§6.15 rule 51); nothing else is read.
    #expect(
      step.body.filter { $0.hasPrefix("ALTER TABLE") } == [
        #"ALTER TABLE "user" ADD COLUMN "email" TEXT"#,
        #"ALTER TABLE "user" ADD COLUMN "visits" INTEGER NOT NULL DEFAULT 0"#,
        #"ALTER TABLE "user" RENAME COLUMN "name" TO "full_name""#,
        #"ALTER TABLE "post" DROP COLUMN "obsolete""#,
        #"ALTER TABLE "user" RENAME TO "account""#,
      ]
    )
    #expect(step.body.allSatisfy { $0.hasPrefix("ALTER TABLE") || $0.hasPrefix("SELECT") || $0.hasPrefix("PRAGMA") })

    // SQLite appended the columns and gave the rows that existed the default.
    #expect(try await db.tableInfo("account").map(\.name) == ["id", "full_name", "email", "visits"])
    let rows = try await MC.rows(
      #"SELECT "id", "full_name", "email", "visits" FROM "account" ORDER BY "id""#,
      columns: 4,
      on: db
    )
    #expect(rows == ["1|Ada|NULL|0", "2|Plato|NULL|0"])
    // `renameColumn` rewrote the index, and `rename(to:)` the child's `REFERENCES` clause: `legacy_alter_table` is
    // off in a body (§6.11 rule 41).
    #expect(
      try await Support.storedSQL("idx_user_name", on: db)
        == #"CREATE INDEX "idx_user_name" ON "account" ("full_name")"#
    )
    #expect(try await db.foreignKeyList("post").map(\.table) == ["account"])
    #expect(try await db.tableInfo("post").map(\.name) == ["id", "user_id"])
    try await db.exec(raw: #"INSERT INTO "post" ("user_id") VALUES (2)"#)
    #expect(try await db.foreignKeyCheck().isEmpty)
  }

  // MARK: rebuildTable, table options (§6.5 rule 30, step 2)

  /// A table that is neither `STRICT` nor `WITHOUT ROWID`, with rows.
  static let plainSetup = """
    CREATE TABLE "plain" ("id" INTEGER NOT NULL, "label" TEXT, PRIMARY KEY ("id"));
    INSERT INTO "plain" ("id", "label") VALUES (1, 'a'), (2, 'b');

    """

  /// Rebuilds `plain` with the given options, or with the defaults of `rebuildTable` when both are `nil`.
  static func rebuildPlain(strict: Bool?, withoutRowID: Bool?, on db: Database) async throws -> MC.Step {
    try await MC.apply(on: db) { m in
      let build: (inout TableBuilder) -> Void = { t in
        t.column("id", .text)
        t.column("label", .text, nullable: true)
        t.primaryKey("id")
      }
      let copying: [ColumnCopy] = [.expression(#"CAST("id" AS TEXT)"#, to: "id"), .column("label", to: "label")]
      switch (strict, withoutRowID) {
      case (nil, nil): try await m.rebuildTable("plain", build, copying: copying)
      case (let strict?, nil): try await m.rebuildTable("plain", strict: strict, build, copying: copying)
      case (nil, let withoutRowID?):
        try await m.rebuildTable("plain", withoutRowID: withoutRowID, build, copying: copying)
      case (let strict?, let withoutRowID?):
        try await m.rebuildTable("plain", strict: strict, withoutRowID: withoutRowID, build, copying: copying)
      }
    }
  }

  @Test(arguments: MigrationDSLTests.optionCases)
  func rebuildTableRendersTheOptionsOfTheCall(_ options: OptionCase) async throws {
    let db = try await MC.database(Self.plainSetup)
    defer { db.close() }
    let step = try await Self.rebuildPlain(strict: options.strict, withoutRowID: options.withoutRowID, on: db)

    #expect(
      step.body.first { $0.hasPrefix("CREATE TABLE") }
        == #"CREATE TABLE "plain_loom_new" ("id" TEXT NOT NULL, "label" TEXT, PRIMARY KEY ("id"))"# + options.suffix
    )
    let table = try #require(try await db.tableList().first { $0.name == "plain" })
    #expect(table.strict == (options.strict ?? true))
    #expect(table.withoutRowid == (options.withoutRowID ?? false))
    #expect(
      try await MC.rows(#"SELECT "id", "label" FROM "plain" ORDER BY "id""#, columns: 2, on: db) == [
        "1|a", "2|b",
      ]
    )
  }

  struct OptionCase: Sendable, CustomTestStringConvertible {
    var strict: Bool?
    var withoutRowID: Bool?
    var suffix: String
    var testDescription: String { suffix.isEmpty ? "no option" : suffix }
  }

  nonisolated static let optionCases = [
    OptionCase(strict: false, withoutRowID: nil, suffix: ""),
    OptionCase(strict: nil, withoutRowID: true, suffix: " WITHOUT ROWID, STRICT"),
    OptionCase(strict: false, withoutRowID: true, suffix: " WITHOUT ROWID"),
  ]

  @Test func tableThatWasNotStrictIsRebuiltStrictWithoutTheArgument() async throws {
    let db = try await MC.database(Self.plainSetup)
    defer { db.close() }
    let before = try #require(try await db.tableList().first { $0.name == "plain" })
    #expect(!before.strict)
    // The options of the old table are not read: the defaults of the call apply.
    let step = try await Self.rebuildPlain(strict: nil, withoutRowID: nil, on: db)

    #expect(
      step.body.first { $0.hasPrefix("CREATE TABLE") }
        == #"CREATE TABLE "plain_loom_new" ("id" TEXT NOT NULL, "label" TEXT, PRIMARY KEY ("id")) STRICT"#
    )
    let after = try #require(try await db.tableList().first { $0.name == "plain" })
    #expect(after.strict && !after.withoutRowid)
  }

  @Test func tableWithoutRowIDIsRebuiltAsARowidTableWithoutTheArgument() async throws {
    let db = try await MC.database(
      """
      CREATE TABLE "plain" ("id" INTEGER NOT NULL, "label" TEXT, PRIMARY KEY ("id")) WITHOUT ROWID, STRICT;
      INSERT INTO "plain" ("id", "label") VALUES (1, 'a'), (2, 'b');
      """
    )
    defer { db.close() }
    _ = try await Self.rebuildPlain(strict: nil, withoutRowID: nil, on: db)
    let after = try #require(try await db.tableList().first { $0.name == "plain" })
    #expect(after.strict && !after.withoutRowid)
  }
}
