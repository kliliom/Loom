import Foundation
import Loom
import LoomCore
import LoomTesting
import Testing

// `09-schema-and-migrations.md` §11, `MigrationDSLTests`, "Isolation": this file is the test. It imports `Loom`
// as an application does, without `@testable`, and holds the declarations of §3.2 to §3.4 in use: every migration
// of §5.3 as the spec writes it, a nonisolated `async` function that awaits the migrator and the functions of
// `MigrationTesting`, and helpers that take the `MigrationContext`. It is checked by the full build in Swift 6
// language mode; `-typecheck` does not run the region checks. Without `@DatabaseActor` on `MigrationContext` and
// `AlterTable` the bodies below fail with
// `sending value of non-Sendable type '(inout TableBuilder) -> Void' risks causing data races` (§10).

/// The migrations of §5.3.
enum MCWorked {
  // MARK: The history of the running example

  static let migrator = Migrator(
    migrations: [
      Migration("001-create-attributes") { m in
        try await m.createTable("attributes") { t in
          t.column("id", .integer)
          t.column("user_file_id", .blob)
          t.column("key", .text)
          t.column("value", .text)
          t.primaryKey("id")
          // also creates idx_attributes_user_file_id
          t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"])
        }
        // The view "v_custom_data" is not created here: the migrator brings views to their
        // definitions after the last migration (§6.3 rule 19).
      },
      Migration("002-lowercase-attribute-keys") { m in
        try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)
      },
    ],
    schema: Schema(tables: [User.self, File.self, UserFile.self, Attributes.self], views: [CustomerEvent.self])
  )

  // MARK: Further shapes

  // Rename a column.
  static let renameAttributesKey = Migration("003-rename-attributes-key-to-label") { m in
    try await m.alterTable("attributes").renameColumn("key", to: "label")
  }

  // Split a column, which ALTER TABLE cannot do.
  static let splitUserName = Migration("004-split-user-name") { m in
    try await m.rebuildTable(
      "user",
      { t in
        t.column("id", .integer)
        t.column("first_name", .text, default: "''")
        t.column("last_name", .text, default: "''")
        t.primaryKey("id")
      },
      copying: [.column("id", to: "id"), .column("name", to: "last_name")]
    )
    try await m.execute(
      #"UPDATE "user" SET "first_name" = substr("last_name", 1, instr("last_name", ' ') - 1), "last_name" = substr("last_name", instr("last_name", ' ') + 1) WHERE instr("last_name", ' ') > 0"#
    )
  }

  // Add a relationship column.
  static let fileOwner = Migration("005-file-owner") { m in
    try await m.alterTable("file").addColumn("owner_id", .integer, references: "user", column: "id")
  }

  // Change a column's type, which needs a rebuild in a STRICT table.
  static let userFileSizeAsInteger = Migration("006-user-file-size-as-integer") { m in
    try await m.rebuildTable(
      "user_file",
      { t in
        t.column("id", .blob)
        t.column("user_id", .integer)
        t.column("file_id", .blob)
        t.column("size", .integer)
        t.column("count", .integer)
        t.primaryKey("id")
        t.foreignKey(["user_id"], references: "user", columns: ["id"])
        t.foreignKey(["file_id"], references: "file", columns: ["id"])
      },
      copying: [
        .column("id", to: "id"), .column("user_id", to: "user_id"), .column("file_id", to: "file_id"),
        .expression(#"CAST("size" AS INTEGER)"#, to: "size"), .column("count", to: "count"),
      ]
    )
  }

  // MARK: What `Schema` cannot describe, created twice with one text (§6.19 rule 60)

  static let noteSearch = #"""
    CREATE VIRTUAL TABLE "note_fts" USING fts5("title", "body", content='note', content_rowid='id');
    CREATE TRIGGER "note_ai" AFTER INSERT ON "note" BEGIN
      INSERT INTO "note_fts" ("rowid", "title", "body") VALUES (NEW."id", NEW."title", NEW."body");
    END;
    CREATE TRIGGER "note_ad" AFTER DELETE ON "note" BEGIN
      INSERT INTO "note_fts" ("note_fts", "rowid", "title", "body") VALUES ('delete', OLD."id", OLD."title", OLD."body");
    END;
    CREATE TRIGGER "note_au" AFTER UPDATE ON "note" BEGIN
      INSERT INTO "note_fts" ("note_fts", "rowid", "title", "body") VALUES ('delete', OLD."id", OLD."title", OLD."body");
      INSERT INTO "note_fts" ("rowid", "title", "body") VALUES (NEW."id", NEW."title", NEW."body");
    END;
    """#

  static let searchMigrator: Migrator = {
    var migrator = Migrator(
      migrations: [
        // Databases that exist: create the objects, then index the rows that are already there.
        Migration("007-note-search") { m in
          try await m.executeScript(noteSearch)
          try await m.execute(#"INSERT INTO "note_fts" ("note_fts") VALUES ('rebuild')"#)
        }
      ],
      schema: Schema(tables: [MCNote.self])
    )
    // Fresh installs: the same text. There are no rows yet; the triggers index what comes later.
    migrator.seed = { db in
      try await db.execScript(noteSearch)
    }
    return migrator
  }()

  // MARK: Helpers that take the context (§6.13 rule 47)

  /// Declared `@DatabaseActor`: called from a body, it stays on the actor.
  @DatabaseActor
  static func createLabels(_ m: MigrationContext) async throws {
    try await m.createTable("label") { t in
      t.column("id", .integer)
      t.column("text", .text)
      t.primaryKey("id")
    }
    try await m.alterTable("label").addColumn("colour", .text)
  }

  /// Declared `nonisolated(nonsending)`: it runs on the actor of the body that calls it.
  nonisolated(nonsending) static func fillLabels(_ m: MigrationContext, with texts: [String]) async throws -> Int {
    for text in texts {
      try await m.execute(#"INSERT INTO "label" ("text") VALUES (\#(text))"#)
    }
    return try await m.fetch(#"SELECT count(*) FROM "label""#, as: Int.self).first ?? 0
  }

  static let helperMigrator = Migrator(
    migrations: [
      Migration("001-labels") { m in
        try await createLabels(m)
        let count = try await fillLabels(m, with: ["a", "b", "c"])
        try await m.execute(#"UPDATE "label" SET "colour" = \#("of \(count)")"#)
      }
    ],
    schema: Schema(tables: [])
  )

  // MARK: From outside the actor

  /// What a nonisolated caller gets back: every result crosses the actor's boundary.
  struct Outcome: Sendable {
    var warnings: [SchemaDifference]
    var completed: Bool
    var replayedLog: [String]
    var labels: [String]
  }

  /// Nonisolated and `async`: it awaits the `Migrator` methods and the functions of `MigrationTesting` as it
  /// awaits any call on a `Database` (§3.4), and uses what they return.
  static func migrateFromOutsideTheActor(_ db: Database, initialSchema: String, snapshot: URL) async throws -> Outcome {
    try await migrator.migrate(db)
    let warnings = try await migrator.validateSchema(db)
    let completed = try await migrator.hasCompletedMigrations(db)

    let replayed = try await MigrationTesting.database(migrator: migrator, initialSchema: initialSchema, applying: 1)
    try await MigrationTesting.applyNext(of: migrator, to: replayed)
    let log = try await replayed.query(raw: #"SELECT "name" FROM "_loom_migrations" ORDER BY "position""#) {
      stmt,
      index,
      _ in
      try String.column(of: stmt, at: &index)
    }
    await replayed.close()
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(migrator, initialSchema: initialSchema)
    try await MigrationTesting.assertNoPendingModelChanges(migrator, snapshot: snapshot)

    let helped = try await MigrationTesting.database(migrator: helperMigrator, initialSchema: "", applying: 1)
    let labels = try await helped.query(raw: #"SELECT "text" || ' ' || "colour" FROM "label" ORDER BY "id""#) {
      stmt,
      index,
      _ in
      try String.column(of: stmt, at: &index)
    }
    await helped.close()
    return Outcome(warnings: warnings, completed: completed, replayedLog: log, labels: labels)
  }
}

extension MigrationDSLTests {
  @Test func nonisolatedCallerAwaitsTheMigratorAndTheTestHelpers() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("loom-isolation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let snapshot = directory.appendingPathComponent("schema.sql")
    try Data(try MCWorked.migrator.schema.renderDDL().utf8).write(to: snapshot)
    let initialSchema = try Schema(tables: [User.self, File.self, UserFile.self]).renderDDL()

    let db = try await Database.openInMemory(configuration: DatabaseConfiguration())
    defer { db.close() }
    let outcome = try await MCWorked.migrateFromOutsideTheActor(db, initialSchema: initialSchema, snapshot: snapshot)

    #expect(outcome.warnings.isEmpty)
    #expect(outcome.completed)
    #expect(outcome.replayedLog == [Migrator.baselineName, "001-create-attributes", "002-lowercase-attribute-keys"])
    // The two helpers ran inside the body of "001-labels", on its transaction.
    #expect(outcome.labels == ["a of 3", "b of 3", "c of 3"])
  }

  /// "003" to "006" of §5.3 on a database of release 3 that holds rows. `size` was shipped as an integer in the
  /// running example, so "006" casts integers; the mistake it repairs is in `RebuildTableTests`.
  @Test func furtherShapesOfTheWorkedMigrationsRun() async throws {
    var migrator = MCWorked.migrator
    migrator.migrations += [
      MCWorked.renameAttributesKey, MCWorked.splitUserName, MCWorked.fileOwner, MCWorked.userFileSizeAsInteger,
    ]
    let initialSchema = try Schema(tables: [User.self, File.self, UserFile.self]).renderDDL()
    let db = try await MigrationTesting.database(migrator: migrator, initialSchema: initialSchema, applying: 2)
    defer { db.close() }
    try await db.execScript(
      """
      INSERT INTO "user" ("id", "name") VALUES (1, 'Ada Lovelace'), (2, 'Plato');
      INSERT INTO "file" ("id", "path") VALUES (x'0A', '/a');
      INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (x'01', 1, x'0A', 42, 2);
      INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (7, x'01', 'colour', 'red');
      """
    )
    try await MigrationTesting.applyNext(4, of: migrator, to: db)

    #expect(try await migrator.hasCompletedMigrations(db))
    #expect(try await db.getUserVersion() == 6)
    #expect(try await MC.rows(#"SELECT "label", "value" FROM "attributes""#, columns: 2, on: db) == ["colour|red"])
    let users = try await MC.rows(
      #"SELECT "id", "first_name", "last_name" FROM "user" ORDER BY "id""#,
      columns: 3,
      on: db
    )
    #expect(users == ["1|Ada|Lovelace", "2||Plato"])
    #expect(try await MC.rows(#"SELECT "owner_id" FROM "file""#, on: db) == ["NULL"])
    #expect(try await MC.indexes(of: "file", on: db) == ["idx_file_owner_id"])
    #expect(try await MC.rows(#"SELECT "size", typeof("size") FROM "user_file""#, columns: 2, on: db) == ["42|integer"])
    #expect(try await db.foreignKeyCheck().isEmpty)
  }
}
