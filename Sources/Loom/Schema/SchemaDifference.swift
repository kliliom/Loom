import LoomCore

/// One difference between the live database and `Schema`.
public enum SchemaDifference: Sendable, Hashable {
  /// A table of `Schema` does not exist in the database.
  /// `presentAs` is an entry of the table's `formerNames` under which a table exists in the
  /// database: a rename is pending. `nil` when there is none, and always `nil`
  /// in the strict comparison of `MigrationTesting`, which compares two databases.
  case missingTable(String, presentAs: String?)
  /// The database has a table that `Schema` does not list. A warning.
  case extraTable(String)
  /// A column of the model does not exist in the table.
  /// `presentAs` is a `formerNames` entry found in the table instead: a rename is pending.
  case missingColumn(table: String, column: String, presentAs: String?)
  /// The table has a column the model does not declare. A warning.
  case extraColumn(table: String, column: String)
  /// The column's declared type does not map to the model's storage type. `actual` is the type
  /// name as the database declares it, empty when the column has none.
  case columnType(table: String, column: String, expected: SQLStorageType, actual: String)
  /// The column is `NOT NULL` where the model's is nullable (`expectedNullable` is `true`), or
  /// the reverse. Not reported for the rowid alias.
  case columnNullability(table: String, column: String, expectedNullable: Bool)
  /// The column's `DEFAULT` differs from the model's. Each side is the SQL text after `DEFAULT`,
  /// or `nil` for no default.
  case columnDefault(table: String, column: String, expected: String?, actual: String?)
  /// The primary-key columns differ, in membership or order. Names are compared without regard
  /// to ASCII case.
  case primaryKey(table: String, expected: [String], actual: [String])
  /// The key's `AUTOINCREMENT` keyword is present where the model has none, or the reverse.
  case autoincrement(table: String, expected: Bool)
  /// A foreign-key constraint that one side has and the other lacks. `detail`
  /// names the constraint and the side that lacks it.
  case foreignKey(table: String, detail: String)
  /// No index or `UNIQUE` constraint with these columns and this uniqueness exists.
  case missingIndex(table: String, columns: [String], unique: Bool)
  /// The table has an index the model does not declare or derive. A warning.
  case extraIndex(table: String, name: String)
  /// An index with the model's name exists but covers other columns or differs in uniqueness.
  /// `detail` says what was found and what was expected.
  case indexDefinition(table: String, name: String, detail: String)
  /// The table's `CHECK` constraints differ from the model's. Each side lists the expressions
  /// without `CHECK (` and `)`.
  case checks(table: String, expected: [String], actual: [String])
  /// The table is `STRICT` where the model is not, or the reverse. `expected` is the model's.
  case strict(table: String, expected: Bool)
  /// The table is `WITHOUT ROWID` where the model is not, or the reverse. `expected` is the
  /// model's.
  case withoutRowID(table: String, expected: Bool)
  /// A view of `Schema` does not exist in the database.
  case missingView(String)
  /// The database has a view that `Schema` does not list. A warning.
  case extraView(String)
  /// The view's result columns differ from the columns its record reads. `expected` are the
  /// record's, `actual` the view's.
  case viewColumns(view: String, expected: [String], actual: [String])
  /// The view exists but SQLite cannot compile it: its definition names a table or column
  /// that does not exist. `message` is SQLite's text.
  case invalidView(view: String, message: String)
  /// A trigger that exists in one database and not in the other, or whose text differs;
  /// `detail` says which. Reported only by the strict comparison of `MigrationTesting`;
  /// `validateSchema` does not look at triggers, because no model declares one.
  case trigger(table: String, name: String, detail: String)
  /// A virtual table whose stored `CREATE VIRTUAL TABLE` text, normalised, differs between the
  /// two databases. Reported only by the strict comparison of `MigrationTesting`; a
  /// virtual table present in one database only is `missingTable`, with `presentAs` `nil`, or
  /// `extraTable`.
  case virtualTable(table: String, expected: String, actual: String)
  /// Not a difference but a note on the list it is in: the names of the migrations this run of
  /// `migrate` had committed, in the order they ran, before the DEBUG comparison inside the
  /// last pending migration failed. They are not rolled back, and the other
  /// differences may come from any of them. First element of the list when present. Never
  /// reported by `validateSchema` and never part of an unwrapped `.schemaMismatch`.
  case committedMigrations([String])

  /// `true` for differences that only add to what the model needs (extra tables, columns,
  /// indexes, views). The strict comparison of `MigrationTesting` treats these as failures too.
  /// `false` for `committedMigrations`.
  public var isWarning: Bool {
    switch self {
    case .extraTable, .extraColumn, .extraIndex, .extraView:
      return true
    case .missingTable, .missingColumn, .columnType, .columnNullability, .columnDefault, .primaryKey,
      .autoincrement, .foreignKey, .missingIndex, .indexDefinition, .checks, .strict, .withoutRowID,
      .missingView, .viewColumns, .invalidView, .trigger, .virtualTable, .committedMigrations:
      return false
    }
  }

  /// The line `LoomORMError.schemaMismatch` prints for this difference (`11-errors.md` §3,
  /// "`schemaMismatch` lines"). Names and schema text only, never a column value.
  var line: String {
    func list(_ names: [String]) -> String { names.isEmpty ? "none" : names.joined(separator: ", ") }
    func checkList(_ bodies: [String]) -> String {
      bodies.isEmpty ? "none" : bodies.map { "CHECK (\($0))" }.joined(separator: ", ")
    }
    switch self {
    case .missingTable(let table, let presentAs):
      if let presentAs {
        return "table \(table) is missing; table \(presentAs) exists (rename pending)"
      }
      return "table \(table) is missing"
    case .extraTable(let table):
      return "table \(table) is not declared"
    case .missingColumn(let table, let column, let presentAs):
      if let presentAs {
        return "column \(table).\(column) is missing; column \(table).\(presentAs) exists (rename pending)"
      }
      return "column \(table).\(column) is missing"
    case .extraColumn(let table, let column):
      return "column \(table).\(column) is not declared"
    case .columnType(let table, let column, let expected, let actual):
      return "column \(table).\(column): type \(actual.isEmpty ? "none" : actual), expected \(expected.rawValue)"
    case .columnNullability(let table, let column, let expectedNullable):
      return expectedNullable
        ? "column \(table).\(column) is NOT NULL, expected nullable"
        : "column \(table).\(column) is nullable, expected NOT NULL"
    case .columnDefault(let table, let column, let expected, let actual):
      return "column \(table).\(column): default \(actual ?? "none"), expected \(expected ?? "none")"
    case .primaryKey(let table, let expected, let actual):
      return "table \(table): primary key (\(list(actual))), expected (\(list(expected)))"
    case .autoincrement(let table, let expected):
      return expected ? "table \(table): AUTOINCREMENT is missing" : "table \(table): AUTOINCREMENT is not declared"
    case .foreignKey(let table, let detail):
      return "table \(table): foreign key: \(detail)"
    case .missingIndex(let table, let columns, let unique):
      return "table \(table): \(unique ? "unique index" : "index") on (\(list(columns))) is missing"
    case .extraIndex(let table, let name):
      return "index \(name) on \(table) is not declared"
    case .indexDefinition(let table, let name, let detail):
      return "index \(name) on \(table): \(detail)"
    case .checks(let table, let expected, let actual):
      return "table \(table): checks \(checkList(actual)), expected \(checkList(expected))"
    case .strict(let table, let expected):
      return expected
        ? "table \(table) is not STRICT, expected STRICT" : "table \(table) is STRICT, expected not STRICT"
    case .withoutRowID(let table, let expected):
      return expected
        ? "table \(table) is a rowid table, expected WITHOUT ROWID"
        : "table \(table) is WITHOUT ROWID, expected a rowid table"
    case .missingView(let view):
      return "view \(view) is missing"
    case .extraView(let view):
      return "view \(view) is not declared"
    case .viewColumns(let view, let expected, let actual):
      return "view \(view): columns (\(list(actual))), expected (\(list(expected)))"
    case .invalidView(let view, let message):
      return "view \(view) does not compile: \(message)"
    case .trigger(let table, let name, let detail):
      return "trigger \(name) on \(table): \(detail)"
    case .virtualTable(let table, let expected, let actual):
      return "virtual table \(table): \(actual), expected \(expected)"
    case .committedMigrations(let names):
      return "Migrations committed earlier in this run and not rolled back: \(names.joined(separator: ", "))"
    }
  }
}
