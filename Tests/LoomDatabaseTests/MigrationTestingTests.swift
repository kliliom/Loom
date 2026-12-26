import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The model of the full-text example of `09` §5.3.
@Table("note")
struct MCNote {
  typealias RawID = Int
  var id: ID
  var title: String
  var body: String
}

/// A table the model declares without `STRICT`.
@Table("mc_relaxed", strict: false)
struct MCRelaxed {
  typealias RawID = Int
  var id: ID
  var label: String
}

/// `09-schema-and-migrations.md` §11, `MigrationTestingTests`: the helpers of §3.4 and the strict comparison of
/// §6.16 rule 56. A failing comparison is read through `MigrationTesting.migratedSchemaDifferences`, which
/// returns what `assertMigratedSchemaMatchesFresh` records.
@DatabaseActor
@Suite struct MigrationTestingTests {
  /// The differences of a replay from `initialSchema` alone.
  static func differences(_ migrator: Migrator, initialSchema: String) async throws -> [SchemaDifference] {
    let result = try await MigrationTesting.migratedSchemaDifferences(migrator, initialSchema: initialSchema)
    #expect(result.map(\.start) == [0])
    return try #require(result.first).differences
  }

  // MARK: database(applying:) and applyNext

  @Test(arguments: [0, 1, 2])
  func databaseIsInTheStateOfADeviceAfterTheFirstMigrations(count: Int) async throws {
    var migrator = Support.runningMigrator()
    // Neither the fresh-install path nor `seed` runs (§6.16 rule 53).
    migrator.seed = { _ in throw CancellationError() }
    let db = try await MigrationTesting.database(
      migrator: migrator,
      initialSchema: try Support.release1DDL(),
      applying: count
    )
    defer { db.close() }

    let names = ["001-create-attributes", "002-lowercase-attribute-keys"]
    #expect(try await Support.log(db) == [Migrator.baselineName] + names.prefix(count))
    let positions = try await MC.rows(#"SELECT "position" FROM "_loom_migrations" ORDER BY "position""#, on: db)
    #expect(positions == (-1..<count).map(String.init))
    #expect(try await db.getUserVersion() == Int32(count))
    // No view step: the view of `Schema` is not there, also when every migration is applied.
    #expect(try await Support.names(ofType: "view", on: db).isEmpty)
    let tables = try await Support.names(ofType: "table", on: db)
    #expect(tables.contains("attributes") == (count >= 1))
    #expect(tables.contains("user_file"))
    #expect(try await migrator.hasCompletedMigrations(db) == (count == 2))
    // A connection with the settings `open` applies (`10` §6.1 step 2), restored after the steps.
    #expect(try await db.getForeignKeys())
    #expect(try await db.getLegacyAlterTable() == false)
    let quoted = try await db.getDoubleQuotedStringLiterals()
    #expect(quoted.dml == false && quoted.ddl == false)
    #expect(try !db.isReadOnly)
  }

  @Test func applyNextAppliesExactlyTheNextMigrationToTheRowsOfTheTest() async throws {
    let migrator = Support.runningMigrator()
    let db = try await MigrationTesting.database(
      migrator: migrator,
      initialSchema: try Support.release1DDL(),
      applying: 1
    )
    defer { db.close() }
    // Rows in the schema of release 2, which "002" transforms.
    try await db.execScript(
      """
      INSERT INTO "user" ("id", "name") VALUES (1, 'Ada');
      INSERT INTO "file" ("id", "path") VALUES (x'0A', '/a');
      INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (x'01', 1, x'0A', 42, 2);
      INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (1, x'01', 'Colour', 'Red'), (2, x'01', 'SIZE', 'L');
      """
    )

    let (_, recording) = try await db.recordingExecutedSQL {
      try await MigrationTesting.applyNext(of: migrator, to: db)
    }

    #expect(
      try await MC.rows(#"SELECT "key", "value" FROM "attributes" ORDER BY "id""#, columns: 2, on: db) == [
        "colour|Red", "size|L",
      ]
    )
    #expect(
      try await Support.log(db) == [Migrator.baselineName, "001-create-attributes", "002-lowercase-attribute-keys"]
    )
    #expect(try await db.getUserVersion() == 2)
    // The migrator's own step and nothing else (rule 54): one exclusive transaction with the foreign-key check,
    // no view step.
    let statements = recording.map(normalizedSQL)
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    #expect(statements.contains { $0.contains("pragma_foreign_key_check") })
    #expect(statements.contains("PRAGMA user_version = 2"))
    #expect(!statements.contains { $0.contains("VIEW") })
    #expect(try await Support.names(ofType: "view", on: db).isEmpty)

    // Nothing is pending now: a further call applies nothing.
    let version = try await Support.schemaVersion(db)
    try await MigrationTesting.applyNext(of: migrator, to: db)
    #expect(try await Support.schemaVersion(db) == version)
    #expect(try await db.getUserVersion() == 2)
  }

  @Test func applyNextAppliesTheNumberOfMigrationsAsked() async throws {
    var migrator = Support.runningMigrator()
    migrator.migrations.append(
      Migration("003-rename") { m in try await m.alterTable("attributes").renameColumn("key", to: "label") }
    )
    let db = try await MigrationTesting.database(
      migrator: migrator,
      initialSchema: try Support.release1DDL(),
      applying: 0
    )
    defer { db.close() }
    try await MigrationTesting.applyNext(2, of: migrator, to: db)
    #expect(try await db.getUserVersion() == 2)
    #expect(try await db.tableInfo("attributes").map(\.name).contains("key"))
    try await MigrationTesting.applyNext(of: migrator, to: db)
    #expect(try await db.getUserVersion() == 3)
    #expect(try await db.tableInfo("attributes").map(\.name).contains("label"))
  }

  @Test func applyNextThrowsWhatMigrateThrows() async throws {
    // A failing step: `.migrationFailed` with the migration's name, rolled back (rule 54).
    let misspelt = Migration("002-lowercase-attribute-keys") { m in
      try await m.execute(#"UPDATE "attributes" SET "key" = lower("kee")"#)
    }
    let failing = Migrator(migrations: [Support.createAttributes, misspelt], schema: Support.runningSchema)
    let db = try await MigrationTesting.database(
      migrator: failing,
      initialSchema: try Support.release1DDL(),
      applying: 1
    )
    defer { db.close() }
    let error = await Support.error { try await MigrationTesting.applyNext(of: failing, to: db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "002-lowercase-attribute-keys")
    #expect(try #require((failure.underlying as? LoomError)?.message).contains("no such column"))
    #expect(try await Support.log(db) == [Migrator.baselineName, "001-create-attributes"])
    #expect(try await db.getForeignKeys())

    // The log must be a prefix of the list: the errors of §6.3 rule 16 otherwise.
    let renamed = Migrator(
      migrations: [Migration("001-other") { _ in }, Support.lowercaseAttributeKeys],
      schema: Support.runningSchema
    )
    let mismatch = await Support.error { try await MigrationTesting.applyNext(of: renamed, to: db) }
    guard case .migrationHistoryMismatch(let expected, let found)? = mismatch as? LoomORMError else {
      Issue.record("unexpected \(String(describing: mismatch))")
      return
    }
    #expect(expected == "001-other" && found == "001-create-attributes")
    let unknown = await Support.error {
      try await MigrationTesting.applyNext(of: Support.release1Migrator(), to: db)
    }
    guard case .unknownMigrations(let names)? = unknown as? LoomORMError else {
      Issue.record("unexpected \(String(describing: unknown))")
      return
    }
    #expect(names == ["001-create-attributes"])
  }

  // MARK: assertMigratedSchemaMatchesFresh on the worked example

  @Test func workedExampleMatchesAFreshInstall() async throws {
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(
      Support.runningMigrator(),
      initialSchema: try Support.release1DDL()
    )
    #expect(try await Self.differences(Support.runningMigrator(), initialSchema: try Support.release1DDL()).isEmpty)
  }

  @Test func migrationThatOmitsTheForeignKeyIndexFails() async throws {
    let withoutIndex = Migration("001-create-attributes") { m in
      try await m.createTable("attributes") { t in
        t.column("id", .integer)
        t.column("user_file_id", .blob)
        t.column("key", .text)
        t.column("value", .text)
        t.primaryKey("id")
        t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"], index: false)
      }
    }
    let migrator = Migrator(
      migrations: [withoutIndex, Support.lowercaseAttributeKeys],
      schema: Support.runningSchema
    )
    let differences = try await Self.differences(migrator, initialSchema: try Support.release1DDL())
    #expect(differences == [.missingIndex(table: "attributes", columns: ["user_file_id"], unique: false)])

    // The asserting form records the list as an issue of the test.
    let ddl = try Support.release1DDL()
    try await withKnownIssue {
      try await MigrationTesting.assertMigratedSchemaMatchesFresh(migrator, initialSchema: ddl)
    } matching: { issue in
      issue.description.contains("missingIndex") && issue.description.contains("initialSchema")
    }
  }

  // MARK: What validation accepts and the strict comparison does not (rule 56)

  /// `tag` of §5.1 as a migration builds it; `unique` says how the rule on `owner_id` and `label` is written.
  static func createTag(uniqueConstraint: Bool) -> Migration {
    Migration("001-create-tag") { m in
      try await m.createTable("tag") { t in
        t.column("id", .integer)
        t.column("owner_id", .integer)
        t.column("label", .text)
        t.column("created_at", .real)
        t.primaryKey("id")
        t.foreignKey(["owner_id"], references: "user", columns: ["id"])
        t.check(#"length("label") > 0"#)
        if uniqueConstraint {
          t.unique("owner_id", "label")
        } else {
          t.index("owner_id", "label", unique: true)
        }
        t.index("created_at")
      }
    }
  }

  @Test func tableLevelUniqueWhereTheModelHasAUniqueIndexFails() async throws {
    let schema = Schema(tables: [User.self, Tag.self])
    let initialSchema = try Schema(tables: [User.self]).renderDDL()
    let constraint = Migrator(migrations: [Self.createTag(uniqueConstraint: true)], schema: schema)
    let differences = try await Self.differences(constraint, initialSchema: initialSchema)

    // The fresh install has the index `uq_tag_owner_id_label`; the replay has a constraint in its place.
    #expect(differences.contains(.missingIndex(table: "tag", columns: ["owner_id", "label"], unique: true)))
    #expect(!differences.isEmpty && differences.allSatisfy { Self.table(of: $0) == "tag" })
    // The lenient comparison takes one for the other (§6.4 rule 25), which is why this is a test's job.
    let db = try await MigrationTesting.database(migrator: constraint, initialSchema: initialSchema, applying: 1)
    defer { db.close() }
    #expect(try await constraint.validateSchema(db).allSatisfy(\.isWarning))

    let index = Migrator(migrations: [Self.createTag(uniqueConstraint: false)], schema: schema)
    #expect(try await Self.differences(index, initialSchema: initialSchema).isEmpty)
  }

  /// The table a difference of the cases used here is about.
  static func table(of difference: SchemaDifference) -> String? {
    switch difference {
    case .missingIndex(let table, _, _), .extraIndex(let table, _), .indexDefinition(let table, _, _): return table
    case .missingTable(let table, _), .extraTable(let table): return table
    case .trigger(let table, _, _), .virtualTable(let table, _, _): return table
    default: return nil
    }
  }

  @Test func migrationThatOmitsAutoincrementFails() async throws {
    func migrator(autoincrement: Bool) -> Migrator {
      Migrator(
        migrations: [
          Migration("001-create-serial") { m in
            try await m.createTable("serial") { t in
              t.column("id", .integer)
              t.column("label", .text)
              t.primaryKey("id", autoincrement: autoincrement)
            }
          }
        ],
        schema: Schema(tables: [Serial.self])
      )
    }
    // An empty `initialSchema`: release 1 had no table.
    #expect(
      try await Self.differences(migrator(autoincrement: false), initialSchema: "") == [
        .autoincrement(table: "serial", expected: true)
      ]
    )
    #expect(try await Self.differences(migrator(autoincrement: true), initialSchema: "").isEmpty)
  }

  @Test func migrationThatLeavesATriggerBehindFails() async throws {
    var migrator = Support.runningMigrator()
    migrator.migrations.append(
      Migration("003-audit") { m in
        try await m.executeScript(
          """
          CREATE TRIGGER "attributes_bd" BEFORE DELETE ON "attributes" BEGIN
            SELECT raise(ABORT, 'attributes are kept');
          END;
          """
        )
      }
    )
    let differences = try await Self.differences(migrator, initialSchema: try Support.release1DDL())
    #expect(differences.count == 1)
    guard case .trigger(let table, let name, let detail)? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    // Matched by table and name; `detail` is text for the reader (§3.1).
    #expect(table == "attributes" && name == "attributes_bd")
    #expect(!detail.isEmpty)
  }

  // MARK: Table options of a rebuild (§6.5 rule 30, step 2)

  @Test func rebuildWithoutTheStrictOptionOfTheModelFails() async throws {
    func migrator(strict: Bool?) -> Migrator {
      Migrator(
        migrations: [
          Migration("001-rename-name") { m in
            let build: (inout TableBuilder) -> Void = { t in
              t.column("id", .integer)
              t.column("label", .text)
              t.primaryKey("id")
            }
            let copying: [ColumnCopy] = [.column("id", to: "id"), .column("name", to: "label")]
            if let strict {
              try await m.rebuildTable("mc_relaxed", strict: strict, build, copying: copying)
            } else {
              try await m.rebuildTable("mc_relaxed", build, copying: copying)
            }
          }
        ],
        schema: Schema(tables: [MCRelaxed.self])
      )
    }
    let initialSchema = #"CREATE TABLE "mc_relaxed" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL);"#
    #expect(
      try await Self.differences(migrator(strict: nil), initialSchema: initialSchema) == [
        .strict(table: "mc_relaxed", expected: false)
      ]
    )
    #expect(try await Self.differences(migrator(strict: false), initialSchema: initialSchema).isEmpty)
  }

  @Test func rebuildWithoutTheWithoutRowIDOptionOfTheModelFails() async throws {
    func migrator(withoutRowID: Bool?) -> Migrator {
      Migrator(
        migrations: [
          Migration("001-rename-memo") { m in
            let build: (inout TableBuilder) -> Void = { t in
              t.column("id", .integer)
              t.column("note", .text)
              t.primaryKey("id")
            }
            let copying: [ColumnCopy] = [.column("id", to: "id"), .column("memo", to: "note")]
            if let withoutRowID {
              try await m.rebuildTable("ledger", withoutRowID: withoutRowID, build, copying: copying)
            } else {
              try await m.rebuildTable("ledger", build, copying: copying)
            }
          }
        ],
        schema: Schema(tables: [Ledger.self])
      )
    }
    let initialSchema =
      #"CREATE TABLE "ledger" ("id" INTEGER PRIMARY KEY, "memo" TEXT NOT NULL) WITHOUT ROWID, STRICT;"#
    #expect(
      try await Self.differences(migrator(withoutRowID: nil), initialSchema: initialSchema) == [
        .withoutRowID(table: "ledger", expected: true)
      ]
    )
    #expect(try await Self.differences(migrator(withoutRowID: true), initialSchema: initialSchema).isEmpty)
  }

  // MARK: Everything the macros can declare (Requirement 3)

  /// Every table of §5.1 and `Coverage`, which adds `autoincrement`, defaults, a `unique` column, `index: false`,
  /// actions, an `@Column(index: true)` and a named `#Unique`.
  static let everySchema = Schema(
    tables: [
      User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Group.self, Membership.self, Tag.self,
      Coverage.self,
    ],
    views: [CustomerEvent.self]
  )

  static let createEverything = Migration("001-create-everything") { m in
    try await m.createTable("user") { t in
      t.column("id", .integer)
      t.column("name", .text)
      t.primaryKey("id")
    }
    try await m.createTable("file") { t in
      t.column("id", .blob)
      t.column("path", .text)
      t.primaryKey("id")
    }
    try await m.createTable("user_file") { t in
      t.column("id", .blob)
      t.column("user_id", .integer)
      t.column("file_id", .blob)
      t.column("size", .integer)
      t.column("count", .integer)
      t.primaryKey("id")
      t.foreignKey(["user_id"], references: "user", columns: ["id"])
      t.foreignKey(["file_id"], references: "file", columns: ["id"])
    }
    try await Support.createAttributes.body(m)
    try await m.createTable("audit_log") { t in
      t.column("id", .integer)
      t.column("created_at", .text, nullable: true, default: "(CURRENT_TIMESTAMP)")
      t.column("payload", .text)
      t.column("actor", .text)
      t.column("revision", .integer, default: "0")
      t.primaryKey("id")
    }
    try await m.createTable("group") { t in
      t.column("id", .integer)
      t.column("name", .text)
      t.primaryKey("id")
    }
    // A composite key: its index serves `user_id`, so only `group_id` gets one (§6.1 rule 6).
    try await m.createTable("membership") { t in
      t.column("user_id", .integer)
      t.column("group_id", .integer)
      t.column("role", .text)
      t.primaryKey("user_id", "group_id")
      t.foreignKey(["user_id"], references: "user", columns: ["id"])
      t.foreignKey(["group_id"], references: "group", columns: ["id"])
    }
    try await createTag(uniqueConstraint: false).body(m)
    try await m.createTable("coverage_item") { t in
      t.column("id", .integer)
      t.column("code", .text, unique: true)
      t.column("headline", .text)
      t.column("note", .text, nullable: true)
      t.column("quantity", .integer, default: "0")
      t.column("ratio", .real, default: "1.0")
      t.column("created_at", .text, nullable: true, default: "(CURRENT_TIMESTAMP)")
      t.column("owner_id", .integer, nullable: true)
      t.column("file_id", .blob)
      t.column("legacy_id", .integer, nullable: true)
      t.column("rank", .integer)
      t.column("score", .real)
      t.primaryKey("id", autoincrement: true)
      t.foreignKey(
        ["owner_id"],
        references: "user",
        columns: ["id"],
        onDelete: .setNull,
        onUpdate: .noAction,
        index: false
      )
      t.foreignKey(["file_id"], references: "file", columns: ["id"], onDelete: .cascade)
      t.foreignKey(["legacy_id"], references: "legacy_user", columns: ["pk"])
      t.check(#""quantity" >= 0"#)
      t.check(#"length("code") > 0"#)
      t.index("rank")
      t.index("score", "rank")
      t.index("headline", "note", unique: true, name: "uq_coverage_headline")
    }
  }

  @Test func tablesBuiltWithTableBuilderMatchAFreshInstall() async throws {
    let migrator = Migrator(migrations: [Self.createEverything], schema: Self.everySchema)
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(migrator, initialSchema: "")
    #expect(try await Self.differences(migrator, initialSchema: "").isEmpty)

    // Down to the statements: the replayed database holds the texts `renderDDL()` gives, token for token.
    let db = try await MigrationTesting.database(migrator: migrator, initialSchema: "", applying: 1)
    defer { db.close() }
    let stored = try await db.query(
      raw: """
        SELECT "sql" FROM "sqlite_schema" WHERE "sql" IS NOT NULL AND "name" NOT LIKE '\\_loom\\_%' ESCAPE '\\' \
        AND "name" NOT LIKE 'sqlite\\_%' ESCAPE '\\'
        """
    ) { stmt, index, _ in normalizedSQL(try String.column(of: stmt, at: &index)) }
    let rendered = try Schema(tables: Self.everySchema.tables).renderDDL()
      .components(separatedBy: "\n;\n").map(normalizedSQL).filter { !$0.isEmpty }
    #expect(Set(stored) == Set(rendered))
    #expect(stored.count == rendered.count)
  }

  // MARK: Schema objects that `Schema` cannot describe (§6.19 rule 60)

  /// `note` as release 1 created it.
  static func noteDDL() throws -> String { try Schema(tables: [MCNote.self]).renderDDL() }

  @Test func fullTextExamplePasses() async throws {
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(
      MCWorked.searchMigrator,
      initialSchema: try Self.noteDDL()
    )
    #expect(try await Self.differences(MCWorked.searchMigrator, initialSchema: try Self.noteDDL()).isEmpty)
  }

  @Test func fullTextMigrationIndexesTheRowsThatExist() async throws {
    // What belongs in the migration only: the `'rebuild'` of "007".
    let db = try await MigrationTesting.database(
      migrator: MCWorked.searchMigrator,
      initialSchema: try Self.noteDDL(),
      applying: 0
    )
    defer { db.close() }
    try await db.exec(
      raw: #"INSERT INTO "note" ("id", "title", "body") VALUES (1, 'Engine', 'analytical'), (2, 'Cave', 'shadows')"#
    )
    try await MigrationTesting.applyNext(of: MCWorked.searchMigrator, to: db)

    let match = #"SELECT "rowid" FROM "note_fts" WHERE "note_fts" MATCH 'shadows'"#
    #expect(try await MC.rows(match, on: db) == ["2"])
    // The triggers index what comes later.
    try await db.exec(raw: #"INSERT INTO "note" ("id", "title", "body") VALUES (3, 'Wall', 'more shadows')"#)
    try await db.exec(raw: #"DELETE FROM "note" WHERE "id" = 2"#)
    #expect(try await MC.rows(match, on: db) == ["3"])
    // Validation knows none of it: one warning for the virtual table, nothing for its shadow tables and triggers.
    #expect(try await MCWorked.searchMigrator.validateSchema(db) == [.extraTable("note_fts")])
  }

  @Test func fullTextExampleWithoutSeedFails() async throws {
    var migrator = MCWorked.searchMigrator
    migrator.seed = nil
    let differences = try await Self.differences(migrator, initialSchema: try Self.noteDDL())

    // §11 names `.missingTable("note_fts", presentAs: nil)` for this case. The fresh database is "expected"
    // (§6.16 rule 56), and without `seed` it is the fresh database that lacks the table, so the replayed one has
    // an extra table: the difference is `.extraTable`, and `.missingTable` is the reverse case below (§3.1: "a
    // virtual table present in one database only is `missingTable`, with `presentAs` `nil`, or `extraTable`").
    #expect(differences.contains(.extraTable("note_fts")))
    #expect(!differences.contains(.missingTable("note_fts", presentAs: nil)))
    // Everything else the migration alone created is reported too: the shadow tables, by name, and the triggers.
    let tables = differences.compactMap { difference -> String? in
      if case .extraTable(let name) = difference { return name }
      return nil
    }
    #expect(tables.sorted() == ["note_fts", "note_fts_config", "note_fts_data", "note_fts_docsize", "note_fts_idx"])
    let triggers = differences.compactMap { difference -> String? in
      if case .trigger("note", let name, _) = difference { return name }
      return nil
    }
    #expect(triggers.sorted() == ["note_ad", "note_ai", "note_au"])
    #expect(differences.count == tables.count + triggers.count)
  }

  @Test func fullTextExampleWithoutItsMigrationFails() async throws {
    // What `seed` creates and no migration: missing from every database that existed (§6.9 rule 35).
    var migrator = MCWorked.searchMigrator
    migrator.migrations = [Migration("007-note-search") { _ in }]
    let differences = try await Self.differences(migrator, initialSchema: try Self.noteDDL())

    #expect(differences.contains(.missingTable("note_fts", presentAs: nil)))
    let triggers = differences.compactMap { difference -> String? in
      if case .trigger("note", let name, _) = difference { return name }
      return nil
    }
    #expect(triggers.sorted() == ["note_ad", "note_ai", "note_au"])
  }

  @Test func fullTextExampleWhoseMigrationOmitsATriggerFails() async throws {
    var migrator = MCWorked.searchMigrator
    let statements = MCWorked.noteSearch.components(separatedBy: "CREATE TRIGGER \"note_au\"")
    let withoutUpdateTrigger = try #require(statements.count == 2 ? statements.first : nil)
    migrator.migrations = [
      Migration("007-note-search") { m in
        try await m.executeScript(withoutUpdateTrigger)
        try await m.execute(#"INSERT INTO "note_fts" ("note_fts") VALUES ('rebuild')"#)
      }
    ]
    let differences = try await Self.differences(migrator, initialSchema: try Self.noteDDL())
    #expect(differences.count == 1)
    guard case .trigger(let table, let name, _)? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    #expect(table == "note" && name == "note_au")
  }

  @Test func fullTextExampleWithTwoTextsFails() async throws {
    var migrator = MCWorked.searchMigrator
    // The seed was edited and the migration was not: another tokenizer.
    let edited = MCWorked.noteSearch.replacingOccurrences(
      of: "content_rowid='id'",
      with: "content_rowid='id', tokenize='porter'"
    )
    #expect(edited != MCWorked.noteSearch)
    migrator.seed = { db in try await db.execScript(edited) }
    let differences = try await Self.differences(migrator, initialSchema: try Self.noteDDL())

    #expect(differences.count == 1)
    guard case .virtualTable(let table, let expected, let actual)? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    #expect(table == "note_fts")
    // The fresh install is "expected".
    #expect(expected.contains("tokenize='porter'") && !actual.contains("tokenize"))
  }

  @Test func expressionIndexWithTwoExpressionsFails() async throws {
    func migrator(seedExpression: String) -> Migrator {
      var migrator = Migrator(
        migrations: [
          Migration("001-title-index") { m in
            try await m.execute(#"CREATE INDEX "idx_note_title_folded" ON "note" (lower("title"))"#)
          }
        ],
        schema: Schema(tables: [MCNote.self])
      )
      migrator.seed = { db in
        try await db.exec(raw: #"CREATE INDEX "idx_note_title_folded" ON "note" (\#(seedExpression)("title"))"#)
      }
      return migrator
    }
    let differences = try await Self.differences(migrator(seedExpression: "upper"), initialSchema: try Self.noteDDL())
    #expect(differences.count == 1)
    guard case .indexDefinition(let table, let name, let detail)? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    #expect(table == "note" && name == "idx_note_title_folded")
    #expect(!detail.isEmpty)
    // `pragma_index_xinfo` reports the same for both; only the text tells them apart.
    #expect(try await Self.differences(migrator(seedExpression: "lower"), initialSchema: try Self.noteDDL()).isEmpty)
  }

  // MARK: SQLite's own tables

  @Test func historyThatRemovesAutoincrementPasses() async throws {
    let migrator = Migrator(
      migrations: [
        Migration("001-plain-key") { m in
          try await m.rebuildTable(
            "group",
            { t in
              t.column("id", .integer)
              t.column("name", .text)
              t.primaryKey("id")
            },
            copying: [.column("id", to: "id"), .column("name", to: "name")]
          )
        }
      ],
      schema: Schema(tables: [Group.self])
    )
    let initialSchema = #"CREATE TABLE "group" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "name" TEXT NOT NULL) STRICT;"#
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(migrator, initialSchema: initialSchema)

    // `sqlite_sequence` outlives the last `AUTOINCREMENT` table and cannot be dropped: it is on the replayed side
    // only, and the comparison leaves SQLite's own tables out (rule 56).
    let replayed = try await MigrationTesting.database(migrator: migrator, initialSchema: initialSchema, applying: 1)
    defer { replayed.close() }
    #expect(try await Support.names(ofType: "table", on: replayed).contains("sqlite_sequence"))
    let fresh = try await Support.memory(migrator)
    defer { fresh.close() }
    #expect(try await !Support.names(ofType: "table", on: fresh).contains("sqlite_sequence"))
    let dropped = await Support.error { try await replayed.exec(raw: #"DROP TABLE "sqlite_sequence""#) }
    #expect(try #require((dropped as? LoomError)?.message).contains("may not be dropped"))
  }

  // MARK: laterSchemas

  @Test func laterSchemaIsReplayedFrom() async throws {
    let migrator = Support.runningMigrator()
    let release1 = try Support.release1DDL()
    // Release 2 declared one migration and created `attributes` by its own fresh-install path.
    let release2 = try Schema(tables: [User.self, File.self, UserFile.self, Attributes.self]).renderDDL()
    let release3 = try Support.runningSchema.renderDDL()

    try await MigrationTesting.assertMigratedSchemaMatchesFresh(
      migrator,
      initialSchema: release1,
      laterSchemas: [2: release3, 1: release2]
    )
    let passing = try await MigrationTesting.migratedSchemaDifferences(
      migrator,
      initialSchema: release1,
      laterSchemas: [2: release3, 1: release2]
    )
    #expect(passing.map(\.start) == [0, 1, 2])
    #expect(passing.allSatisfy { $0.differences.isEmpty })

    // A snapshot of release 2 that differs from what "001" builds: only the replay that starts from it fails.
    // Replayed from the start instead, "001" would fail with `table "attributes" already exists`.
    let drifted = release2.replacingOccurrences(of: #""value" TEXT NOT NULL"#, with: #""value" TEXT"#)
    #expect(drifted != release2)
    let failing = try await MigrationTesting.migratedSchemaDifferences(
      migrator,
      initialSchema: release1,
      laterSchemas: [1: drifted]
    )
    #expect(failing.map(\.start) == [0, 1])
    #expect(failing.first?.differences == [])
    #expect(
      failing.last?.differences == [
        .columnNullability(table: "attributes", column: "value", expectedNullable: false)
      ]
    )
    try await withKnownIssue {
      try await MigrationTesting.assertMigratedSchemaMatchesFresh(
        migrator,
        initialSchema: release1,
        laterSchemas: [1: drifted]
      )
    } matching: { issue in
      issue.description.contains("laterSchemas[1]")
    }
  }

  // MARK: assertNoPendingModelChanges

  /// Serialized, and one test for the whole sequence: `LOOM_UPDATE_SNAPSHOTS` belongs to the process.
  @DatabaseActor
  @Suite(.serialized) struct Snapshots {
    @Test func pendingModelChangeFailsUntilTheSnapshotIsUpdated() async throws {
      let variable = "LOOM_UPDATE_SNAPSHOTS"
      let previous = ProcessInfo.processInfo.environment[variable]
      unsetenv(variable)
      defer {
        if let previous {
          setenv(variable, previous, 1)
        } else {
          unsetenv(variable)
        }
      }
      let url = Support.temporaryURL("schema.sql")
      defer { Support.removeDirectory(of: url) }
      let release1 = Support.release1Migrator()
      let release3 = Support.runningMigrator()
      func snapshot() -> String? { try? String(contentsOf: url, encoding: .utf8) }

      // No snapshot yet: a failure, and no file is written.
      await withKnownIssue {
        try await MigrationTesting.assertNoPendingModelChanges(release1, snapshot: url)
      }
      #expect(snapshot() == nil)

      // Written with the variable set; the file is `renderDDL()` (§3.4).
      setenv(variable, "1", 1)
      try await MigrationTesting.assertNoPendingModelChanges(release1, snapshot: url)
      unsetenv(variable)
      #expect(try snapshot() == release1.schema.renderDDL())
      try await MigrationTesting.assertNoPendingModelChanges(release1, snapshot: url)

      // The model changed: a failure that prints the diff, and the file is left alone.
      try await withKnownIssue {
        try await MigrationTesting.assertNoPendingModelChanges(release3, snapshot: url)
      } matching: { issue in
        issue.description.contains(#"+ CREATE TABLE "attributes" ("#)
      }
      #expect(try snapshot() == release1.schema.renderDDL())
      // Any other value of the variable does not update.
      setenv(variable, "0", 1)
      await withKnownIssue {
        try await MigrationTesting.assertNoPendingModelChanges(release3, snapshot: url)
      }
      #expect(try snapshot() == release1.schema.renderDDL())

      // After the update it passes, and the snapshot is the `laterSchemas` entry of this release for free.
      setenv(variable, "1", 1)
      try await MigrationTesting.assertNoPendingModelChanges(release3, snapshot: url)
      unsetenv(variable)
      #expect(try snapshot() == release3.schema.renderDDL())
      try await MigrationTesting.assertNoPendingModelChanges(release3, snapshot: url)
      try await MigrationTesting.assertMigratedSchemaMatchesFresh(
        release3,
        initialSchema: try Support.release1DDL(),
        laterSchemas: [2: try #require(snapshot())]
      )
    }
  }
}
