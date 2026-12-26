import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `File` after "005" of `09` §5.3: `var ownerID: User.ID?` as its last property.
@Table("file")
struct MCOwnedFile {
  typealias RawID = UUID
  var id: ID
  var path: String
  var ownerID: User.ID?
}

/// `09-schema-and-migrations.md` §11, `MigrationDSLTests`: `addColumn(references:)` (§6.15 rule 52) and `dropColumn`
/// (§6.17 rule 58).
extension MigrationDSLTests {
  /// `user` and `file` as release 1 created them, with rows.
  static let fileSetup = """
    CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT;
    INSERT INTO "user" ("id", "name") VALUES (1, 'Ada'), (2, 'Plato');
    CREATE TABLE "file" ("id" BLOB NOT NULL, "path" TEXT NOT NULL, PRIMARY KEY ("id")) STRICT;
    INSERT INTO "file" ("id", "path") VALUES (x'0A', '/a'), (x'0B', '/b');

    """

  /// "005" of §5.3.
  static let fileOwner = Migration("005-file-owner") { m in
    try await m.alterTable("file").addColumn("owner_id", .integer, references: "user", column: "id")
  }

  static let ownedSchema = Schema(tables: [User.self, MCOwnedFile.self])

  // MARK: addColumn(references:)

  @Test func addColumnWithReferencesRendersTheClauseAndTheIndex() async throws {
    let db = try await MC.database(Self.fileSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db, Self.fileOwner.body)

    // Two statements: the clause inline on the column, then the index under the model's name (§6.1 rule 6).
    #expect(
      step.body == [
        """
        ALTER TABLE "file" ADD COLUMN "owner_id" INTEGER REFERENCES "user" ("id") \
        ON DELETE RESTRICT ON UPDATE CASCADE
        """,
        #"CREATE INDEX "idx_file_owner_id" ON "file" ("owner_id")"#,
      ]
    )
    #expect(try await MC.rows(#"SELECT "owner_id" FROM "file""#, on: db) == ["NULL", "NULL"])
    let key = try #require(try await db.foreignKeyList("file").first)
    #expect(key.from == "owner_id" && key.table == "user" && key.to == "id")
    #expect(key.onDelete == "RESTRICT" && key.onUpdate == "CASCADE")
  }

  @Test func addColumnWithReferencesRendersActionsDefaultAndIndexFalse() async throws {
    let db = try await MC.database(Self.fileSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.alterTable("file").addColumn(
        "owner_id",
        .integer,
        nullable: false,
        default: "1",
        references: "user",
        column: "id",
        onDelete: .setDefault,
        onUpdate: .noAction,
        index: false
      )
      try await m.alterTable("file").addColumn(
        "editor_id",
        .integer,
        references: "user",
        column: "id",
        onDelete: .setNull,
        onUpdate: .restrict
      )
    }

    // `tableList` is read for the column with a default (§6.15 rule 51); the other statements are these.
    #expect(
      step.body.filter { !$0.hasPrefix("SELECT") && !$0.hasPrefix("PRAGMA") } == [
        """
        ALTER TABLE "file" ADD COLUMN "owner_id" INTEGER NOT NULL DEFAULT 1 REFERENCES "user" ("id") \
        ON DELETE SET DEFAULT ON UPDATE NO ACTION
        """,
        """
        ALTER TABLE "file" ADD COLUMN "editor_id" INTEGER REFERENCES "user" ("id") \
        ON DELETE SET NULL ON UPDATE RESTRICT
        """,
        #"CREATE INDEX "idx_file_editor_id" ON "file" ("editor_id")"#,
      ]
    )
    // The rows that existed received the default, which names a parent row: the foreign-key check passed.
    #expect(
      try await MC.rows(#"SELECT "owner_id", "editor_id" FROM "file""#, columns: 2, on: db) == [
        "1|NULL", "1|NULL",
      ]
    )
    #expect(try await MC.indexes(of: "file", on: db) == ["idx_file_editor_id"])
  }

  @Test func addColumnWithReferencesAppliesTheRestrictionsOfThePlainForm() async throws {
    let db = try await MC.database(Self.fileSetup)
    defer { db.close() }
    let notNull = try await MC.attempt(on: db) { m in
      try await m.alterTable("file").addColumn("owner_id", .integer, nullable: false, references: "user", column: "id")
    }
    #expect(notNull.unsupported == Self.notNullMessage)
    let expression = try await MC.attempt(on: db) { m in
      try await m.alterTable("file").addColumn(
        "owner_id",
        .integer,
        default: "(1 + 1)",
        references: "user",
        column: "id"
      )
    }
    #expect(expression.unsupported == Self.literalMessage)
    let storageClass = try await MC.attempt(on: db) { m in
      try await m.alterTable("file").addColumn("owner_id", .integer, default: "'1'", references: "user", column: "id")
    }
    #expect(storageClass.unsupported == Self.storageClassMessage)
    for step in [notNull, expression, storageClass] {
      #expect(step.statements(startingWith: "ALTER TABLE").isEmpty)
      #expect(step.statements(startingWith: "CREATE INDEX").isEmpty)
    }
    #expect(try await db.tableInfo("file").map(\.name) == ["id", "path"])
  }

  @Test func columnAddedWithReferencesValidatesAgainstTheModel() async throws {
    let db = try await MC.database(Self.fileSetup)
    defer { db.close() }
    try await MC.apply(on: db, Self.fileOwner.body)

    // The stored text carries the constraint inline, where a fresh install writes a table constraint; the pragmas
    // and validation report the two alike (§6.15 rule 52). Not even a warning: the index has the model's name.
    let migrator = Migrator(migrations: [], schema: Self.ownedSchema)
    #expect(try await migrator.validateSchema(db).isEmpty)
    let stored = try #require(try await Support.storedSQL("file", on: db))
    #expect(stored.contains(#""owner_id" INTEGER REFERENCES "user" ("id")"#))
    #expect(try MCOwnedFile.schema.createTableSQL().contains(#"FOREIGN KEY ("owner_id") REFERENCES "user" ("id")"#))

    // The strict comparison with a fresh install of the model reports nothing either.
    let replay = Migrator(migrations: [Self.fileOwner], schema: Self.ownedSchema)
    let differences = try await MigrationTesting.migratedSchemaDifferences(
      replay,
      initialSchema: try Schema(tables: [User.self, File.self]).renderDDL()
    )
    #expect(differences.map(\.differences) == [[]])
  }

  @Test func defaultThatNamesNoParentRowFailsAtTheForeignKeyCheck() async throws {
    let db = try await MC.database(Self.fileSetup)
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in
      try await m.alterTable("file").addColumn("owner_id", .integer, default: "99", references: "user", column: "id")
    }

    // SQLite accepted the column, because a body runs with enforcement off; the check after the body found the
    // rows that received the default (§6.3 rule 17, step 5).
    #expect(step.statements(startingWith: "ALTER TABLE").count == 1)
    guard case .foreignKeyViolation(let message)? = step.underlying as? LoomORMError else {
      Issue.record("unexpected \(String(describing: step.error))")
      return
    }
    #expect(message == "foreign key check failed: 2 rows; (file, 1, user), (file, 2, user)")
    // Neither the column, nor its index, nor a log row remain.
    #expect(try await db.tableInfo("file").map(\.name) == ["id", "path"])
    #expect(try await MC.indexes(of: "file", on: db).isEmpty)
    #expect(try await Support.log(db) == [Migrator.baselineName])
    #expect(try await db.getForeignKeys())
  }

  // MARK: dropColumn

  /// `file` with `owner_id` as a fresh install of the model of "005" creates it: a table-level constraint.
  static let ownedFileSetup = """
    CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT;
    INSERT INTO "user" ("id", "name") VALUES (1, 'Ada'), (2, 'Plato');
    CREATE TABLE "file" (
      "id" BLOB NOT NULL, "path" TEXT NOT NULL, "owner_id" INTEGER, PRIMARY KEY ("id"),
      FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
    ) STRICT;
    INSERT INTO "file" ("id", "path", "owner_id") VALUES (x'0A', '/a', 1), (x'0B', '/b', NULL);

    """

  static let dropColumnMessage = "dropColumn: the column is part of a foreign key; use rebuildTable"

  /// `file` with `owner_id` as "005" leaves it on a database that existed, without the index, which would make
  /// SQLite refuse the drop for a reason of its own.
  static func upgradedFileDatabase() async throws -> Database {
    let db = try await MC.database(fileSetup)
    try await MC.apply(on: db) { m in
      try await m.alterTable("file").addColumn("owner_id", .integer, references: "user", column: "id", index: false)
    }
    return db
  }

  @Test(arguments: ["owner_id", "OWNER_ID", "Owner_Id"])
  func dropColumnRefusesAForeignKeyColumnOfATableConstraint(_ name: String) async throws {
    let db = try await MC.database(Self.ownedFileSetup)
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in try await m.alterTable("file").dropColumn(name) }

    #expect(step.unsupported == Self.dropColumnMessage)
    #expect(step.statements(startingWith: "ALTER TABLE").isEmpty)
    #expect((step.error as? LoomORMError)?.migrationFailure?.name == "step-1")
    #expect(try await db.tableInfo("file").map(\.name) == ["id", "path", "owner_id"])
  }

  @Test(arguments: ["owner_id", "OWNER_ID"], ["file", "FILE"])
  func dropColumnRefusesAForeignKeyColumnAddedWithReferences(_ name: String, table: String) async throws {
    let db = try await Self.upgradedFileDatabase()
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in try await m.alterTable(table).dropColumn(name) }

    // SQLite would drop this one: the refusal is what makes the two populations agree (rule 58).
    #expect(step.unsupported == Self.dropColumnMessage)
    #expect(step.statements(startingWith: "ALTER TABLE").isEmpty)
    #expect(try await db.tableInfo("file").map(\.name) == ["id", "path", "owner_id"])
  }

  @Test func rawDropColumnOfAForeignKeyColumnDependsOnHowTheKeyWasWritten() async throws {
    // The difference the check removes. Both databases report the same `foreignKeyList`.
    let fresh = try await MC.database(Self.ownedFileSetup)
    defer { fresh.close() }
    let upgraded = try await Self.upgradedFileDatabase()
    defer { upgraded.close() }
    func key(_ db: Database) async throws -> [String] {
      try await db.foreignKeyList("file").map { "\($0.from)>\($0.table).\($0.to ?? "")|\($0.onDelete)|\($0.onUpdate)" }
    }
    #expect(try await key(fresh) == key(upgraded))
    let drop: Migration.Body = { m in try await m.execute(#"ALTER TABLE "file" DROP COLUMN "owner_id""#) }

    // A table-level `FOREIGN KEY` constraint: SQLite refuses.
    let refused = try await MC.attempt(on: fresh, drop)
    let message = try #require(refused.sqliteMessage)
    #expect(message.contains("after drop column"))
    #expect(message.contains("in foreign key definition"))
    #expect(try await fresh.tableInfo("file").map(\.name) == ["id", "path", "owner_id"])

    // An inline `REFERENCES` clause: SQLite drops the column.
    let dropped = try await MC.attempt(on: upgraded, drop)
    #expect(dropped.error == nil)
    #expect(try await upgraded.tableInfo("file").map(\.name) == ["id", "path"])
    #expect(try await upgraded.foreignKeyList("file").isEmpty)
  }

  @Test func dropColumnDropsAColumnThatIsNoForeignKey() async throws {
    let db = try await MC.database(Self.ownedFileSetup)
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in try await m.alterTable("file").dropColumn("path") }

    // `foreignKeyList` is the one read before the `ALTER TABLE` (rule 58).
    #expect(step.body.last == #"ALTER TABLE "file" DROP COLUMN "path""#)
    #expect(step.body.count == 2)
    #expect(try await db.tableInfo("file").map(\.name) == ["id", "owner_id"])
    #expect(try await MC.rows(#"SELECT "owner_id" FROM "file" ORDER BY "id""#, on: db) == ["1", "NULL"])
  }

  /// A column SQLite refuses to drop, for a reason the two populations share (§3.3, §6.17 rule 58).
  struct PinnedRefusal: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var setup: String
    var column: String
  }

  nonisolated static let pinnedRefusals = [
    PinnedRefusal(
      testDescription: "an indexed column",
      setup: """
        CREATE TABLE "t" ("id" INTEGER PRIMARY KEY, "a" TEXT, "b" TEXT) STRICT;
        CREATE INDEX "idx_t_a" ON "t" ("a");
        INSERT INTO "t" ("id", "a", "b") VALUES (1, 'x', 'y');
        """,
      column: "a"
    ),
    PinnedRefusal(
      testDescription: "a column named in a CHECK",
      setup: """
        CREATE TABLE "t" ("id" INTEGER PRIMARY KEY, "a" TEXT, "b" TEXT, CHECK (length("a") > 0)) STRICT;
        INSERT INTO "t" ("id", "a", "b") VALUES (1, 'x', 'y');
        """,
      column: "a"
    ),
    PinnedRefusal(
      testDescription: "a UNIQUE column",
      setup: """
        CREATE TABLE "t" ("id" INTEGER PRIMARY KEY, "a" TEXT UNIQUE, "b" TEXT) STRICT;
        INSERT INTO "t" ("id", "a", "b") VALUES (1, 'x', 'y');
        """,
      column: "a"
    ),
    PinnedRefusal(
      testDescription: "the primary key",
      setup: """
        CREATE TABLE "t" ("id" INTEGER PRIMARY KEY, "a" TEXT, "b" TEXT) STRICT;
        INSERT INTO "t" ("id", "a", "b") VALUES (1, 'x', 'y');
        """,
      column: "id"
    ),
  ]

  @Test(arguments: MigrationDSLTests.pinnedRefusals)
  func dropColumnLeavesTheOtherRefusalsToSQLite(_ refusal: PinnedRefusal) async throws {
    let db = try await MC.database(refusal.setup)
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in try await m.alterTable("t").dropColumn(refusal.column) }

    // Not `addColumn`'s kind of refusal: the statement reached SQLite, which failed it.
    #expect(step.unsupported == nil)
    #expect((step.underlying as? LoomError)?.sqlite == .error)
    #expect((step.error as? LoomORMError)?.migrationFailure?.name == "step-1")
    #expect(try await db.tableInfo("t").map(\.name) == ["id", "a", "b"])
    #expect(try await MC.rows(#"SELECT "a" FROM "t""#, on: db) == ["x"])
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }
}
