import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `09-schema-and-migrations.md` §11, `RebuildTableTests`: the table rebuild of §6.5 on tables that hold rows.
@DatabaseActor
@Suite struct RebuildTableTests {
  /// `user` as release 1 shipped it, with two rows.
  static let userSetup = """
    CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT;
    INSERT INTO "user" ("id", "name") VALUES (1, 'Ada Lovelace'), (2, 'Plato');

    """

  /// The rebuild of "004" in §5.3, without its `UPDATE`.
  static func splitUserName(_ m: MigrationContext) async throws {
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
  }

  /// A rebuild of `user` that keeps `name` and adds a nullable `email`.
  static func addUserEmail(_ m: MigrationContext) async throws {
    try await m.rebuildTable(
      "user",
      { t in
        t.column("id", .integer)
        t.column("name", .text)
        t.column("email", .text, nullable: true)
        t.primaryKey("id")
      },
      copying: [.column("id", to: "id"), .column("name", to: "name")]
    )
  }

  // MARK: Copying

  @Test func dataIsCopiedWithTheMapping() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await Self.splitUserName(m)
      try await m.execute(
        #"""
        UPDATE "user" SET "first_name" = substr("last_name", 1, instr("last_name", ' ') - 1), \#
        "last_name" = substr("last_name", instr("last_name", ' ') + 1) WHERE instr("last_name", ' ') > 0
        """#
      )
    }

    // `name` went to `last_name`, `first_name` took its default, and the `UPDATE` of "004" split the two.
    let rows = try await MC.rows(
      #"SELECT "id", "first_name", "last_name" FROM "user" ORDER BY "id""#,
      columns: 3,
      on: db
    )
    #expect(rows == ["1|Ada|Lovelace", "2||Plato"])
    #expect(try await Support.log(db) == [Migrator.baselineName, "step-1"])

    // §5.4: the rebuild starts by remembering the table's indexes and triggers, and writes with exactly these
    // statements, in this order. The last one is the body's own `UPDATE`.
    let body = step.body
    #expect(
      body.first == """
        SELECT "type", "name", "sql" FROM "sqlite_schema" WHERE "tbl_name" = ? COLLATE NOCASE \
        AND "type" IN ('index', 'trigger') AND "sql" IS NOT NULL
        """
    )
    #expect(
      body.filter { !$0.hasPrefix("SELECT") }.dropLast() == [
        """
        CREATE TABLE "user_loom_new" ("id" INTEGER PRIMARY KEY, "first_name" TEXT NOT NULL DEFAULT '', \
        "last_name" TEXT NOT NULL DEFAULT '') STRICT
        """,
        #"INSERT INTO "user_loom_new" ("id", "last_name") SELECT "id", "name" FROM "user""#,
        #"DROP TABLE "user""#,
        "PRAGMA legacy_alter_table = 1",
        #"ALTER TABLE "user_loom_new" RENAME TO "user""#,
        "PRAGMA legacy_alter_table = 0",
        #"EXPLAIN INSERT INTO "user" DEFAULT VALUES"#,
        #"EXPLAIN UPDATE "user" SET "id" = "id", "first_name" = "first_name", "last_name" = "last_name""#,
        #"EXPLAIN DELETE FROM "user""#,
      ]
    )
    // No row of `sqlite_sequence` is read while that table does not exist (§5.4, step 3).
    #expect(!body.contains { $0.hasPrefix(#"SELECT "seq""#) })
    // Step 10 is the migrator's: the check runs after the body, and the step commits.
    #expect(step.recording.contains { $0.contains("pragma_foreign_key_check") })
    #expect(step.recording.last { $0.hasPrefix("COMMIT") || $0.hasPrefix("ROLLBACK") } == "COMMIT TRANSACTION")
  }

  /// "006" of §5.3: a `STRICT` table cannot change a column's type in place.
  @Test func expressionCopyChangesAColumnTypeInAStrictTable() async throws {
    let db = try await MC.database(
      Self.userSetup + """
        CREATE TABLE "file" ("id" BLOB NOT NULL, "path" TEXT NOT NULL, PRIMARY KEY ("id")) STRICT;
        INSERT INTO "file" ("id", "path") VALUES (x'0A', '/a'), (x'0B', '/b');
        CREATE TABLE "user_file" (
          "id" BLOB NOT NULL, "user_id" INTEGER NOT NULL, "file_id" BLOB NOT NULL, "size" TEXT NOT NULL,
          "count" INTEGER NOT NULL, PRIMARY KEY ("id"),
          FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
          FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
        ) STRICT;
        CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id");
        CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id");
        INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count")
          VALUES (x'01', 1, x'0A', '42', 2), (x'02', 2, x'0B', '7', 3);
        """
    )
    defer { db.close() }
    #expect(try await MC.rows(#"SELECT DISTINCT typeof("size") FROM "user_file""#, on: db) == ["text"])

    let step = try await MC.apply(on: db) { m in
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

    #expect(
      step.body.contains(
        """
        INSERT INTO "user_file_loom_new" ("id", "user_id", "file_id", "size", "count") \
        SELECT "id", "user_id", "file_id", CAST("size" AS INTEGER), "count" FROM "user_file"
        """
      )
    )
    let rows = try await MC.rows(
      #"SELECT hex("id"), "user_id", hex("file_id"), "size", typeof("size"), "count" FROM "user_file" ORDER BY "id""#,
      columns: 6,
      on: db
    )
    #expect(rows == ["01|1|0A|42|integer|2", "02|2|0B|7|integer|3"])
    let size = try #require(try await db.tableInfo("user_file").first { $0.name == "size" })
    #expect(size.type == "INTEGER")
    // The table is the one a fresh install of the model creates.
    let migrator = Migrator(migrations: [], schema: Support.release1Schema)
    #expect(try await migrator.validateSchema(db).isEmpty)
    // The indexes the builder derives for its foreign keys have the names of the remembered ones: each is created
    // once, by the builder (rule 30, steps 6 and 7).
    #expect(try await MC.indexes(of: "user_file", on: db) == ["idx_user_file_user_id", "idx_user_file_file_id"])
    #expect(step.body.filter { $0.hasPrefix("CREATE INDEX") }.count == 2)
  }

  // MARK: Indexes

  static let noteSetup =
    userSetup + """
      CREATE TABLE "note" (
        "id" INTEGER PRIMARY KEY, "user_id" INTEGER NOT NULL, "text" TEXT NOT NULL, "draft" TEXT,
        FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
      ) STRICT;
      INSERT INTO "note" ("id", "user_id", "text", "draft") VALUES (1, 1, 'engine', 'x'), (2, 2, 'cave', NULL);

      """

  /// A rebuild of `note` that drops `draft`.
  static func dropNoteDraft(_ m: MigrationContext) async throws {
    try await m.rebuildTable(
      "note",
      { t in
        t.column("id", .integer)
        t.column("user_id", .integer)
        t.column("text", .text)
        t.primaryKey("id")
        t.foreignKey(["user_id"], references: "user", columns: ["id"])
      },
      copying: [.column("id", to: "id"), .column("user_id", to: "user_id"), .column("text", to: "text")]
    )
  }

  @Test func builderIndexAndRememberedIndexOfTheSameNameDoNotCollide() async throws {
    // The remembered index has the name the builder derives for the foreign key and another definition. Replayed
    // after the builder's, it would fail with `index idx_note_user_id already exists`.
    let db = try await MC.database(
      Self.noteSetup + #"CREATE INDEX "idx_note_user_id" ON "note" ("user_id", "text");"#
    )
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in try await Self.dropNoteDraft(m) }

    #expect(try await MC.indexes(of: "note", on: db) == ["idx_note_user_id"])
    #expect(step.body.filter { $0.contains("INDEX") } == [#"CREATE INDEX "idx_note_user_id" ON "note" ("user_id")"#])
    #expect(try await db.indexInfo("idx_note_user_id").filter(\.key).map(\.name) == ["user_id"])
    #expect(try await Support.count("note", on: db) == 2)
  }

  @Test func rememberedIndexWithAnotherNameIsRecreated() async throws {
    // Two indexes no builder can declare; `by_text` also shows that the original text is replayed, not a rendering.
    let byText = #"CREATE UNIQUE INDEX "by_text" ON "note" ("text" COLLATE NOCASE) WHERE "text" <> ''"#
    let byUser = #"CREATE INDEX "by_user_and_text" ON "note" ("user_id", "text" DESC)"#
    let db = try await MC.database(Self.noteSetup + byText + ";\n" + byUser + ";\n")
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in try await Self.dropNoteDraft(m) }

    // The builder's index first (step 6), then the remembered ones in the order they were stored (step 7).
    #expect(
      step.body.filter { $0.contains("INDEX") } == [
        #"CREATE INDEX "idx_note_user_id" ON "note" ("user_id")"#, byText, byUser,
      ]
    )
    #expect(try await MC.indexes(of: "note", on: db) == ["idx_note_user_id", "by_text", "by_user_and_text"])
    #expect(try await Support.storedSQL("by_text", on: db) == byText)
    #expect(try await Support.storedSQL("by_user_and_text", on: db) == byUser)
    // The unique index is in force on the new table.
    let duplicate = await Support.error {
      try await db.exec(raw: #"INSERT INTO "note" ("user_id", "text") VALUES (1, 'ENGINE')"#)
    }
    #expect((duplicate as? LoomError)?.sqlite == .constraint)
  }

  @Test func rememberedIndexOverADroppedColumnFailsTheMigration() async throws {
    let db = try await MC.database(Self.noteSetup + #"CREATE INDEX "by_draft" ON "note" ("draft");"#)
    defer { db.close() }
    let before = try await MC.rows(#"SELECT "name", "sql" FROM "sqlite_schema" ORDER BY "rowid""#, columns: 2, on: db)
    let step = try await MC.attempt(on: db) { m in try await Self.dropNoteDraft(m) }

    // Double-quoted string literals are off (§6.11 rule 41): with SQLite's default the index would be created
    // over the text constant 'draft'.
    let failure = try #require((step.error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "step-1")
    let message = try #require(step.sqliteMessage)
    #expect(message.hasPrefix("no such column"))
    // The step rolled back: the schema and the rows are those of before, and the log has no row for it.
    #expect(step.recording.last { $0.hasPrefix("COMMIT") || $0.hasPrefix("ROLLBACK") } == "ROLLBACK TRANSACTION")
    let after = try await MC.rows(#"SELECT "name", "sql" FROM "sqlite_schema" ORDER BY "rowid""#, columns: 2, on: db)
    #expect(after == before)
    #expect(try await MC.rows(#"SELECT "draft" FROM "note" ORDER BY "id""#, on: db) == ["x", "NULL"])
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  // MARK: Triggers

  @Test func triggerThatReadsADroppedColumnFailsAtTheCompileCheck() async throws {
    let trigger = """
      CREATE TRIGGER "note_au" AFTER UPDATE ON "note" BEGIN
        INSERT INTO "history" ("text") VALUES (OLD."draft");
      END
      """
    let db = try await MC.database(
      Self.noteSetup + #"CREATE TABLE "history" ("text" TEXT) STRICT;"# + "\n" + trigger + ";\n"
    )
    defer { db.close() }
    let before = try await MC.rows(#"SELECT "name", "sql" FROM "sqlite_schema" ORDER BY "rowid""#, columns: 2, on: db)
    let step = try await MC.attempt(on: db) { m in try await Self.dropNoteDraft(m) }

    let failure = try #require((step.error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "step-1")
    #expect(try #require(step.sqliteMessage).contains("no such column"))
    // `CREATE TRIGGER` does not resolve the trigger's body, so the trigger was re-created (rule 30, step 7) and
    // the failure is that of the check (step 8): nothing ran after the trigger but `EXPLAIN` statements.
    let body = step.body
    let created = try #require(body.firstIndex { $0.hasPrefix("CREATE TRIGGER") })
    #expect(body[created] == normalizedSQL(trigger))
    #expect(body[(created + 1)...].allSatisfy { $0.hasPrefix("EXPLAIN") })
    // Nothing is committed and no row was touched.
    #expect(step.recording.last { $0.hasPrefix("COMMIT") || $0.hasPrefix("ROLLBACK") } == "ROLLBACK TRANSACTION")
    let after = try await MC.rows(#"SELECT "name", "sql" FROM "sqlite_schema" ORDER BY "rowid""#, columns: 2, on: db)
    #expect(after == before)
    #expect(try await MC.rows(#"SELECT "draft" FROM "note" ORDER BY "id""#, on: db) == ["x", "NULL"])
    #expect(try await Support.count("history", on: db) == 0)
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  @Test func triggerOfTheTableThatStillCompilesIsRecreated() async throws {
    let trigger = """
      CREATE TRIGGER "note_au" AFTER UPDATE ON "note" BEGIN
        INSERT INTO "history" ("text") VALUES (OLD."text");
      END
      """
    let db = try await MC.database(
      Self.noteSetup + #"CREATE TABLE "history" ("text" TEXT) STRICT;"# + "\n" + trigger + ";\n"
    )
    defer { db.close() }
    try await MC.apply(on: db) { m in try await Self.dropNoteDraft(m) }

    #expect(try await Support.storedSQL("note_au", on: db) == trigger)
    try await db.exec(raw: #"UPDATE "note" SET "text" = 'difference engine' WHERE "id" = 1"#)
    #expect(try await MC.rows(#"SELECT "text" FROM "history""#, on: db) == ["engine"])
  }

  @Test func triggerOnAnotherTableThatWritesToTheRebuiltTable() async throws {
    // With `legacy_alter_table` off, the final rename compiles every trigger of the schema and fails on this one,
    // which names the table that was just dropped (rule 30, step 5).
    let trigger = """
      CREATE TRIGGER "signup_ai" AFTER INSERT ON "signup" BEGIN
        INSERT INTO "user" ("name") VALUES (NEW."name");
      END
      """
    let db = try await MC.database(
      Self.userSetup + #"CREATE TABLE "signup" ("name" TEXT NOT NULL) STRICT;"# + "\n" + trigger + ";\n"
    )
    defer { db.close() }
    try await MC.apply(on: db) { m in try await Self.addUserEmail(m) }

    #expect(try await Support.storedSQL("signup_ai", on: db) == trigger)
    try await db.exec(raw: #"INSERT INTO "signup" ("name") VALUES ('Hypatia')"#)
    let rows = try await MC.rows(#"SELECT "id", "name", "email" FROM "user" ORDER BY "id""#, columns: 3, on: db)
    #expect(rows == ["1|Ada Lovelace|NULL", "2|Plato|NULL", "3|Hypatia|NULL"])
  }

  // MARK: Foreign keys

  @Test func childRowsOfARebuiltParentSurvive() async throws {
    let db = try await MC.database(
      Self.userSetup + """
        CREATE TABLE "post" (
          "id" INTEGER PRIMARY KEY, "user_id" INTEGER NOT NULL, "title" TEXT NOT NULL,
          FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE CASCADE ON UPDATE CASCADE
        ) STRICT;
        CREATE INDEX "idx_post_user_id" ON "post" ("user_id");
        INSERT INTO "post" ("id", "user_id", "title") VALUES (1, 1, 'notes'), (2, 1, 'sketch'), (3, 2, 'republic');
        """
    )
    defer { db.close() }
    // The connection enforces foreign keys, so without the migrator's `foreign_keys = 0` the `DROP TABLE` of the
    // rebuild would delete every child row (rule 31).
    #expect(try await db.getForeignKeys())
    let childText = try #require(try await Support.storedSQL("post", on: db))

    let step = try await MC.apply(on: db) { m in try await Self.addUserEmail(m) }

    #expect(
      try await MC.rows(#"SELECT "id", "user_id" FROM "post" ORDER BY "id""#, columns: 2, on: db) == [
        "1|1", "2|1", "3|2",
      ]
    )
    // The rename ran with `legacy_alter_table` on: nothing but the table's own row changed.
    #expect(try await Support.storedSQL("post", on: db) == childText)
    let keys = try await db.foreignKeyList("post")
    #expect(keys.map(\.table) == ["user"])
    // The foreign-key check of the step ran and passed, and enforcement is back.
    #expect(step.recording.contains { $0.contains("pragma_foreign_key_check") })
    #expect(try await db.foreignKeyCheck().isEmpty)
    #expect(try await db.getForeignKeys())
    try await db.exec(raw: #"INSERT INTO "post" ("user_id", "title") VALUES (2, 'laws')"#)
    let orphan = await Support.error {
      try await db.exec(raw: #"INSERT INTO "post" ("user_id", "title") VALUES (99, 'nobody')"#)
    }
    #expect((orphan as? LoomError)?.sqlite == .constraint)
    // The constraint acts on the rebuilt parent.
    try await db.exec(raw: #"DELETE FROM "user" WHERE "id" = 1"#)
    #expect(try await MC.rows(#"SELECT "id" FROM "post" ORDER BY "id""#, on: db) == ["3", "4"])
  }

  // MARK: Names (§6.18 rule 59)

  @Test func tableCreatedInAnotherCaseKeepsItsIndexes() async throws {
    let index = #"CREATE INDEX "idx_User_name" ON "User" ("name")"#
    let db = try await MC.database(
      """
      CREATE TABLE "User" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT;
      INSERT INTO "User" ("id", "name") VALUES (1, 'Ada Lovelace'), (2, 'Plato');
      \(index);
      """
    )
    defer { db.close() }
    // `tbl_name` holds `User`; a plain `=` with `user` remembers nothing and the index is lost (rule 30, step 1).
    try await MC.apply(on: db) { m in try await Self.addUserEmail(m) }

    #expect(try await MC.indexes(of: "user", on: db) == ["idx_User_name"])
    #expect(try await Support.storedSQL("idx_User_name", on: db) == index)
    #expect(try await Support.names(ofType: "table", on: db).contains("user"))
    #expect(try await MC.rows(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["Ada Lovelace", "Plato"])
  }

  @Test func rememberedIndexThatDiffersFromTheBuildersInCaseOnly() async throws {
    let db = try await MC.database(
      """
      CREATE TABLE "Ticket" (
        "id" INTEGER PRIMARY KEY, "parent_id" INTEGER, "title" TEXT NOT NULL,
        FOREIGN KEY ("parent_id") REFERENCES "Ticket" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
      ) STRICT;
      CREATE INDEX "idx_Ticket_parent_id" ON "Ticket" ("parent_id");
      INSERT INTO "Ticket" ("id", "parent_id", "title") VALUES (1, NULL, 'root'), (2, 1, 'leaf');
      """
    )
    defer { db.close() }
    // The builder derives `idx_ticket_parent_id`. Compared byte for byte, the remembered `idx_Ticket_parent_id`
    // looks free and its replay fails with `index idx_Ticket_parent_id already exists` (rule 30, step 7).
    let step = try await MC.attempt(on: db) { m in
      try await m.rebuildTable(
        "ticket",
        { t in
          t.column("id", .integer)
          t.column("parent_id", .integer, nullable: true)
          t.column("title", .text)
          t.primaryKey("id")
          t.foreignKey(["parent_id"], references: "ticket", columns: ["id"])
        },
        copying: [.column("id", to: "id"), .column("parent_id", to: "parent_id"), .column("title", to: "title")]
      )
    }

    #expect(step.error == nil)
    #expect(try await MC.indexes(of: "ticket", on: db) == ["idx_ticket_parent_id"])
    let indexes = try await db.indexList("ticket").filter { $0.origin == "c" }
    #expect(indexes.count == 1)
    #expect(
      try await MC.rows(#"SELECT "id", "parent_id" FROM "ticket" ORDER BY "id""#, columns: 2, on: db) == [
        "1|NULL", "2|1",
      ]
    )
  }

  // MARK: AUTOINCREMENT

  static let serialSetup = """
    CREATE TABLE "serial" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "label" TEXT NOT NULL) STRICT;
    INSERT INTO "serial" ("label") VALUES ('a'), ('b'), ('c');

    """

  /// A rebuild of `serial` that adds a nullable `note`.
  static func addSerialNote(autoincrement: Bool = true) -> Migration.Body {
    { m in
      try await m.rebuildTable(
        "serial",
        { t in
          t.column("id", .integer)
          t.column("label", .text)
          t.column("note", .text, nullable: true)
          t.primaryKey("id", autoincrement: autoincrement)
        },
        copying: [.column("id", to: "id"), .column("label", to: "label")]
      )
    }
  }

  @Test func deletedHighestIDIsNotHandedOutAgain() async throws {
    let db = try await MC.database(Self.serialSetup + #"DELETE FROM "serial" WHERE "id" = 3;"#)
    defer { db.close() }
    // The copy gives the new table the mark 2, the highest id it received (rule 30, step 9).
    let step = try await MC.apply(on: db, Self.addSerialNote())

    #expect(step.body.contains(#"SELECT "seq" FROM "sqlite_sequence" WHERE "name" = ? COLLATE NOCASE"#))
    #expect(try await MC.rows(#"SELECT "seq" FROM "sqlite_sequence" WHERE "name" = 'serial'"#, on: db) == ["3"])
    try await db.exec(raw: #"INSERT INTO "serial" ("label") VALUES ('d')"#)
    #expect(try await MC.rows(#"SELECT "id" FROM "serial" ORDER BY "id""#, on: db) == ["1", "2", "4"])
    #expect(try await MC.rows(#"SELECT count(*) FROM "sqlite_sequence" WHERE "name" = 'serial'"#, on: db) == ["1"])
  }

  @Test func deletedIDsAreNotHandedOutAgainWhenTheTableIsEmpty() async throws {
    let db = try await MC.database(Self.serialSetup + #"DELETE FROM "serial";"#)
    defer { db.close() }
    // The copy moves no row, so it creates no row in `sqlite_sequence`: the remembered one is inserted.
    try await MC.apply(on: db, Self.addSerialNote())

    #expect(try await MC.rows(#"SELECT "name", "seq" FROM "sqlite_sequence""#, columns: 2, on: db) == ["serial|3"])
    try await db.exec(raw: #"INSERT INTO "serial" ("label") VALUES ('d')"#)
    #expect(try await MC.rows(#"SELECT "id" FROM "serial""#, on: db) == ["4"])
  }

  @Test func higherMarkOfTheCopyIsKept() async throws {
    // The mark is the larger of the remembered value and the current one: a copy that maps the ids upwards leaves
    // a mark above the remembered 3, which is not lowered.
    let db = try await MC.database(Self.serialSetup)
    defer { db.close() }
    try await MC.apply(on: db) { m in
      try await m.rebuildTable(
        "serial",
        { t in
          t.column("id", .integer)
          t.column("label", .text)
          t.primaryKey("id", autoincrement: true)
        },
        copying: [.expression(#""id" + 100"#, to: "id"), .column("label", to: "label")]
      )
    }

    try await db.exec(raw: #"INSERT INTO "serial" ("label") VALUES ('d')"#)
    #expect(try await MC.rows(#"SELECT "id" FROM "serial" ORDER BY "id""#, on: db) == ["101", "102", "103", "104"])
  }

  // MARK: Settings

  @Test func legacyAlterTableIsOffAfterARenameThatFailed() async throws {
    let db = try await MC.database(Self.userSetup)
    defer { db.close() }
    // A table whose `CHECK` names no column, stored under SQLite's lenient reading of double-quoted tokens. It
    // accepts writes, and fails when `ALTER TABLE` compiles the schema again with the flags off (§6.11 rule 41):
    // that makes the final rename of any rebuild fail, after its `DROP TABLE` succeeded.
    try await db.setDoubleQuotedStringLiterals(dml: true, ddl: true)
    try await db.exec(raw: #"CREATE TABLE "lenient" ("a" TEXT, CHECK ("a" <> "nope")) STRICT"#)
    try await db.setDoubleQuotedStringLiterals(dml: false, ddl: false)
    try await db.exec(raw: #"INSERT INTO "lenient" ("a") VALUES ('x')"#)

    let inside = MCBox<Bool?>(nil)
    let step = try await MC.attempt(on: db) { m in
      do {
        try await Self.addUserEmail(m)
      } catch {
        // Read through the test's own reference, before the restore at the end of the run (rule 42).
        let value = try await db.getLegacyAlterTable()
        inside.value = value
        throw error
      }
    }

    let failure = try #require((step.error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "step-1")
    // The statement that failed is the rename: everything before it ran, and the setting was turned on for it and
    // off again (rule 30, step 5).
    let body = step.body
    #expect(body.contains(#"DROP TABLE "user""#))
    #expect(!body.contains { $0.hasPrefix("EXPLAIN") })
    let on = try #require(body.firstIndex(of: "PRAGMA legacy_alter_table = 1"))
    #expect(body[(on + 1)...].first { !$0.hasPrefix("ALTER TABLE") } == "PRAGMA legacy_alter_table = 0")
    #expect(!body[(on + 1)...].contains("PRAGMA legacy_alter_table = 1"))
    #expect(inside.value == false)
    #expect(try await db.getLegacyAlterTable() == false)
    // The rebuild rolled back with the step.
    #expect(try await MC.rows(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["Ada Lovelace", "Plato"])
    #expect(try await Support.storedSQL("user_loom_new", on: db) == nil)
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  @Test func temporaryNameLeftBySomethingElseFailsTheMigration() async throws {
    // Rule 30, step 2: a table named `<name>_loom_new` makes the `CREATE TABLE` fail, and the migration with it.
    let db = try await MC.database(Self.userSetup + #"CREATE TABLE "user_loom_new" ("x" TEXT) STRICT;"#)
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in try await Self.addUserEmail(m) }

    #expect(try #require(step.sqliteMessage).contains("already exists"))
    #expect(try await MC.rows(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["Ada Lovelace", "Plato"])
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }
}
