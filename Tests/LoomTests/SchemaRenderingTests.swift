import Foundation
import LoomTesting
import Testing

@testable import Loom

/// `SchemaRenderingTests` (`09-schema-and-migrations.md` §5.1, §6.1, §11): the DDL text of the
/// hand-written expansions. The comparison with a fresh install and `validateSchema` belong to
/// Phase 2 and are not here.
@DatabaseActor
@Suite struct SchemaRenderingTests {
  // MARK: §5.1 texts

  @Test func runningExampleDDL() throws {
    #expect(
      try User.schema.createTableSQL() == """
        CREATE TABLE "user" (
          "id" INTEGER PRIMARY KEY,
          "name" TEXT NOT NULL
        ) STRICT
        """
    )
    #expect(User.schema.createIndexSQL().isEmpty)
    #expect(
      try File.schema.createTableSQL() == """
        CREATE TABLE "file" (
          "id" BLOB NOT NULL,
          "path" TEXT NOT NULL,
          PRIMARY KEY ("id")
        ) STRICT
        """
    )
    #expect(
      try UserFile.schema.createTableSQL() == """
        CREATE TABLE "user_file" (
          "id" BLOB NOT NULL,
          "user_id" INTEGER NOT NULL,
          "file_id" BLOB NOT NULL,
          "size" INTEGER NOT NULL,
          "count" INTEGER NOT NULL,
          PRIMARY KEY ("id"),
          FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
          FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
        ) STRICT
        """
    )
    #expect(
      UserFile.schema.createIndexSQL() == [
        #"CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id")"#,
        #"CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id")"#,
      ]
    )
    #expect(
      try Attributes.schema.createTableSQL() == """
        CREATE TABLE "attributes" (
          "id" INTEGER PRIMARY KEY,
          "user_file_id" BLOB NOT NULL,
          "key" TEXT NOT NULL,
          "value" TEXT NOT NULL,
          FOREIGN KEY ("user_file_id") REFERENCES "user_file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
        ) STRICT
        """
    )
    #expect(
      Attributes.schema.createIndexSQL() == [
        #"CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id")"#
      ]
    )
  }

  @Test func auditEntryDDL() throws {
    #expect(
      try AuditEntry.schema.createTableSQL() == """
        CREATE TABLE "audit_log" (
          "id" INTEGER PRIMARY KEY,
          "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP),
          "payload" TEXT NOT NULL,
          "actor" TEXT NOT NULL,
          "revision" INTEGER NOT NULL DEFAULT 0
        ) STRICT
        """
    )
    #expect(AuditEntry.schema.formerNames == ["audit"])
  }

  @Test func membershipDDL() throws {
    #expect(
      try Membership.schema.createTableSQL() == """
        CREATE TABLE "membership" (
          "user_id" INTEGER NOT NULL,
          "group_id" INTEGER NOT NULL,
          "role" TEXT NOT NULL,
          PRIMARY KEY ("user_id", "group_id"),
          FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
          FOREIGN KEY ("group_id") REFERENCES "group" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
        ) STRICT
        """
    )
    // The key's own index serves lookups by `user_id`.
    #expect(
      Membership.schema.createIndexSQL() == [
        #"CREATE INDEX "idx_membership_group_id" ON "membership" ("group_id")"#
      ]
    )
  }

  @Test func tagDDL() throws {
    #expect(
      try Tag.schema.createTableSQL() == """
        CREATE TABLE "tag" (
          "id" INTEGER PRIMARY KEY,
          "owner_id" INTEGER NOT NULL,
          "label" TEXT NOT NULL,
          "created_at" REAL NOT NULL,
          FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
          CHECK (length("label") > 0)
        ) STRICT
        """
    )
    // No `idx_tag_owner_id`: the unique index starts with `owner_id`.
    #expect(
      Tag.schema.createIndexSQL() == [
        #"CREATE UNIQUE INDEX "uq_tag_owner_id_label" ON "tag" ("owner_id", "label")"#,
        #"CREATE INDEX "idx_tag_created_at" ON "tag" ("created_at")"#,
      ]
    )
  }

  @Test func viewDefinitionRendersItsSelect() throws {
    #expect(try CustomerEvent.definition.renderedSelect() == #"SELECT "key" AS "other_name" FROM "attributes""#)
    let statements = try Schema(tables: [], views: [CustomerEvent.self]).createStatements()
    #expect(statements == [#"CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes""#])
  }

  // MARK: Rules of §6.1

  @Test func everyFeatureModelDDL() throws {
    #expect(
      try Coverage.schema.createTableSQL() == """
        CREATE TABLE "coverage_item" (
          "id" INTEGER PRIMARY KEY AUTOINCREMENT,
          "code" TEXT NOT NULL UNIQUE,
          "headline" TEXT NOT NULL,
          "note" TEXT,
          "quantity" INTEGER NOT NULL DEFAULT 0,
          "ratio" REAL NOT NULL DEFAULT 1.0,
          "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP),
          "owner_id" INTEGER,
          "file_id" BLOB NOT NULL,
          "legacy_id" INTEGER,
          "rank" INTEGER NOT NULL,
          "score" REAL NOT NULL,
          FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE SET NULL ON UPDATE NO ACTION,
          FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
          FOREIGN KEY ("legacy_id") REFERENCES "legacy_user" ("pk") ON DELETE RESTRICT ON UPDATE CASCADE,
          CHECK ("quantity" >= 0),
          CHECK (length("code") > 0)
        ) STRICT
        """
    )
    // Declared indexes in source order, then the foreign-key indexes in the order of `foreignKeys`;
    // `owner_id` has `index: false`.
    #expect(
      Coverage.schema.createIndexSQL() == [
        #"CREATE INDEX "idx_coverage_item_rank" ON "coverage_item" ("rank")"#,
        #"CREATE INDEX "idx_coverage_item_score_rank" ON "coverage_item" ("score", "rank")"#,
        #"CREATE UNIQUE INDEX "uq_coverage_headline" ON "coverage_item" ("headline", "note")"#,
        #"CREATE INDEX "idx_coverage_item_file_id" ON "coverage_item" ("file_id")"#,
        #"CREATE INDEX "idx_coverage_item_legacy_id" ON "coverage_item" ("legacy_id")"#,
      ]
    )
    #expect(Coverage.schema.formerNames == ["coverage_old"])
    #expect(Coverage.schema.columns[2].formerNames == ["title"])
    // `@Column(unique: true)` adds no index entry.
    #expect(Coverage.schema.indexes.map(\.columns) == [["rank"], ["score", "rank"], ["headline", "note"]])
    #expect(Coverage.schema.uniques.isEmpty)
  }

  @Test func strictMappingOfEveryBindable() {
    let storage = Dictionary(uniqueKeysWithValues: EveryType.schema.columns.map { ($0.name, $0.storage) })
    let expected: [String: SQLStorageType] = [
      "id": .integer, "int": .integer, "int32": .integer, "int64": .integer, "bool": .integer, "float": .real,
      "double": .real, "string": .text, "data": .blob, "uuid": .blob, "date": .real, "text_date": .text,
      "optional_int": .integer, "optional_string": .text, "optional_data": .blob, "status": .text,
      "optional_status": .text, "tags": .text, "counts": .text, "mood": .text, "file_id": .blob,
    ]
    #expect(storage == expected)
    #expect(SQLStorageType.strict("BOOLEAN") == .integer)
    #expect(SQLStorageType.strict("DOUBLE") == .real)
    #expect(SQLStorageType.strict("integer") == .integer)
    #expect(SQLStorageType.strict("OPAQUE") == .any)
    #expect(SQLStorageType.strict("") == .any)
    let represented = Represented.schema.columns.map(\.storage)
    #expect(represented == [.integer, .text, .text, .integer, .integer, .text, .text, .text, .text])
  }

  @Test func rowidAliasHasNoNotNullAndTableLevelKeysHaveIt() throws {
    // An optional column in a table-level key still renders NOT NULL.
    let schema = TableSchema(
      name: "t",
      columns: [
        ColumnSchema(name: "a", storage: .text, nullable: true),
        ColumnSchema(name: "b", storage: .integer, nullable: true),
        ColumnSchema(name: "c", storage: .text, nullable: true),
      ],
      primaryKey: ["a", "b"]
    )
    #expect(
      try schema.createTableSQL() == """
        CREATE TABLE "t" (
          "a" TEXT NOT NULL,
          "b" INTEGER NOT NULL,
          "c" TEXT,
          PRIMARY KEY ("a", "b")
        ) STRICT
        """
    )
    // The inline form is chosen by the key column's storage: a shared key (`var id: User.ID`).
    #expect(try UserProfile.schema.createTableSQL().contains(#""id" INTEGER PRIMARY KEY,"#))
    #expect(UserProfile.primaryKeyIsRowID == false)
    #expect(try Serial.schema.createTableSQL().contains(#""id" INTEGER PRIMARY KEY AUTOINCREMENT,"#))
    #expect(try Setting.schema.createTableSQL().contains(#"PRIMARY KEY ("id")"#))
  }

  @Test func tableOptionOrder() throws {
    func options(strict: Bool, withoutRowID: Bool) throws -> String {
      let schema = TableSchema(
        name: "t",
        columns: [ColumnSchema(name: "k", storage: .text, nullable: false)],
        primaryKey: ["k"],
        strict: strict,
        withoutRowID: withoutRowID
      )
      let sql = try schema.createTableSQL()
      return String(sql[sql.lastIndex(of: ")")!...])
    }
    #expect(try options(strict: true, withoutRowID: false) == ") STRICT")
    #expect(try options(strict: false, withoutRowID: true) == ") WITHOUT ROWID")
    #expect(try options(strict: true, withoutRowID: true) == ") WITHOUT ROWID, STRICT")
    #expect(try options(strict: false, withoutRowID: false) == ")")
    #expect(try Ledger.schema.createTableSQL().hasSuffix(") WITHOUT ROWID, STRICT"))
  }

  @Test func uniqueTableConstraintsRender() throws {
    let schema = TableSchema(
      name: "t",
      columns: [
        ColumnSchema(name: "id", storage: .integer, nullable: false),
        ColumnSchema(name: "a", storage: .text, nullable: false),
        ColumnSchema(name: "b", storage: .text, nullable: false),
      ],
      primaryKey: ["id"],
      foreignKeys: [
        ForeignKeySchema(
          columns: ["a"],
          targetTable: "x",
          targetColumns: ["k"],
          onDelete: .restrict,
          onUpdate: .cascade
        )
      ],
      uniques: [["a", "b"]],
      checks: ["a <> b"]
    )
    let sql = try schema.createTableSQL()
    #expect(sql.contains(#"UNIQUE ("a", "b")"#))
    #expect(
      normalizedSQL(sql).hasSuffix(
        #"REFERENCES "x" ("k") ON DELETE RESTRICT ON UPDATE CASCADE, CHECK (a <> b)) STRICT"#
      )
    )
    // The unique constraint starts with the foreign-key column: no derived index.
    #expect(schema.createIndexSQL().isEmpty)
  }

  @Test func foreignKeyIndexSuppression() {
    func indexes(_ change: (inout TableSchema) -> Void) -> [String] {
      var schema = TableSchema(
        name: "t",
        columns: [
          ColumnSchema(name: "id", storage: .integer, nullable: false),
          ColumnSchema(name: "p", storage: .integer, nullable: false),
          ColumnSchema(name: "q", storage: .integer, nullable: false),
        ],
        primaryKey: ["id"],
        foreignKeys: [
          ForeignKeySchema(
            columns: ["p"],
            targetTable: "x",
            targetColumns: ["id"],
            onDelete: .restrict,
            onUpdate: .cascade
          )
        ]
      )
      change(&schema)
      return schema.createIndexSQL()
    }
    #expect(indexes { _ in } == [#"CREATE INDEX "idx_t_p" ON "t" ("p")"#])
    #expect(indexes { $0.foreignKeys[0].index = false }.isEmpty)
    #expect(indexes { $0.primaryKey = ["p", "id"] }.isEmpty)
    #expect(indexes { $0.primaryKey = ["id", "p"] } == [#"CREATE INDEX "idx_t_p" ON "t" ("p")"#])
    #expect(indexes { $0.uniques = [["p", "q"]] }.isEmpty)
    #expect(indexes { $0.columns[1].unique = true }.isEmpty)
    #expect(
      indexes { $0.indexes = [IndexSchema(columns: ["p", "q"], unique: true)] }
        == [#"CREATE UNIQUE INDEX "uq_t_p_q" ON "t" ("p", "q")"#]
    )
    #expect(
      indexes { $0.indexes = [IndexSchema(columns: ["q", "p"])] } == [
        #"CREATE INDEX "idx_t_q_p" ON "t" ("q", "p")"#, #"CREATE INDEX "idx_t_p" ON "t" ("p")"#,
      ]
    )
    #expect(
      indexes { $0.indexes = [IndexSchema(columns: ["P"], name: "mine")] } == [#"CREATE INDEX "mine" ON "t" ("P")"#]
    )
  }

  @Test func nonStrictAnyColumnRendersWithoutATypeName() throws {
    #expect(
      try Loose.schema.createTableSQL() == """
        CREATE TABLE "loose" (
          "id" INTEGER PRIMARY KEY,
          "raw" NOT NULL,
          "label" TEXT
        ) WITHOUT ROWID
        """
    )
    var strict = Loose.schema
    strict.strict = true
    #expect(try strict.createTableSQL().contains(#""raw" ANY NOT NULL"#))
  }

  @Test func identifiersAreQuoted() throws {
    let schema = TableSchema(
      name: #"odd "name""#,
      columns: [ColumnSchema(name: "select", storage: .text, nullable: false, defaultSQL: "'x'")],
      primaryKey: [],
      indexes: [IndexSchema(columns: ["select"])]
    )
    #expect(try schema.createTableSQL().hasPrefix(#"CREATE TABLE "odd ""name""" ("#))
    #expect(try schema.createTableSQL().contains(#""select" TEXT NOT NULL DEFAULT 'x'"#))
    #expect(schema.createIndexSQL() == [#"CREATE INDEX "idx_odd ""name""_select" ON "odd ""name""" ("select")"#])
  }

  @Test func keylessForeignKeyTargetThrowsUnsupported() {
    let schema = TableSchema(
      name: "child",
      columns: [ColumnSchema(name: "line_id", storage: .integer, nullable: false)],
      primaryKey: [],
      foreignKeys: [
        ForeignKeySchema(columns: ["line_id"], target: LogLine.self, onDelete: .restrict, onUpdate: .cascade)
      ]
    )
    #expect(
      throws: LoomORMError.unsupported(
        #"Foreign key "child"."line_id" references "log_line", which has no primary key"#
      )
    ) {
      try schema.createTableSQL()
    }
  }

  // MARK: Table order (rule 8)

  private func order(_ tables: [any TableRecord.Type]) -> [String] {
    Schema(tables: tables).tablesInDependencyOrder().map { $0.tableName }
  }

  @Test func tablesWithoutForeignKeysKeepTheirOrder() {
    let tables: [any TableRecord.Type] = [
      Setting.self, User.self, Counter.self, File.self, LogLine.self, Group.self, AuditEntry.self, Stamp.self,
    ]
    #expect(order(tables) == ["setting", "user", "counter", "file", "log_line", "group", "audit_log", "stamp"])
    #expect(
      order(tables.reversed()) == ["stamp", "audit_log", "group", "log_line", "file", "counter", "user", "setting"]
    )
  }

  @Test func childListedBeforeItsParentComesAfterIt() {
    #expect(
      order([Attributes.self, UserFile.self, File.self, User.self]) == ["file", "user", "user_file", "attributes"]
    )
    #expect(order([UserFile.self, User.self, Setting.self, File.self]) == ["user", "setting", "file", "user_file"])
  }

  @Test func selfReferenceAndUnlistedTargetsImposeNoOrder() {
    #expect(order([Node.self, User.self]) == ["node", "user"])
    // `user` and `file` are not listed.
    #expect(order([UserFile.self, Setting.self]) == ["user_file", "setting"])
  }

  @Test func ofTwoTablesInACycleTheFirstListedComesFirst() {
    #expect(order([CycleA.self, CycleB.self]) == ["cycle_a", "cycle_b"])
    #expect(order([CycleB.self, CycleA.self]) == ["cycle_b", "cycle_a"])
    #expect(order([CycleB.self, User.self, CycleA.self]) == ["user", "cycle_b", "cycle_a"])
  }

  // MARK: renderDDL

  @Test func renderDDLIsEveryStatementFollowedByItsTerminator() throws {
    let schema = Schema(
      tables: [Attributes.self, UserFile.self, File.self, User.self],
      views: [CustomerEvent.self, FileUsage.self]
    )
    var statements: [String] = []
    for table in [File.self, User.self, UserFile.self, Attributes.self] as [any TableRecord.Type] {
      statements.append(try table.schema.createTableSQL())
      statements.append(contentsOf: table.schema.createIndexSQL())
    }
    statements.append(#"CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes""#)
    statements.append(
      #"CREATE VIEW "v_file_usage" AS SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#
    )
    #expect(try schema.createStatements() == statements)
    #expect(try schema.renderDDL() == statements.map { $0 + "\n;\n" }.joined())
    #expect(try Schema(tables: []).renderDDL() == "")
  }

  @Test func renderedScriptCreatesEveryObjectAlsoWhenAViewEndsInAComment() async throws {
    let schema = Schema(
      tables: TestDatabase.runningTables + [Tag.self],
      views: [CommentedView.self, CustomerEvent.self]
    )
    let db = try Database.openInMemory()
    try await db.execScript(try schema.renderDDL())
    let objects = try await TestDatabase.strings(
      #"SELECT "name" FROM "sqlite_schema" WHERE "name" NOT LIKE 'sqlite_%' ORDER BY "type", "name""#,
      on: db
    )
    #expect(
      objects == [
        "idx_attributes_user_file_id", "idx_tag_created_at", "idx_user_file_file_id", "idx_user_file_user_id",
        "uq_tag_owner_id_label", "attributes", "file", "tag", "user", "user_file", "v_commented", "v_custom_data",
      ]
    )
    // Each stored view text equals the rendered one.
    for view in schema.views {
      let stored = try await TestDatabase.strings(
        "SELECT \"sql\" FROM \"sqlite_schema\" WHERE \"name\" = '\(view.tableName)'",
        on: db
      )
      let select = try view.definition.renderedSelect()
      #expect(stored == ["CREATE VIEW \(quotedSQLIdentifier(view.tableName)) AS \(select)"])
    }
    #expect(try CommentedView.definition.renderedSelect().hasSuffix("-- newest first"))
    // The tables are usable: the generated statements run against them.
    _ = try await RunningRows.insert(on: db)
    #expect(try await TestDatabase.loadAll(CommentedView.self, orderBy: #""name""#, on: db).count == 2)
  }

  // MARK: View definitions (rule 19)

  @Test func viewDefinitionEndsAtTheFirstTopLevelSemicolon() throws {
    #expect(try ViewDefinition.sql("SELECT 1;").renderedSelect() == "SELECT 1")
    #expect(try ViewDefinition.sql("SELECT 1 ;  \n").renderedSelect() == "SELECT 1")
    #expect(try ViewDefinition.sql("SELECT 1  \n").renderedSelect() == "SELECT 1")
    #expect(
      try ViewDefinition.sql("SELECT ';' AS a, \";\" AS b, `;` AS c, [;] AS d").renderedSelect().hasSuffix("[;] AS d")
    )
    #expect(try ViewDefinition.sql("SELECT 1 /* ; */ + 2; -- done").renderedSelect() == "SELECT 1 /* ; */ + 2")
    #expect(try ViewDefinition.sql("SELECT 1 -- a; b\n + 2").renderedSelect() == "SELECT 1 -- a; b\n + 2")
    #expect(try ViewDefinition.sql("SELECT 'it''s; fine'").renderedSelect() == "SELECT 'it''s; fine'")
  }

  @Test func viewDefinitionWithASecondStatementIsRejected() {
    #expect(throws: LoomORMError.unsupported("view definition must be one SELECT statement")) {
      try ViewDefinition.sql("SELECT 1; DROP TABLE x").renderedSelect()
    }
    #expect(throws: LoomORMError.unsupported("view definition must be one SELECT statement")) {
      try ViewDefinition.sql("SELECT 1;;").renderedSelect()
    }
  }

  // MARK: Created schema as SQLite reports it

  @Test func createdTablesMatchTheirDeclaration() async throws {
    let db = try await TestDatabase.open([User.self, File.self, Coverage.self, Membership.self, Group.self])
    let columns = try await db.tableInfo("coverage_item")
    #expect(columns.map(\.name) == Coverage.columnNames)
    let foreignKeys = try await db.foreignKeyList("coverage_item")
    #expect(Set(foreignKeys.map(\.table)) == ["user", "file", "legacy_user"])
    let indexes = try await db.indexList("coverage_item")
    #expect(indexes.filter { !$0.name.hasPrefix("sqlite_") }.count == 5)
    #expect(
      try await TestDatabase.scalar(
        Int.self,
        #"SELECT "strict" FROM pragma_table_list WHERE "name" = 'membership'"#,
        on: db
      )
        == 1
    )
  }
}

// MARK: - Schemas written by hand for the order and view tests

/// Two tables that reference each other (`09` §6.1 rule 8).
struct CycleA: TableRecord {
  var id: Int
  var otherID: Int?
  struct Columns: ColumnNamespace {
    let id: ColumnExpression<Int>
    let otherID: ColumnExpression<Int?>
    init(qualifier: String) {
      self.id = ColumnExpression("id", of: qualifier)
      self.otherID = ColumnExpression("other_id", of: qualifier)
    }
  }
  struct Draft: DraftProtocol {
    typealias OwningRecord = CycleA
    var id: Int?
    var otherID: Int?
    init(_ row: CycleA) {
      self.id = row.id
      self.otherID = row.otherID
    }
  }
  struct Patch: PatchProtocol {
    typealias OwningRecord = CycleA
    var otherID: Field<Int?> = .unset
    var assignments: [(column: String, binder: Database.ManagedBinder)] {
      if case .set(let value) = otherID { [(#""other_id""#, value.managedBinder)] } else { [] }
    }
  }
  static let tableName = "cycle_a"
  static let columnNames = ["id", "other_id"]
  static let columns = Columns(qualifier: "cycle_a")
  static let selectList = #""cycle_a"."id", "cycle_a"."other_id""#
  @DatabaseActor
  static func read(from stmt: borrowing StatementHandle, startingAt index: inout ManagedIndex) throws -> CycleA {
    CycleA(id: try Int.column(of: stmt, at: &index), otherID: try Int?.column(of: stmt, at: &index))
  }
  static let schema = TableSchema(
    name: "cycle_a",
    columns: [
      ColumnSchema(name: "id", storage: .integer, nullable: false),
      ColumnSchema(name: "other_id", storage: .integer, nullable: true),
    ],
    primaryKey: ["id"],
    foreignKeys: [
      ForeignKeySchema(columns: ["other_id"], target: CycleB.self, onDelete: .restrict, onUpdate: .cascade)
    ]
  )
  static let foreignKeys: [ForeignKeyDescriptor] = []
  static let insertSQL =
    #"INSERT INTO "cycle_a" ("id", "other_id") VALUES (?, ?) RETURNING "cycle_a"."id", "cycle_a"."other_id""#
  static let insertIfAbsentSQL =
    #"INSERT INTO "cycle_a" ("id", "other_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "cycle_a"."id", "cycle_a"."other_id""#
  static func insertBinder(_ draft: Draft) -> Database.ManagedBinder {
    { stmt, index in
      try Int?.bind(to: stmt, value: draft.id, at: &index)
      try Int?.bind(to: stmt, value: draft.otherID, at: &index)
    }
  }
  static func insertBinder(_ row: CycleA) -> Database.ManagedBinder { insertBinder(Draft(row)) }
}

struct CycleB: TableRecord {
  var id: Int
  var otherID: Int?
  struct Columns: ColumnNamespace {
    let id: ColumnExpression<Int>
    let otherID: ColumnExpression<Int?>
    init(qualifier: String) {
      self.id = ColumnExpression("id", of: qualifier)
      self.otherID = ColumnExpression("other_id", of: qualifier)
    }
  }
  struct Draft: DraftProtocol {
    typealias OwningRecord = CycleB
    var id: Int?
    var otherID: Int?
    init(_ row: CycleB) {
      self.id = row.id
      self.otherID = row.otherID
    }
  }
  struct Patch: PatchProtocol {
    typealias OwningRecord = CycleB
    var otherID: Field<Int?> = .unset
    var assignments: [(column: String, binder: Database.ManagedBinder)] {
      if case .set(let value) = otherID { [(#""other_id""#, value.managedBinder)] } else { [] }
    }
  }
  static let tableName = "cycle_b"
  static let columnNames = ["id", "other_id"]
  static let columns = Columns(qualifier: "cycle_b")
  static let selectList = #""cycle_b"."id", "cycle_b"."other_id""#
  @DatabaseActor
  static func read(from stmt: borrowing StatementHandle, startingAt index: inout ManagedIndex) throws -> CycleB {
    CycleB(id: try Int.column(of: stmt, at: &index), otherID: try Int?.column(of: stmt, at: &index))
  }
  static let schema = TableSchema(
    name: "cycle_b",
    columns: [
      ColumnSchema(name: "id", storage: .integer, nullable: false),
      ColumnSchema(name: "other_id", storage: .integer, nullable: true),
    ],
    primaryKey: ["id"],
    foreignKeys: [
      ForeignKeySchema(columns: ["other_id"], target: CycleA.self, onDelete: .restrict, onUpdate: .cascade)
    ]
  )
  static let foreignKeys: [ForeignKeyDescriptor] = []
  static let insertSQL =
    #"INSERT INTO "cycle_b" ("id", "other_id") VALUES (?, ?) RETURNING "cycle_b"."id", "cycle_b"."other_id""#
  static let insertIfAbsentSQL =
    #"INSERT INTO "cycle_b" ("id", "other_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "cycle_b"."id", "cycle_b"."other_id""#
  static func insertBinder(_ draft: Draft) -> Database.ManagedBinder {
    { stmt, index in
      try Int?.bind(to: stmt, value: draft.id, at: &index)
      try Int?.bind(to: stmt, value: draft.otherID, at: &index)
    }
  }
  static func insertBinder(_ row: CycleB) -> Database.ManagedBinder { insertBinder(Draft(row)) }
}

/// A view whose definition ends in a `--` comment (`09` §6.1 rule 8).
struct CommentedView: ViewRecord, Equatable {
  var name: String
  struct Columns: ColumnNamespace {
    let name: ColumnExpression<String>
    init(qualifier: String) {
      self.name = ColumnExpression("name", of: qualifier)
    }
  }
  static let tableName = "v_commented"
  static let columnNames = ["name"]
  static let columns = Columns(qualifier: "v_commented")
  static let selectList = #""v_commented"."name""#
  @DatabaseActor
  static func read(
    from stmt: borrowing StatementHandle,
    startingAt index: inout ManagedIndex
  ) throws -> CommentedView {
    CommentedView(name: try String.column(of: stmt, at: &index))
  }
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "user" -- newest first"#)
}
