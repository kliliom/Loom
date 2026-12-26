import LoomCore

/// Builds a `TableSchema` by name.
public struct TableBuilder: Sendable {
  var columns: [ColumnSchema] = []
  var primaryKey: [String] = []
  var autoincrement = false
  var foreignKeys: [ForeignKeySchema] = []
  var indexes: [IndexSchema] = []
  var uniques: [[String]] = []
  var checks: [String] = []

  init() {}

  /// Adds a column, after the ones added so far.
  ///
  /// - Parameters:
  ///   - name: the column name, unquoted.
  ///   - storage: the column's type. On a table that is not `STRICT`, `.any` renders no type name.
  ///   - nullable: `false`, the default, renders `NOT NULL`.
  ///   - default: SQL rendered verbatim after `DEFAULT`: a literal (`0`, `'x'`) or a
  ///     parenthesised expression. Raw SQL (trusted, from source).
  ///   - unique: renders `UNIQUE` on the column.
  public mutating func column(
    _ name: String,
    _ storage: SQLStorageType,
    nullable: Bool = false,
    default: String? = nil,
    unique: Bool = false
  ) {
    columns.append(
      ColumnSchema(name: name, storage: storage, nullable: nullable, defaultSQL: `default`, unique: unique)
    )
  }

  /// Sets the primary key, replacing an earlier call. One column of `.integer` storage renders
  /// inline as `INTEGER PRIMARY KEY`, the rowid alias, with `AUTOINCREMENT` when `autoincrement`
  /// is `true`. Any other key renders as a table-level `PRIMARY KEY (…)` whose columns are
  /// `NOT NULL`; `autoincrement` is not rendered for it.
  public mutating func primaryKey(_ columns: String..., autoincrement: Bool = false) {
    primaryKey = columns
    self.autoincrement = autoincrement
  }

  /// Adds a table-level `FOREIGN KEY (columns) REFERENCES table (targetColumns)` constraint and,
  /// like the macros, an index `idx_<table>_<cols>` on `columns`, unless they are the leading
  /// columns of the primary key, of a unique constraint or column, or of another index. Pass
  /// `index: false` to leave the columns unindexed.
  public mutating func foreignKey(
    _ columns: [String],
    references table: String,
    columns targetColumns: [String],
    onDelete: ForeignKeyAction = .restrict,
    onUpdate: ForeignKeyAction = .cascade,
    index: Bool = true
  ) {
    foreignKeys.append(
      ForeignKeySchema(
        columns: columns,
        targetTable: table,
        targetColumns: targetColumns,
        onDelete: onDelete,
        onUpdate: onUpdate,
        index: index
      )
    )
  }

  /// A table-level `UNIQUE (…)` constraint. No model declares one: `#Unique` renders a unique
  /// index. On a table listed in `Schema` write `index(…, unique: true)` instead, otherwise
  /// `assertMigratedSchemaMatchesFresh` fails: a fresh install has a unique index where the
  /// migrated database has a constraint.
  public mutating func unique(_ columns: String...) {
    uniques.append(columns)
  }

  /// Adds a table-level `CHECK (sql)` constraint. `sql` is the expression without the
  /// parentheses, rendered verbatim. Raw SQL (trusted, from source).
  public mutating func check(_ sql: String) {
    checks.append(sql)
  }

  /// An index named as the model names it: `idx_<table>_<cols>`, or `uq_<table>_<cols>` when
  /// unique, unless `name` is given.
  public mutating func index(_ columns: String..., unique: Bool = false, name: String? = nil) {
    indexes.append(IndexSchema(columns: columns, unique: unique, name: name))
  }

  /// The schema of the table the builder describes.
  func schema(named name: String, strict: Bool, withoutRowID: Bool) -> TableSchema {
    TableSchema(
      name: name,
      columns: columns,
      primaryKey: primaryKey,
      autoincrement: autoincrement,
      foreignKeys: foreignKeys,
      indexes: indexes,
      uniques: uniques,
      checks: checks,
      strict: strict,
      withoutRowID: withoutRowID
    )
  }
}

/// One column of a rebuilt table and where its values come from.
public struct ColumnCopy: Sendable {
  /// The new column.
  var target: String
  /// The SQL its values are selected with: a quoted column or an expression.
  var source: String

  /// The new column `to` receives the old column `from`.
  public static func column(_ from: String, to: String) -> ColumnCopy {
    ColumnCopy(target: to, source: quotedSQLIdentifier(from))
  }

  /// The new column `to` receives `sql`, an expression evaluated on each old row: for example
  /// `CAST("size" AS INTEGER)` to change a column's type in a `STRICT` table. Raw SQL
  /// (trusted, from source).
  public static func expression(_ sql: String, to: String) -> ColumnCopy {
    ColumnCopy(target: to, source: sql)
  }
}
