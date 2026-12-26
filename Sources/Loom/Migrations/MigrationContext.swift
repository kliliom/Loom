import LoomCore

/// The API available inside a migration body. Name-based: it holds no `Database` and offers no
/// way to reach one, so a body cannot use `@Table` types: those describe the current schema,
/// and a migration must keep working on the schema of its own time.
///
/// Isolated to `DatabaseActor`, like the body that receives it. A call from the body does not
/// leave the actor, so a step that awaits nothing else runs from `BEGIN` to `COMMIT` with no
/// other task in between. The builder closures of `createTable` and
/// `rebuildTable` are called synchronously on the actor and need not be `@Sendable`.
@DatabaseActor
public struct MigrationContext: Sendable {
  let connection: Database
  let state: MigrationStepState
  let run: MigrationRun

  init(database: Database, state: MigrationStepState, run: MigrationRun) {
    self.connection = database
    self.state = state
    self.run = run
  }

  /// `CREATE TABLE` from a builder, followed by the builder's indexes.
  public func createTable(
    _ name: String,
    strict: Bool = true,
    withoutRowID: Bool = false,
    _ build: (inout TableBuilder) -> Void
  ) async throws {
    var builder = TableBuilder()
    build(&builder)
    let schema = builder.schema(named: name, strict: strict, withoutRowID: withoutRowID)
    try await connection.exec(raw: try schema.createTableSQL())
    for index in schema.createIndexSQL() {
      try await connection.exec(raw: index)
    }
  }

  /// `ALTER TABLE` operations.
  public func alterTable(_ name: String) -> AlterTable {
    AlterTable(database: connection, table: name)
  }

  /// `DROP TABLE`, with `IF EXISTS` when `ifExists` is `true`. SQLite drops the table's indexes
  /// and triggers with it.
  public func dropTable(_ name: String, ifExists: Bool = false) async throws {
    try await connection.exec(raw: "DROP TABLE \(ifExists ? "IF EXISTS " : "")\(quotedSQLIdentifier(name))")
  }

  /// `CREATE INDEX name ON table (columns)`, `UNIQUE` when `unique` is `true` and with
  /// `IF NOT EXISTS` when `ifNotExists` is `true`. `name` is used as given; an index a model
  /// declares is named `idx_<table>_<cols>`, or `uq_<table>_<cols>` when unique.
  public func createIndex(
    _ name: String,
    on table: String,
    columns: [String],
    unique: Bool = false,
    ifNotExists: Bool = false
  ) async throws {
    try await connection.exec(
      raw: "CREATE \(unique ? "UNIQUE " : "")INDEX \(ifNotExists ? "IF NOT EXISTS " : "")"
        + "\(quotedSQLIdentifier(name)) ON \(quotedSQLIdentifier(table)) (\(TableSchema.quotedList(columns)))"
    )
  }

  /// `DROP INDEX`, with `IF EXISTS` when `ifExists` is `true`.
  public func dropIndex(_ name: String, ifExists: Bool = false) async throws {
    try await connection.exec(raw: "DROP INDEX \(ifExists ? "IF EXISTS " : "")\(quotedSQLIdentifier(name))")
  }

  /// SQLite's table rebuild, for changes `ALTER TABLE` cannot make: the new table is created
  /// under a temporary name, filled from the old one, and renamed after the old one is
  /// dropped. The table's own indexes and triggers are created again, and the `AUTOINCREMENT`
  /// counter is kept. `copying` says where
  /// each column of the new table gets its values. A new column that no entry names gets its
  /// default; an old column that no entry reads is dropped. `strict` and `withoutRowID` are
  /// the options of the new table, as in `createTable`; they are not taken from the old one,
  /// so a table declared `@Table(strict: false)` or `@Table(withoutRowID: true)` is rebuilt
  /// with the same arguments.
  public func rebuildTable(
    _ name: String,
    strict: Bool = true,
    withoutRowID: Bool = false,
    _ build: (inout TableBuilder) -> Void,
    copying: [ColumnCopy]
  ) async throws {
    var builder = TableBuilder()
    build(&builder)
    let db = connection
    let schema = builder.schema(named: name, strict: strict, withoutRowID: withoutRowID)
    let quotedName = quotedSQLIdentifier(name)

    // Step 1: remember the table's own indexes and triggers and its AUTOINCREMENT mark. Rows
    // with a NULL `sql` are the automatic indexes of constraints.
    let remembered = try await db.query(
      raw: """
        SELECT "type", "name", "sql" FROM "sqlite_schema" WHERE "tbl_name" = ? COLLATE NOCASE \
        AND "type" IN ('index', 'trigger') AND "sql" IS NOT NULL
        """,
      binding: name
    ) { stmt, index, _ in
      (
        type: try String.column(of: stmt, at: &index),
        name: try String.column(of: stmt, at: &index),
        sql: try String.column(of: stmt, at: &index)
      )
    }
    let rememberedSequence = try await Self.sequence(of: name, on: db)

    // Step 2: the new table under a temporary name, without indexes.
    var temporary = schema
    temporary.name = name + "_loom_new"
    let quotedTemporary = quotedSQLIdentifier(temporary.name)
    try await db.exec(raw: try temporary.createTableSQL())

    // Step 3: copy.
    if !copying.isEmpty {
      try await db.exec(
        raw: "INSERT INTO \(quotedTemporary) (\(TableSchema.quotedList(copying.map(\.target)))) "
          + "SELECT \(copying.map(\.source).joined(separator: ", ")) FROM \(quotedName)"
      )
    }

    // Step 4: drop the old table.
    try await db.exec(raw: "DROP TABLE \(quotedName)")

    // Step 5: rename. With `legacy_alter_table` off SQLite compiles every trigger of the
    // schema here and fails on one that mentions the table just dropped.
    try await run.withLegacyAlterTable {
      try await db.exec(raw: "ALTER TABLE \(quotedTemporary) RENAME TO \(quotedName)")
    }

    // Step 6: the builder's indexes, under the names the model gives them.
    for index in schema.createIndexSQL() {
      try await db.exec(raw: index)
    }

    // Step 7: each remembered index whose name is still free, then each remembered trigger.
    let present = Set(
      try await db.query(raw: #"SELECT "name" FROM "sqlite_schema" WHERE "type" = 'index'"#) { stmt, index, _ in
        SQLName.folded(try String.column(of: stmt, at: &index))
      }
    )
    for index in remembered where index.type == "index" && !present.contains(SQLName.folded(index.name)) {
      try await db.exec(raw: index.sql)
    }
    for trigger in remembered where trigger.type == "trigger" {
      try await db.exec(raw: trigger.sql)
    }

    // Step 8: `CREATE TRIGGER` does not resolve a trigger's body; `EXPLAIN` compiles a
    // statement together with the triggers it would fire and executes none of it.
    let assignments = schema.columns.map { column in
      "\(quotedSQLIdentifier(column.name)) = \(quotedSQLIdentifier(column.name))"
    }.joined(separator: ", ")
    try await db.exec(raw: "EXPLAIN INSERT INTO \(quotedName) DEFAULT VALUES")
    if !assignments.isEmpty {
      try await db.exec(raw: "EXPLAIN UPDATE \(quotedName) SET \(assignments)")
    }
    try await db.exec(raw: "EXPLAIN DELETE FROM \(quotedName)")

    // Step 9: without this, ids of deleted rows would be handed out again.
    if let rememberedSequence, schema.autoincrement {
      if try await Self.sequence(of: name, on: db) != nil {
        try await db.exec(
          raw: #"UPDATE "sqlite_sequence" SET "seq" = max("seq", ?) WHERE "name" = ? COLLATE NOCASE"#,
          binding: rememberedSequence,
          name
        )
      } else {
        try await db.exec(
          raw: #"INSERT INTO "sqlite_sequence" ("name", "seq") VALUES (?, ?)"#,
          binding: name,
          rememberedSequence
        )
      }
    }
  }

  /// The table's row in `sqlite_sequence`, if that table and the row exist.
  private static func sequence(of table: String, on db: Database) async throws -> Int64? {
    let exists = try await db.query(
      raw: #"SELECT count(*) FROM "sqlite_schema" WHERE "type" = 'table' AND "name" = 'sqlite_sequence'"#
    ) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
    guard exists.first ?? 0 > 0 else { return nil }
    return try await db.query(
      raw: #"SELECT "seq" FROM "sqlite_sequence" WHERE "name" = ? COLLATE NOCASE"#,
      binding: table
    ) { stmt, index, _ in try Int64?.column(of: stmt, at: &index) }.first.flatMap { $0 }
  }

  /// Creates a view that `Schema` does not list. Views of `Schema` are never created in a
  /// migration: after the last migration the migrator creates them from their current
  /// definitions. With `ifNotExists`, nothing happens when a view of that name exists or was
  /// set aside when the body started (the migrator removes every view while a body runs and
  /// puts it back afterwards).
  public func createView(_ name: String, sql: String, ifNotExists: Bool = false) async throws {
    if ifNotExists {
      if state.index(ofViewNamed: name) != nil { return }
      if try await Migrator.objectExists(named: name, on: connection) { return }
    }
    try await connection.exec(raw: "CREATE VIEW \(quotedSQLIdentifier(name)) AS \(sql)")
  }

  /// Drops a view for good: one this body created, or one that was set aside when the body
  /// started, which is then not put back. A raw `DROP VIEW` cannot do the
  /// latter, because no view exists while a body runs.
  public func dropView(_ name: String, ifExists: Bool = false) async throws {
    let setAside = state.index(ofViewNamed: name)
    if let setAside {
      state.views[setAside].dropped = true
    }
    // With a view that was set aside, one the body created under the same name goes as well.
    let quietly = ifExists || setAside != nil
    try await connection.exec(raw: "DROP VIEW \(quietly ? "IF EXISTS " : "")\(quotedSQLIdentifier(name))")
  }

  /// Runs one statement. Interpolated values are bound, as in any `SQLStatement`. Throws
  /// `LoomORMError.unsupported` before the statement is prepared when it is `BEGIN`, `COMMIT`,
  /// `END` or `ROLLBACK`: the migrator owns the transaction. `SAVEPOINT`,
  /// `RELEASE` and `ROLLBACK TO` pass.
  public func execute(_ statement: SQLStatement) async throws {
    try Self.refuseTransactionControl(statement.sql)
    try await connection.exec(statement)
  }

  /// Runs a multi-statement script through LoomCore `execScript`. The text is executed as is;
  /// it cannot bind values. The migrator owns the transaction: a `COMMIT`, `END` or `ROLLBACK`
  /// in the script is refused by LoomCore before it runs, and a `BEGIN` fails in SQLite because
  /// a transaction is already open. Either way the migration rolls back.
  ///
  /// Named differently from `execute(_:)` on purpose. With one name for both, a string literal
  /// with an interpolation would resolve to the `String` overload and splice the value into
  /// the SQL text.
  public func executeScript(_ script: String) async throws {
    try await connection.execScript(script)
  }

  /// Reads rows during a data migration. Refuses transaction control as `execute(_:)` does.
  public func fetch<each V: Bindable>(
    _ statement: SQLStatement,
    as: (repeat each V).Type
  ) async throws -> [(repeat each V)] {
    try Self.refuseTransactionControl(statement.sql)
    return try await connection.query(statement) { stmt, index, _ in
      (repeat try (each V).column(of: stmt, at: &index))
    }
  }

  private static func refuseTransactionControl(_ sql: String) throws {
    if SQLText.isTransactionControl(sql) {
      throw LoomORMError.unsupported(
        "a migration body cannot run BEGIN, COMMIT, END or ROLLBACK; the migrator owns the transaction"
      )
    }
  }
}

/// `ALTER TABLE` operations. Isolated to `DatabaseActor`, like `MigrationContext`.
@DatabaseActor
public struct AlterTable: Sendable {
  let connection: Database
  let table: String

  init(database: Database, table: String) {
    self.connection = database
    self.table = table
  }

  /// `ALTER TABLE … ADD COLUMN`. Throws `LoomORMError.unsupported` before the `ALTER TABLE`
  /// runs for three column shapes: `nullable: false` without a non-`NULL` default and
  /// a default that is not a literal, both of which SQLite accepts only while the table is
  /// empty; and, on a `STRICT` table, a literal default of another storage class than
  /// `storage`, which SQLite 3.54.0 accepts only while the table is empty and SQLite 3.43.2
  /// accepts always, storing the value as it is. The first two need `rebuildTable`; the third
  /// needs a literal of the column's own class. SQLite appends the column: it is the table's
  /// last, wherever the model declares it.
  public func addColumn(
    _ name: String,
    _ storage: SQLStorageType,
    nullable: Bool = true,
    default: String? = nil
  ) async throws {
    try await connection.exec(
      raw: try await addColumnSQL(name, storage, nullable: nullable, default: `default`)
    )
  }

  /// Adds a foreign-key column the way the model renders one: `ADD COLUMN … REFERENCES "table"
  /// ("column") ON DELETE … ON UPDATE …`, then `CREATE INDEX "idx_<table>_<name>"` unless
  /// `index` is `false`. Two statements. The restrictions of the plain form
  /// apply. Existing rows receive the default; when that value has no parent row, the
  /// migrator's foreign-key check fails the migration. The constraint is stored inline on the
  /// column, where a fresh install stores a table constraint; the pragmas, validation and the
  /// strict comparison report the two alike.
  public func addColumn(
    _ name: String,
    _ storage: SQLStorageType,
    nullable: Bool = true,
    default: String? = nil,
    references table: String,
    column: String,
    onDelete: ForeignKeyAction = .restrict,
    onUpdate: ForeignKeyAction = .cascade,
    index: Bool = true
  ) async throws {
    let sql = try await addColumnSQL(name, storage, nullable: nullable, default: `default`)
    try await connection.exec(
      raw: sql + " REFERENCES \(quotedSQLIdentifier(table)) (\(quotedSQLIdentifier(column))) "
        + "ON DELETE \(onDelete.rawValue) ON UPDATE \(onUpdate.rawValue)"
    )
    if index {
      let indexName = TableSchema.defaultIndexName(table: self.table, columns: [name], unique: false)
      try await connection.exec(
        raw: "CREATE INDEX \(quotedSQLIdentifier(indexName)) ON \(quotedSQLIdentifier(self.table)) "
          + "(\(quotedSQLIdentifier(name)))"
      )
    }
  }

  /// The checks of §6.15 rule 51 and the statement up to the column's default.
  private func addColumnSQL(
    _ name: String,
    _ storage: SQLStorageType,
    nullable: Bool,
    default defaultSQL: String?
  ) async throws -> String {
    let literal = defaultSQL.map { SQLLiteral($0) }
    if !nullable, defaultSQL == nil || literal == .some(.null) {
      throw LoomORMError.unsupported("addColumn: a NOT NULL column needs a literal default; use rebuildTable")
    }
    if defaultSQL != nil, literal == .some(nil) {
      throw LoomORMError.unsupported("addColumn: the default must be a literal; use rebuildTable")
    }
    // The one statement `addColumn` runs before the `ALTER TABLE`. A table that the list does
    // not have is left to SQLite's `no such table`.
    var strict = true
    if storage == .any || literal != nil {
      let tables = try await connection.tableList()
      if let info = tables.first(where: { SQLName.equal($0.name, table) && $0.type != "view" }) {
        strict = info.strict
        if strict, let literal = literal ?? nil, !literal.fits(storage) {
          throw LoomORMError.unsupported("addColumn: the default does not have the column's storage class")
        }
      }
    }

    var sql = "ALTER TABLE \(quotedSQLIdentifier(table)) ADD COLUMN \(quotedSQLIdentifier(name))"
    // Outside STRICT tables `ANY` is a type name with NUMERIC affinity (§6.1 rule 7).
    if strict || storage != .any {
      sql += " \(storage.rawValue)"
    }
    if !nullable {
      sql += " NOT NULL"
    }
    if let defaultSQL {
      sql += " DEFAULT \(defaultSQL)"
    }
    return sql
  }

  /// SQLite 3.25+. Rewrites the name in the table's indexes and checks, in triggers, and in
  /// the `REFERENCES` clauses of child tables. No view text is rewritten, because no view
  /// exists while a body runs: the migrator sets every view aside before the body and puts it
  /// back afterwards, and it creates the views of `Schema` from their current definitions
  /// after the last migration.
  public func renameColumn(_ from: String, to: String) async throws {
    try await connection.exec(
      raw: "ALTER TABLE \(quotedSQLIdentifier(table)) RENAME COLUMN \(quotedSQLIdentifier(from)) "
        + "TO \(quotedSQLIdentifier(to))"
    )
  }

  /// SQLite 3.35+. Throws `LoomORMError.unsupported` before the `ALTER TABLE` runs when the
  /// column is the child side of a foreign key. SQLite decides that case by
  /// how the key was written: it refuses a column of a table-level `FOREIGN KEY` constraint,
  /// which is what a fresh install renders, and drops one whose `REFERENCES` clause is inline,
  /// which is what `addColumn(references:)` writes. SQLite also refuses a column that is part
  /// of the primary key, `UNIQUE`, indexed, named in a `CHECK`, in the `WHERE` of a partial
  /// index, in a generated column or in a trigger; a column that other tables reference is a
  /// key or `UNIQUE` column and is refused as such. Use `rebuildTable` for all of these.
  public func dropColumn(_ name: String) async throws {
    let foreignKeys = try await connection.foreignKeyList(table)
    if foreignKeys.contains(where: { SQLName.equal($0.from, name) }) {
      throw LoomORMError.unsupported("dropColumn: the column is part of a foreign key; use rebuildTable")
    }
    try await connection.exec(
      raw: "ALTER TABLE \(quotedSQLIdentifier(table)) DROP COLUMN \(quotedSQLIdentifier(name))"
    )
  }

  /// Renames the table and rewrites the `REFERENCES` clauses of child tables and the triggers
  /// that mention it. This is SQLite's behaviour with `legacy_alter_table` off, which the
  /// migrator sets for the whole run.
  public func rename(to newName: String) async throws {
    try await connection.exec(
      raw: "ALTER TABLE \(quotedSQLIdentifier(table)) RENAME TO \(quotedSQLIdentifier(newName))"
    )
  }
}
