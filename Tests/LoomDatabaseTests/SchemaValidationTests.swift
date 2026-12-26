import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - Models

@Table("mb_owner")
struct MBOwner {
  typealias RawID = Int
  var id: ID
  var name: String
}

/// One of everything `validateSchema` compares: a foreign key with its derived index, a `unique` column, a column
/// with former names, a default, a nullable column with a declared index, and a check.
@Table("mb_item", checks: [#""quantity" >= 0"#])
struct MBItem {
  typealias RawID = Int
  var id: ID
  var ownerID: MBOwner.ID
  @Column(unique: true) var code: String
  @Column("headline", formerly: ["caption", "title"]) var title: String
  @Column(default: .value(0)) var quantity: Int
  var note: String?

  #Index<MBItem>(\.note)
}

/// Two one-column foreign keys to one parent, the first with `ON DELETE CASCADE`.
@Table("mb_pair")
struct MBPair {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .cascade) var firstID: MBOwner.ID
  var secondID: MBOwner.ID
}

@Table("mb_serial")
struct MBSerial {
  typealias RawID = Int
  @Column(autoincrement: true) var id: ID
  var label: String
}

@Table("audit_log", formerly: ["log", "AUDIT"])
struct MBAuditTwoNames {
  typealias RawID = Int
  var id: ID
  var actor: String
}

@Table("audit_log", formerly: ["AUDIT"])
struct MBAuditUpperName {
  typealias RawID = Int
  var id: ID
  var actor: String
}

@Table("é")
struct MBAccented {
  typealias RawID = Int
  var id: ID
  var name: String
}

@View("v_mb_owner_names")
struct MBOwnerNames {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "mb_owner""#)
}

// MARK: - Hand-written DDL

/// The DDL of `mb_owner` and `mb_item` as the models render it, one piece per column and constraint, so that a
/// test replaces the one piece it is about.
private struct ItemDDL {
  static let owner = #"CREATE TABLE "mb_owner" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#

  var id = #""id" INTEGER PRIMARY KEY"#
  var owner = #""owner_id" INTEGER NOT NULL"#
  var code = #""code" TEXT NOT NULL UNIQUE"#
  var headline: String? = #""headline" TEXT NOT NULL"#
  var quantity = #""quantity" INTEGER NOT NULL DEFAULT 0"#
  var note = #""note" TEXT"#
  var extraColumns: [String] = []
  var foreignKeys = [
    #"FOREIGN KEY ("owner_id") REFERENCES "mb_owner" ("id") ON DELETE RESTRICT ON UPDATE CASCADE"#
  ]
  var checks = [#"CHECK ("quantity" >= 0)"#]
  var constraints: [String] = []
  var options = " STRICT"
  var noteIndex: String? = #"CREATE INDEX "idx_mb_item_note" ON "mb_item" ("note")"#
  var ownerIndex: String? = #"CREATE INDEX "idx_mb_item_owner_id" ON "mb_item" ("owner_id")"#
  var extraStatements: [String] = []

  var statements: [String] {
    let columns = [id, owner, code, headline, quantity, note].compactMap { $0 } + extraColumns
    let body = (columns + foreignKeys + checks + constraints).joined(separator: ", ")
    return [Self.owner, "CREATE TABLE \"mb_item\" (\(body))\(options)"]
      + [noteIndex, ownerIndex].compactMap { $0 } + extraStatements
  }
}

/// What `validateSchema` did: the differences it threw, or the warnings it returned.
private struct Outcome {
  var errors: [SchemaDifference] = []
  var warnings: [SchemaDifference] = []
}

@DatabaseActor
private enum Fixture {
  static let itemSchema = Schema(tables: [MBOwner.self, MBItem.self])
  static let pairSchema = Schema(tables: [MBOwner.self, MBPair.self])
  static let item = "mb_item"

  static let pairColumns =
    #""id" INTEGER PRIMARY KEY, "first_id" INTEGER NOT NULL, "second_id" INTEGER NOT NULL"#
  static let pairFirst =
    #"FOREIGN KEY ("first_id") REFERENCES "mb_owner" ("id") ON DELETE CASCADE ON UPDATE CASCADE"#
  static let pairSecond =
    #"FOREIGN KEY ("second_id") REFERENCES "mb_owner" ("id") ON DELETE RESTRICT ON UPDATE CASCADE"#

  /// `mb_owner`, and `mb_pair` with the given foreign-key clauses and both derived indexes.
  static func pairStatements(_ foreignKeys: [String]) -> [String] {
    [
      ItemDDL.owner,
      "CREATE TABLE \"mb_pair\" (\(([pairColumns] + foreignKeys).joined(separator: ", "))) STRICT",
      #"CREATE INDEX "idx_mb_pair_first_id" ON "mb_pair" ("first_id")"#,
      #"CREATE INDEX "idx_mb_pair_second_id" ON "mb_pair" ("second_id")"#,
    ]
  }

  static let auditLog = """
    CREATE TABLE "audit_log" ("id" INTEGER PRIMARY KEY, "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP), \
    "payload" TEXT NOT NULL, "actor" TEXT NOT NULL, "revision" INTEGER NOT NULL DEFAULT 0) STRICT
    """

  /// The name a `CREATE INDEX "name" …` statement gives its index.
  static func indexName(of statement: String?) async throws -> String? {
    guard let statement else { return nil }
    let parts = statement.split(separator: "\"", omittingEmptySubsequences: false)
    return parts.count > 1 ? String(parts[1]) : nil
  }

  /// A database Loom manages (a log with its baseline row) whose objects are `statements`.
  static func database(_ statements: [String]) async throws -> Database {
    let db = try await Support.memory()
    for statement in statements {
      try await db.exec(raw: statement)
    }
    try await Migrator(migrations: [], schema: Schema(tables: []))._recordApplied(0, on: db)
    return db
  }

  static func validate(_ db: Database, against schema: Schema) async throws -> Outcome {
    do {
      return Outcome(warnings: try await Migrator(migrations: [], schema: schema).validateSchema(db))
    } catch let error as LoomORMError {
      guard let differences = error.schemaDifferences else { throw error }
      return Outcome(errors: differences)
    }
  }

  /// Creates `statements`, validates against `schema`, and closes the database.
  static func outcome(of statements: [String], against schema: Schema) async throws -> Outcome {
    let db = try await database(statements)
    defer { db.close() }
    return try await validate(db, against: schema)
  }

  static func outcome(of item: ItemDDL) async throws -> Outcome {
    try await outcome(of: item.statements, against: itemSchema)
  }

  /// Every difference, warnings included also when there are errors. `validateSchema` throws the errors alone, so
  /// a case that says "and no `.extraTable` as well" reads the comparison underneath it.
  static func everyDifference(of statements: [String], against schema: Schema) async throws -> [SchemaDifference] {
    let db = try await database(statements)
    defer { db.close() }
    return try await db.read { db in
      try await SchemaComparison.differences(between: schema, and: db, includingViews: true)
    }
  }
}

extension SchemaDifference {
  /// The table of a `.foreignKey` difference; its `detail` is never compared (`09` §3.1).
  fileprivate var foreignKeyTable: String? {
    if case .foreignKey(let table, _) = self { return table }
    return nil
  }

  fileprivate var indexDefinition: (table: String, name: String)? {
    if case .indexDefinition(let table, let name, _) = self { return (table, name) }
    return nil
  }

  fileprivate var detail: String? {
    switch self {
    case .foreignKey(_, let detail), .indexDefinition(_, _, let detail), .trigger(_, _, let detail): return detail
    default: return nil
    }
  }
}

// MARK: - Suite

/// `09-schema-and-migrations.md` §11, `SchemaValidationTests`: `validateSchema` (§6.4) and the DEBUG checks of
/// `migrate` (§6.3 rule 21).
@DatabaseActor
@Suite struct SchemaValidationTests {
  // MARK: The baseline

  /// The hand-written DDL every other case alters in one place is what the models describe.
  @Test func handWrittenTablesValidateWithoutADifference() async throws {
    let outcome = try await Fixture.outcome(of: ItemDDL())
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])

    let pair = try await Fixture.outcome(
      of: Fixture.pairStatements([Fixture.pairFirst, Fixture.pairSecond]),
      against: Fixture.pairSchema
    )
    #expect(pair.errors == [])
    #expect(pair.warnings == [])
  }

  // MARK: Tables

  /// §6.4 rule 24: a table that is not there is one difference, and nothing else is compared for it.
  @Test func missingTable() async throws {
    let outcome = try await Fixture.outcome(of: [ItemDDL.owner], against: Fixture.itemSchema)
    #expect(outcome.errors == [.missingTable("mb_item", presentAs: nil)])
  }

  /// §6.4 rule 27: a table outside `Schema` is a warning; `_loom_*` and `sqlite_*` are not reported.
  @Test func extraTableIsAWarning() async throws {
    var ddl = ItemDDL()
    ddl.extraStatements = [
      #"CREATE TABLE "mb_other" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "x" TEXT)"#,
      #"INSERT INTO "mb_other" ("x") VALUES ('row')"#,
      #"CREATE TABLE "_loom_private" ("x" TEXT)"#,
    ]
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    // `sqlite_sequence` exists now, next to the log.
    #expect(try await Support.names(ofType: "table", on: db).contains("sqlite_sequence"))
    let outcome = try await Fixture.validate(db, against: Fixture.itemSchema)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraTable("mb_other")])
  }

  @Test func strictOption() async throws {
    var ddl = ItemDDL()
    ddl.options = ""
    #expect(try await Fixture.outcome(of: ddl).errors == [.strict(table: Fixture.item, expected: true)])

    // The reverse: `Loose` is declared `strict: false, withoutRowID: true`.
    let loose = try await Fixture.outcome(
      of: [#"CREATE TABLE "loose" ("id" INTEGER PRIMARY KEY, "raw" ANY NOT NULL, "label" TEXT) STRICT"#],
      against: Schema(tables: [Loose.self])
    )
    #expect(loose.errors.contains(.strict(table: "loose", expected: false)))
    #expect(loose.errors.contains(.withoutRowID(table: "loose", expected: true)))
  }

  @Test func withoutRowIDOption() async throws {
    var ddl = ItemDDL()
    ddl.options = " WITHOUT ROWID, STRICT"
    #expect(try await Fixture.outcome(of: ddl).errors == [.withoutRowID(table: Fixture.item, expected: false)])
  }

  // MARK: Columns

  @Test func missingColumn() async throws {
    var ddl = ItemDDL()
    ddl.headline = nil
    #expect(
      try await Fixture.outcome(of: ddl).errors
        == [.missingColumn(table: Fixture.item, column: "headline", presentAs: nil)]
    )
  }

  /// §6.4 rule 27: the column found under a former name is the one the model describes, so it is not an extra
  /// column as well.
  @Test func pendingColumnRename() async throws {
    var ddl = ItemDDL()
    ddl.headline = #""title" TEXT NOT NULL"#
    let expected = SchemaDifference.missingColumn(table: Fixture.item, column: "headline", presentAs: "title")
    #expect(try await Fixture.outcome(of: ddl).errors == [expected])
    #expect(try await Fixture.everyDifference(of: ddl.statements, against: Fixture.itemSchema) == [expected])
  }

  /// §6.4 rule 27: with several former names present the first in the order of `formerNames` is reported, in the
  /// model's spelling; the column under the other entry is an extra one.
  @Test func pendingColumnRenameWithTwoFormerNamesPresent() async throws {
    var ddl = ItemDDL()
    ddl.headline = #""TITLE" TEXT NOT NULL"#
    ddl.extraColumns = [#""Caption" TEXT"#]
    let all = try await Fixture.everyDifference(of: ddl.statements, against: Fixture.itemSchema)
    #expect(
      Set(all) == [
        .missingColumn(table: Fixture.item, column: "headline", presentAs: "caption"),
        .extraColumn(table: Fixture.item, column: "TITLE"),
      ]
    )
    #expect(all.count == 2)
  }

  /// §6.4 rule 27: a former name is only looked for when the current name is missing.
  @Test func formerColumnNextToTheCurrentOneIsAnExtraColumn() async throws {
    var ddl = ItemDDL()
    ddl.extraColumns = [#""title" TEXT"#]
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraColumn(table: Fixture.item, column: "title")])
  }

  @Test func extraColumnIsAWarning() async throws {
    var ddl = ItemDDL()
    ddl.extraColumns = [#""mood" TEXT"#]
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraColumn(table: Fixture.item, column: "mood")])
  }

  @Test func columnType() async throws {
    var ddl = ItemDDL()
    ddl.quantity = #""quantity" REAL NOT NULL DEFAULT 0"#
    #expect(
      try await Fixture.outcome(of: ddl).errors
        == [.columnType(table: Fixture.item, column: "quantity", expected: .integer, actual: "REAL")]
    )
  }

  @Test func columnNullability() async throws {
    var notNull = ItemDDL()
    notNull.note = #""note" TEXT NOT NULL"#
    #expect(
      try await Fixture.outcome(of: notNull).errors
        == [.columnNullability(table: Fixture.item, column: "note", expectedNullable: true)]
    )

    var nullable = ItemDDL()
    nullable.headline = #""headline" TEXT"#
    #expect(
      try await Fixture.outcome(of: nullable).errors
        == [.columnNullability(table: Fixture.item, column: "headline", expectedNullable: false)]
    )
  }

  /// §6.4 rule 26: defaults are compared per column, as text.
  @Test func columnDefault() async throws {
    var none = ItemDDL()
    none.quantity = #""quantity" INTEGER NOT NULL"#
    #expect(
      try await Fixture.outcome(of: none).errors
        == [.columnDefault(table: Fixture.item, column: "quantity", expected: "0", actual: nil)]
    )

    var other = ItemDDL()
    other.quantity = #""quantity" INTEGER NOT NULL DEFAULT 1"#
    #expect(
      try await Fixture.outcome(of: other).errors
        == [.columnDefault(table: Fixture.item, column: "quantity", expected: "0", actual: "1")]
    )

    // `0` and `FALSE` are two defaults although SQLite stores the same value for both.
    var keyword = ItemDDL()
    keyword.quantity = #""quantity" INTEGER NOT NULL DEFAULT FALSE"#
    #expect(
      try await Fixture.outcome(of: keyword).errors
        == [.columnDefault(table: Fixture.item, column: "quantity", expected: "0", actual: "FALSE")]
    )

    var undeclared = ItemDDL()
    undeclared.note = #""note" TEXT DEFAULT 'x'"#
    #expect(
      try await Fixture.outcome(of: undeclared).errors
        == [.columnDefault(table: Fixture.item, column: "note", expected: nil, actual: "'x'")]
    )
  }

  /// §6.4 rule 26: one pair of redundant outer parentheses is removed before the texts are compared.
  @Test func parenthesisedDefaultMatchesThePlainOne() async throws {
    var ddl = ItemDDL()
    ddl.quantity = #""quantity" INTEGER NOT NULL DEFAULT (0)"#
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])

    // The model's side is normalised the same way: `created_at` renders `DEFAULT (CURRENT_TIMESTAMP)`.
    let audit = try await Fixture.outcome(
      of: [Fixture.auditLog.replacingOccurrences(of: "(CURRENT_TIMESTAMP)", with: "CURRENT_TIMESTAMP")],
      against: Schema(tables: [AuditEntry.self])
    )
    #expect(audit.errors == [])
    #expect(audit.warnings == [])
  }

  /// §6.4 rule 24: column order is not compared, because a column added by `ALTER TABLE` is always last.
  @Test func columnOrderIsIgnored() async throws {
    let db = try await Fixture.database([
      ItemDDL.owner,
      """
      CREATE TABLE "mb_item" ("note" TEXT, "code" TEXT NOT NULL UNIQUE, "quantity" INTEGER NOT NULL DEFAULT 0, \
      "id" INTEGER PRIMARY KEY, CHECK ("quantity" >= 0)) STRICT
      """,
      // Appended, the foreign key with its clause inline, as `addColumn` writes them. SQLite takes a NOT NULL
      // column without a default while the table is empty (§6.15 rule 51).
      #"ALTER TABLE "mb_item" ADD COLUMN "headline" TEXT NOT NULL"#,
      """
      ALTER TABLE "mb_item" ADD COLUMN "owner_id" INTEGER NOT NULL \
      REFERENCES "mb_owner" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
      """,
      #"CREATE INDEX "idx_mb_item_owner_id" ON "mb_item" ("owner_id")"#,
      #"CREATE INDEX "idx_mb_item_note" ON "mb_item" ("note")"#,
    ])
    defer { db.close() }
    #expect(
      try await db.tableInfo("mb_item").map(\.name) == ["note", "code", "quantity", "id", "headline", "owner_id"]
    )
    let outcome = try await Fixture.validate(db, against: Fixture.itemSchema)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  // MARK: Keys

  @Test func primaryKey() async throws {
    var ddl = ItemDDL()
    ddl.id = #""id" INTEGER NOT NULL"#
    ddl.constraints = [#"PRIMARY KEY ("id", "owner_id")"#]
    #expect(
      try await Fixture.outcome(of: ddl).errors
        == [.primaryKey(table: Fixture.item, expected: ["id"], actual: ["id", "owner_id"])]
    )
  }

  /// §6.4 rule 24: `notNull` is not compared for the column of a rowid alias; neither spelling can hold NULL.
  @Test func rowIDAliasValidatesWithAndWithoutNotNull() async throws {
    var ddl = ItemDDL()
    ddl.id = #""id" INTEGER PRIMARY KEY NOT NULL"#
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    // The pragma does tell the two spellings apart.
    #expect(try await db.tableInfo("mb_item").first { $0.name == "id" }?.notNull == true)
    #expect(try await db.tableInfo("mb_owner").first { $0.name == "id" }?.notNull == false)
    let outcome = try await Fixture.validate(db, against: Fixture.itemSchema)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  /// §6.4 rule 24: no pragma reports `AUTOINCREMENT`; the scanner finds the keyword in the stored text.
  @Test func autoincrement() async throws {
    var ddl = ItemDDL()
    ddl.id = #""id" INTEGER PRIMARY KEY AUTOINCREMENT"#
    #expect(try await Fixture.outcome(of: ddl).errors == [.autoincrement(table: Fixture.item, expected: false)])

    let serial = Schema(tables: [MBSerial.self])
    // The word inside a comment and inside a string literal is not the key's keyword.
    let without = try await Fixture.outcome(
      of: [
        """
        CREATE TABLE "mb_serial" ("id" INTEGER PRIMARY KEY /* AUTOINCREMENT */, \
        "label" TEXT NOT NULL, CHECK ("label" <> 'AUTOINCREMENT')) STRICT
        """
      ],
      against: serial
    )
    #expect(
      Set(without.errors) == [
        .autoincrement(table: "mb_serial", expected: true),
        .checks(table: "mb_serial", expected: [], actual: [#""label" <> 'AUTOINCREMENT'"#]),
      ]
    )

    // The keyword is one in any letter case.
    let with = try await Fixture.outcome(
      of: [#"CREATE TABLE "mb_serial" ("id" INTEGER PRIMARY KEY autoincrement, "label" TEXT NOT NULL) STRICT"#],
      against: serial
    )
    #expect(with.errors == [])
    #expect(with.warnings == [])
  }

  // MARK: Foreign keys

  @Test func foreignKeyMissingInTheDatabase() async throws {
    var ddl = ItemDDL()
    ddl.foreignKeys = []
    let errors = try await Fixture.outcome(of: ddl).errors
    #expect(errors.map(\.foreignKeyTable) == [Fixture.item])
  }

  @Test func foreignKeyMissingInTheModel() async throws {
    var ddl = ItemDDL()
    ddl.foreignKeys.append(#"FOREIGN KEY ("note") REFERENCES "mb_owner" ("name")"#)
    let errors = try await Fixture.outcome(of: ddl).errors
    #expect(errors.map(\.foreignKeyTable) == [Fixture.item])
  }

  /// §6.4 rule 24: a `to` of `nil` stands for the parent's primary key (`12` §3.4).
  @Test func referencesWithoutAColumnListValidates() async throws {
    var ddl = ItemDDL()
    ddl.foreignKeys = [#"FOREIGN KEY ("owner_id") REFERENCES "mb_owner" ON DELETE RESTRICT ON UPDATE CASCADE"#]
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    #expect(try await db.foreignKeyList("mb_item").map(\.to) == [nil])
    let outcome = try await Fixture.validate(db, against: Fixture.itemSchema)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  /// §6.4 rule 24: constraints are compared as a multiset, so a two-column constraint and two one-column
  /// constraints are three differences.
  @Test func oneTwoColumnForeignKeyAgainstTwoOneColumnOnes() async throws {
    let errors = try await Fixture.outcome(
      of: Fixture.pairStatements([
        #"FOREIGN KEY ("first_id", "second_id") REFERENCES "mb_owner" ("id", "name") ON DELETE RESTRICT ON UPDATE CASCADE"#
      ]),
      against: Fixture.pairSchema
    ).errors
    #expect(errors.map(\.foreignKeyTable) == ["mb_pair", "mb_pair", "mb_pair"])
  }

  @Test func foreignKeyActionDiffers() async throws {
    let errors = try await Fixture.outcome(
      of: Fixture.pairStatements([
        Fixture.pairFirst.replacingOccurrences(of: "ON DELETE CASCADE", with: "ON DELETE RESTRICT"),
        Fixture.pairSecond,
      ]),
      against: Fixture.pairSchema
    ).errors
    #expect(errors.map(\.foreignKeyTable) == ["mb_pair", "mb_pair"])
  }

  /// A multiset counts: the same constraint stored twice is one more than the model declares.
  @Test func foreignKeyStoredTwice() async throws {
    let errors = try await Fixture.outcome(
      of: Fixture.pairStatements([Fixture.pairFirst, Fixture.pairSecond, Fixture.pairSecond]),
      against: Fixture.pairSchema
    ).errors
    #expect(errors.map(\.foreignKeyTable) == ["mb_pair"])
  }

  // MARK: Indexes and uniqueness

  @Test func missingIndex() async throws {
    var declared = ItemDDL()
    declared.noteIndex = nil
    #expect(
      try await Fixture.outcome(of: declared).errors
        == [.missingIndex(table: Fixture.item, columns: ["note"], unique: false)]
    )

    var derived = ItemDDL()
    derived.ownerIndex = nil
    #expect(
      try await Fixture.outcome(of: derived).errors
        == [.missingIndex(table: Fixture.item, columns: ["owner_id"], unique: false)]
    )

    var unique = ItemDDL()
    unique.code = #""code" TEXT NOT NULL"#
    #expect(
      try await Fixture.outcome(of: unique).errors
        == [.missingIndex(table: Fixture.item, columns: ["code"], unique: true)]
    )
  }

  /// §6.4 rule 25: a partial index and an index over an expression never satisfy an expectation.
  @Test func partialAndExpressionIndexesSatisfyNothing() async throws {
    var ddl = ItemDDL()
    ddl.noteIndex = nil
    ddl.extraStatements = [
      #"CREATE INDEX "mb_partial" ON "mb_item" ("note") WHERE "note" IS NOT NULL"#,
      #"CREATE INDEX "mb_expression" ON "mb_item" (lower("note"))"#,
    ]
    let all = try await Fixture.everyDifference(of: ddl.statements, against: Fixture.itemSchema)
    #expect(
      Set(all) == [
        .missingIndex(table: Fixture.item, columns: ["note"], unique: false),
        .extraIndex(table: Fixture.item, name: "mb_partial"),
        .extraIndex(table: Fixture.item, name: "mb_expression"),
      ]
    )
  }

  /// §6.4 rule 25: a partial index satisfies nothing even under the model's own name, columns and uniqueness; it is
  /// not "other columns or uniqueness", so it is not an `.indexDefinition`.
  @Test func partialIndexUnderTheModelsNameSatisfiesNothing() async throws {
    var ddl = ItemDDL()
    let name = try #require(try await Fixture.indexName(of: ddl.noteIndex))
    ddl.noteIndex = "CREATE INDEX \"\(name)\" ON \"mb_item\" (\"note\") WHERE \"note\" IS NOT NULL"
    let all = try await Fixture.everyDifference(of: ddl.statements, against: Fixture.itemSchema)
    #expect(
      Set(all) == [
        .missingIndex(table: Fixture.item, columns: ["note"], unique: false),
        .extraIndex(table: Fixture.item, name: name),
      ]
    )
  }

  /// §6.4 rule 25: any index with the columns and the uniqueness satisfies an expectation, whatever its name.
  @Test func indexUnderAnotherNameSatisfiesTheModel() async throws {
    var ddl = ItemDDL()
    ddl.noteIndex = #"CREATE INDEX "notes_by_hand" ON "mb_item" ("note")"#
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  @Test func extraIndexIsAWarning() async throws {
    var ddl = ItemDDL()
    ddl.extraStatements = [#"CREATE INDEX "idx_mb_extra" ON "mb_item" ("headline")"#]
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraIndex(table: Fixture.item, name: "idx_mb_extra")])
  }

  /// §6.4 rule 25: an index of the model's name with other columns or another uniqueness.
  @Test func indexDefinition() async throws {
    var columns = ItemDDL()
    columns.noteIndex = #"CREATE INDEX "idx_mb_item_note" ON "mb_item" ("headline")"#
    var errors = try await Fixture.outcome(of: columns).errors
    #expect(errors.count == 1)
    #expect(errors.first?.indexDefinition?.table == Fixture.item)
    #expect(errors.first?.indexDefinition?.name == "idx_mb_item_note")

    var uniqueness = ItemDDL()
    uniqueness.noteIndex = #"CREATE UNIQUE INDEX "IDX_MB_ITEM_NOTE" ON "mb_item" ("note")"#
    errors = try await Fixture.outcome(of: uniqueness).errors
    #expect(errors.count == 1)
    #expect(errors.first?.indexDefinition?.table == Fixture.item)
    #expect(errors.first?.indexDefinition?.name.lowercased() == "idx_mb_item_note")
  }

  /// §6.4 rule 25: a unique index and a `UNIQUE` constraint are interchangeable.
  @Test func uniqueIndexSatisfiesAUniqueColumn() async throws {
    var ddl = ItemDDL()
    ddl.code = #""code" TEXT NOT NULL"#
    ddl.extraStatements = [#"CREATE UNIQUE INDEX "codes_are_unique" ON "mb_item" ("code")"#]
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  /// The reverse: `Tag` declares `#Unique<Tag>(\.ownerID, \.label)`, a unique index, and the table has a
  /// table-level `UNIQUE` constraint instead.
  @Test func uniqueConstraintSatisfiesAUniqueIndex() async throws {
    let outcome = try await Fixture.outcome(
      of: [
        #"CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#,
        """
        CREATE TABLE "tag" ("id" INTEGER PRIMARY KEY, "owner_id" INTEGER NOT NULL, "label" TEXT NOT NULL, \
        "created_at" REAL NOT NULL, \
        FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE, \
        CHECK (length("label") > 0), UNIQUE ("owner_id", "label")) STRICT
        """,
        #"CREATE INDEX "idx_tag_created_at" ON "tag" ("created_at")"#,
      ],
      against: Schema(tables: [User.self, Tag.self])
    )
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  // MARK: Checks

  /// §6.4 rule 26: checks are compared as a multiset of normalised texts.
  @Test func checks() async throws {
    var other = ItemDDL()
    other.checks = [#"CHECK ("quantity" > 0)"#]
    #expect(
      try await Fixture.outcome(of: other).errors
        == [.checks(table: Fixture.item, expected: [#""quantity" >= 0"#], actual: [#""quantity" > 0"#])]
    )

    var none = ItemDDL()
    none.checks = []
    #expect(
      try await Fixture.outcome(of: none).errors
        == [.checks(table: Fixture.item, expected: [#""quantity" >= 0"#], actual: [])]
    )

    var twice = ItemDDL()
    twice.checks = [#"CHECK ("quantity" >= 0)"#, #"CHECK ("quantity" >= 0)"#]
    #expect(
      try await Fixture.outcome(of: twice).errors == [
        .checks(
          table: Fixture.item,
          expected: [#""quantity" >= 0"#],
          actual: [#""quantity" >= 0"#, #""quantity" >= 0"#]
        )
      ]
    )
  }

  /// §6.4 rule 26: whitespace is collapsed and one pair of redundant outer parentheses removed.
  @Test func checkWrittenWithOtherWhitespaceMatches() async throws {
    var ddl = ItemDDL()
    ddl.checks = ["CHECK ((\"quantity\"   >=\n  0))"]
    let outcome = try await Fixture.outcome(of: ddl)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  // MARK: Views

  private static let viewSchema = Schema(tables: [MBOwner.self], views: [MBOwnerNames.self])

  @Test func missingView() async throws {
    let outcome = try await Fixture.outcome(of: [ItemDDL.owner], against: Self.viewSchema)
    #expect(outcome.errors == [.missingView("v_mb_owner_names")])
  }

  /// §6.3 rule 19: a view that `Schema` does not list is left alone and reported as a warning.
  @Test func extraViewIsAWarning() async throws {
    let outcome = try await Fixture.outcome(
      of: [ItemDDL.owner, #"CREATE VIEW "v_mb_owner_names" AS SELECT "name" FROM "mb_owner""#],
      against: Schema(tables: [MBOwner.self])
    )
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraView("v_mb_owner_names")])
  }

  /// §6.4 rule 28: the columns must be exactly `columnNames`, in order.
  @Test func viewColumns() async throws {
    let outcome = try await Fixture.outcome(
      of: [ItemDDL.owner, #"CREATE VIEW "v_mb_owner_names" AS SELECT "id", "name" FROM "mb_owner""#],
      against: Self.viewSchema
    )
    #expect(
      outcome.errors == [.viewColumns(view: "v_mb_owner_names", expected: ["name"], actual: ["id", "name"])]
    )
  }

  /// §6.4 rule 28: a misspelt quoted name does not compile, since double-quoted string literals are off.
  @Test func invalidView() async throws {
    let outcome = try await Fixture.outcome(
      of: [ItemDDL.owner, #"CREATE VIEW "V_MB_Owner_Names" AS SELECT "nope" AS "name" FROM "mb_owner""#],
      against: Self.viewSchema
    )
    #expect(outcome.errors.count == 1)
    guard case .invalidView(view: "v_mb_owner_names", let message)? = outcome.errors.first else {
      Issue.record("unexpected \(outcome.errors)")
      return
    }
    #expect(message.contains("no such column"))
  }

  // MARK: Warnings and errors

  /// §3.2: `validateSchema` throws every non-warning difference and returns the warnings.
  @Test func errorsAreThrownAndWarningsReturned() async throws {
    var ddl = ItemDDL()
    ddl.extraColumns = [#""mood" TEXT"#]
    ddl.extraStatements = [
      #"CREATE TABLE "mb_other" ("x" TEXT)"#,
      #"CREATE INDEX "idx_mb_extra" ON "mb_item" ("headline")"#,
      #"CREATE VIEW "v_mb_extra" AS SELECT 1 AS "one""#,
    ]
    let warnings: Set<SchemaDifference> = [
      .extraTable("mb_other"),
      .extraColumn(table: Fixture.item, column: "mood"),
      .extraIndex(table: Fixture.item, name: "idx_mb_extra"),
      .extraView("v_mb_extra"),
    ]
    let returned = try await Fixture.outcome(of: ddl)
    #expect(returned.errors == [])
    #expect(Set(returned.warnings) == warnings)
    #expect(returned.warnings.count == 4)
    #expect(returned.warnings.allSatisfy { $0.isWarning })

    // With one error among them, the error alone is thrown.
    ddl.ownerIndex = nil
    let thrown = try await Fixture.outcome(of: ddl)
    #expect(thrown.errors == [.missingIndex(table: Fixture.item, columns: ["owner_id"], unique: false)])
    let all = try await Fixture.everyDifference(of: ddl.statements, against: Fixture.itemSchema)
    #expect(Set(all) == warnings.union(thrown.errors))
  }

  /// §3.1: only what adds to what the model needs is a warning.
  @Test func isWarning() {
    let warnings: [SchemaDifference] = [
      .extraTable("t"), .extraColumn(table: "t", column: "c"), .extraIndex(table: "t", name: "i"), .extraView("v"),
    ]
    let errors: [SchemaDifference] = [
      .missingTable("t", presentAs: nil), .missingTable("t", presentAs: "u"),
      .missingColumn(table: "t", column: "c", presentAs: nil),
      .columnType(table: "t", column: "c", expected: .text, actual: "BLOB"),
      .columnNullability(table: "t", column: "c", expectedNullable: true),
      .columnDefault(table: "t", column: "c", expected: nil, actual: "1"),
      .primaryKey(table: "t", expected: ["a"], actual: []),
      .autoincrement(table: "t", expected: true),
      .foreignKey(table: "t", detail: "d"),
      .missingIndex(table: "t", columns: ["c"], unique: false),
      .indexDefinition(table: "t", name: "i", detail: "d"),
      .checks(table: "t", expected: [], actual: ["x"]),
      .strict(table: "t", expected: true),
      .withoutRowID(table: "t", expected: false),
      .missingView("v"),
      .viewColumns(view: "v", expected: [], actual: ["c"]),
      .invalidView(view: "v", message: "m"),
      .trigger(table: "t", name: "n", detail: "d"),
      .virtualTable(table: "t", expected: "a", actual: "b"),
      .committedMigrations(["001"]),
    ]
    #expect(warnings.map(\.isWarning) == warnings.map { _ in true })
    #expect(errors.map(\.isWarning) == errors.map { _ in false })
  }

  /// Two differences in two tables arrive in one `.schemaMismatch`.
  @Test func twoDifferencesInTwoTablesArriveTogether() async throws {
    var ddl = ItemDDL()
    ddl.noteIndex = nil
    var statements = ddl.statements
    statements[0] = #"CREATE TABLE "mb_owner" ("id" INTEGER PRIMARY KEY) STRICT"#
    let errors = try await Fixture.outcome(of: statements, against: Fixture.itemSchema).errors
    #expect(
      Set(errors) == [
        .missingColumn(table: "mb_owner", column: "name", presentAs: nil),
        .missingIndex(table: Fixture.item, columns: ["note"], unique: false),
      ]
    )
    #expect(errors.count == 2)
  }

  /// §3.1, `detail`: diagnostic text that is never empty and the same for the same two schemas.
  @Test func detailIsStableAndNotEmpty() async throws {
    var ddl = ItemDDL()
    ddl.foreignKeys = [#"FOREIGN KEY ("owner_id") REFERENCES "mb_owner" ("id") ON DELETE CASCADE"#]
    ddl.noteIndex = #"CREATE UNIQUE INDEX "idx_mb_item_note" ON "mb_item" ("note", "code")"#
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    let first = try await Fixture.validate(db, against: Fixture.itemSchema).errors
    let second = try await Fixture.validate(db, against: Fixture.itemSchema).errors
    #expect(first == second)
    #expect(first.filter { $0.foreignKeyTable == Fixture.item }.count == 2)
    #expect(first.filter { $0.indexDefinition?.name == "idx_mb_item_note" }.count == 1)
    #expect(first.count == 3)
    let details = first.compactMap(\.detail)
    #expect(details.count == 3)
    #expect(!details.contains { $0.isEmpty })
  }

  // MARK: Pending table renames (§6.4 rules 24 and 27)

  private static let otherAudit = #"CREATE TABLE "audit" ("x" TEXT)"#

  /// `AuditEntry` is `@Table("audit_log", formerly: ["audit"])`. The table found under the former name is the
  /// one the model describes: no `.extraTable` for it, and nothing is compared for its columns.
  @Test func pendingTableRename() async throws {
    let schema = Schema(tables: [AuditEntry.self])
    let expected = SchemaDifference.missingTable("audit_log", presentAs: "audit")
    #expect(try await Fixture.outcome(of: [Self.otherAudit], against: schema).errors == [expected])
    #expect(try await Fixture.everyDifference(of: [Self.otherAudit], against: schema) == [expected])
  }

  /// With `formerly: ["log", "AUDIT"]` and both tables present, the first entry in declared order is reported and
  /// the table under the other entry is an extra one.
  @Test func pendingTableRenameWithTwoFormerNamesPresent() async throws {
    let all = try await Fixture.everyDifference(
      of: [Self.otherAudit, #"CREATE TABLE "log" ("x" TEXT)"#],
      against: Schema(tables: [MBAuditTwoNames.self])
    )
    #expect(Set(all) == [.missingTable("audit_log", presentAs: "log"), .extraTable("audit")])
    #expect(all.count == 2)
  }

  /// `presentAs` is the entry as the model spells it, not the name the database has.
  @Test func pendingTableRenameReportsTheModelsSpelling() async throws {
    let schema = Schema(tables: [MBAuditUpperName.self])
    let expected = SchemaDifference.missingTable("audit_log", presentAs: "AUDIT")
    #expect(try await Fixture.outcome(of: [Self.otherAudit], against: schema).errors == [expected])
    #expect(try await Fixture.everyDifference(of: [Self.otherAudit], against: schema) == [expected])
  }

  /// A database that has both names holds two objects, and the one under the former name is an extra one.
  @Test func formerTableNextToTheCurrentOneIsAnExtraTable() async throws {
    let outcome = try await Fixture.outcome(
      of: [Fixture.auditLog, Self.otherAudit],
      against: Schema(tables: [AuditEntry.self])
    )
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraTable("audit")])
  }

  /// Without `formerly:` there is nothing to look for: `MBOwner` declares no former name.
  @Test func missingTableWithoutFormerNames() async throws {
    let all = try await Fixture.everyDifference(
      of: [#"CREATE TABLE "owner" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#],
      against: Schema(tables: [MBOwner.self])
    )
    #expect(Set(all) == [.missingTable("mb_owner", presentAs: nil), .extraTable("owner")])
  }

  // MARK: Names (§6.18 rule 59)

  /// The pragmas return names as they were written; every name is matched without regard to ASCII case.
  @Test func namesAreMatchedWithoutRegardToASCIICase() async throws {
    let db = try await Fixture.database([
      #"CREATE TABLE "User" ("ID" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#,
      #"CREATE TABLE "file" ("id" BLOB NOT NULL, "path" TEXT NOT NULL, PRIMARY KEY ("id")) STRICT"#,
      """
      CREATE TABLE "user_file" ("id" BLOB NOT NULL, "user_id" INTEGER NOT NULL, "file_id" BLOB NOT NULL, \
      "size" INTEGER NOT NULL, "count" INTEGER NOT NULL, PRIMARY KEY ("id"), \
      FOREIGN KEY ("user_id") REFERENCES "USER" ("ID") ON DELETE RESTRICT ON UPDATE CASCADE, \
      FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE) STRICT
      """,
      #"CREATE INDEX "IDX_User_File_User_ID" ON "user_file" ("user_id")"#,
      #"CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id")"#,
      """
      CREATE TABLE "attributes" ("id" INTEGER PRIMARY KEY, "user_file_id" BLOB NOT NULL, "key" TEXT NOT NULL, \
      "value" TEXT NOT NULL, \
      FOREIGN KEY ("user_file_id") REFERENCES "user_file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE) STRICT
      """,
      #"CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id")"#,
      #"CREATE VIEW "V_Custom_Data" AS SELECT "key" AS "other_name" FROM "attributes""#,
    ])
    defer { db.close() }
    // What the pragma hands back is the spelling of the statement.
    let parent = try #require(try await db.foreignKeyList("user_file").first { $0.from == "user_id" })
    #expect(parent.table == "USER")
    #expect(parent.to == "ID")

    let outcome = try await Fixture.validate(db, against: Support.runningSchema)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [])
  }

  /// Only ASCII letters fold: `"É"` and `"é"` are two tables to SQLite.
  @Test func nonASCIILettersDoNotFold() async throws {
    let all = try await Fixture.everyDifference(
      of: [#"CREATE TABLE "É" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#],
      against: Schema(tables: [MBAccented.self])
    )
    #expect(Set(all) == [.missingTable("é", presentAs: nil), .extraTable("É")])
    #expect(all.count == 2)
  }

  // MARK: Virtual tables (§6.4 rule 27, §6.19 rule 60)

  /// A virtual table is one warning under its own name; its shadow tables are not reported.
  @Test func virtualTableIsOneExtraTable() async throws {
    var ddl = ItemDDL()
    ddl.extraStatements = [#"CREATE VIRTUAL TABLE "mb_note_fts" USING fts5("body")"#]
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    let shadows = try await db.tableList().filter { $0.type == "shadow" }
    #expect(!shadows.isEmpty)
    let outcome = try await Fixture.validate(db, against: Fixture.itemSchema)
    #expect(outcome.errors == [])
    #expect(outcome.warnings == [.extraTable("mb_note_fts")])
  }

  // MARK: `migrate` in DEBUG builds (§6.3 rule 21)

  #if DEBUG
  /// A database that is up to date and lacks a model column: the validation after the view step throws
  /// `.schemaMismatch`, unwrapped (§6.14 rule 49).
  @Test func upToDateDatabaseThatLacksAColumnFailsMigrate() async throws {
    var ddl = ItemDDL()
    ddl.headline = nil
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    let version = try await Support.schemaVersion(db)
    let migrator = Migrator(migrations: [], schema: Fixture.itemSchema)
    let error = await Support.error { try await migrator.migrate(db) }
    #expect(
      (error as? LoomORMError)?.schemaDifferences
        == [.missingColumn(table: Fixture.item, column: "headline", presentAs: nil)]
    )
    // `migrate` deletes and repairs nothing (§6.6).
    #expect(try await Support.schemaVersion(db) == version)
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  /// After the view step the warnings are logged, not thrown.
  @Test func migrateLogsWarnings() async throws {
    var ddl = ItemDDL()
    ddl.extraStatements = [#"CREATE TABLE "mb_other" ("x" TEXT)"#]
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    let migrator = Migrator(migrations: [], schema: Fixture.itemSchema)
    let (_, warnings) = try await Support.recordingWarnings { try await migrator.migrate(db) }
    #expect(warnings.count == 1)
    #expect(warnings.first?.contains("mb_other") == true)
  }
  #endif

  /// `validateInDebug = false` turns both checks off: the one after the view step and the one inside the last
  /// pending migration.
  @Test func validateInDebugOff() async throws {
    var ddl = ItemDDL()
    ddl.headline = nil
    let db = try await Fixture.database(ddl.statements)
    defer { db.close() }
    var migrator = Migrator(migrations: [], schema: Fixture.itemSchema)
    migrator.validateInDebug = false
    try await migrator.migrate(db)
    // The difference is still there for a direct call.
    let outcome = try await Fixture.validate(db, against: Fixture.itemSchema)
    #expect(outcome.errors == [.missingColumn(table: Fixture.item, column: "headline", presentAs: nil)])

    let replayed = try await Self.release1Database()
    defer { replayed.close() }
    var omitting = Migrator(migrations: [Self.attributesWithoutIndex], schema: Support.runningSchema)
    omitting.validateInDebug = false
    try await omitting.migrate(replayed)
    #expect(try await Support.log(replayed) == [Migrator.baselineName, "001-create-attributes"])
    #expect(try await Fixture.validate(replayed, against: Support.runningSchema).errors == [Self.omittedIndex])
  }

  // MARK: The DEBUG check inside the transaction (§6.3 rule 21)

  /// "001" of the worked example without the foreign-key index the model derives.
  private static let attributesWithoutIndex = Migration("001-create-attributes") { m in
    try await m.createTable("attributes") { t in
      t.column("id", .integer)
      t.column("user_file_id", .blob)
      t.column("key", .text)
      t.column("value", .text)
      t.primaryKey("id")
      t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"], index: false)
    }
  }
  private static let uppercaseNames = Migration("002-uppercase-names") { m in
    try await m.execute(#"UPDATE "user" SET "name" = upper("name")"#)
  }
  private static let omittedIndex = SchemaDifference.missingIndex(
    table: "attributes",
    columns: ["user_file_id"],
    unique: false
  )

  /// A database of release 1 that holds a row.
  private static func release1Database() async throws -> Database {
    let db = try await Support.memory(Support.release1Migrator())
    try await db.exec(raw: #"INSERT INTO "user" ("id", "name") VALUES (1, 'ada')"#)
    return db
  }

  #if DEBUG
  /// The last pending migration does not commit when the tables it leaves differ from `Schema` (Requirement 21).
  @Test func lastPendingMigrationThatOmitsAnIndexIsRolledBack() async throws {
    let db = try await Self.release1Database()
    defer { db.close() }
    let omitting = Migrator(migrations: [Self.attributesWithoutIndex], schema: Support.runningSchema)
    let error = await Support.error { try await omitting.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "001-create-attributes")
    // The run had committed nothing before it, so the list has no `.committedMigrations` entry.
    #expect((failure.underlying as? LoomORMError)?.schemaDifferences == [Self.omittedIndex])
    #expect(try await Support.log(db) == [Migrator.baselineName])
    #expect(try await db.getUserVersion() == 0)
    #expect(try await Support.storedSQL("attributes", on: db) == nil)
    #expect(try await db.getForeignKeys())

    // With the body corrected the same database migrates.
    let corrected = Migrator(migrations: [Support.createAttributes], schema: Support.runningSchema)
    try await corrected.migrate(db)
    #expect(try await Support.log(db) == [Migrator.baselineName, "001-create-attributes"])
    #expect(try await db.getUserVersion() == 1)
    #expect(try await Fixture.validate(db, against: Support.runningSchema).errors == [])
  }

  /// Only the last pending migration is compared and rolled back; the ones the run committed before it stay
  /// committed, and the error names them.
  @Test func mismatchFromAnEarlierMigrationNamesTheCommittedOnes() async throws {
    let db = try await Self.release1Database()
    defer { db.close() }
    let migrator = Migrator(
      migrations: [Self.attributesWithoutIndex, Self.uppercaseNames],
      schema: Support.runningSchema
    )
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == "002-uppercase-names")
    #expect(
      (failure.underlying as? LoomORMError)?.schemaDifferences
        == [.committedMigrations(["001-create-attributes"]), Self.omittedIndex]
    )
    // The first has its log row and its changes, the second has neither.
    #expect(try await Support.log(db) == [Migrator.baselineName, "001-create-attributes"])
    #expect(try await db.getUserVersion() == 1)
    #expect(try await Support.storedSQL("attributes", on: db) != nil)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    #expect(try await db.getForeignKeys())

    // At the next launch the rolled-back migration is the only pending one and fails alone, with the same
    // differences and no `.committedMigrations` entry.
    let again = await Support.error { try await migrator.migrate(db) }
    let second = try #require((again as? LoomORMError)?.migrationFailure)
    #expect(second.name == "002-uppercase-names")
    #expect((second.underlying as? LoomORMError)?.schemaDifferences == [Self.omittedIndex])
    #expect(try await Support.log(db) == [Migrator.baselineName, "001-create-attributes"])
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
  }
  #endif
}
