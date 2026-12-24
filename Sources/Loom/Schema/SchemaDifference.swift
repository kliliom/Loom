import LoomCore

/// One difference between the live database and `Schema`.
public enum SchemaDifference: Sendable, Hashable {
  /// `presentAs` is an entry of the table's `formerNames` under which a table exists in the
  /// database: a rename is pending (§6.4 rule 24). `nil` when there is none, and always `nil`
  /// in the strict comparison of `MigrationTesting`, which compares two databases.
  case missingTable(String, presentAs: String?)
  /// A warning.
  case extraTable(String)
  /// `presentAs` is a `formerNames` entry found in the table instead: a rename is pending.
  case missingColumn(table: String, column: String, presentAs: String?)
  /// A warning.
  case extraColumn(table: String, column: String)
  case columnType(table: String, column: String, expected: SQLStorageType, actual: String)
  case columnNullability(table: String, column: String, expectedNullable: Bool)
  case columnDefault(table: String, column: String, expected: String?, actual: String?)
  case primaryKey(table: String, expected: [String], actual: [String])
  /// The key's `AUTOINCREMENT` keyword is present where the model has none, or the reverse.
  case autoincrement(table: String, expected: Bool)
  /// A foreign-key constraint that one side has and the other lacks (§6.4 rule 24). `detail`
  /// names the constraint and the side that lacks it.
  case foreignKey(table: String, detail: String)
  /// No index or `UNIQUE` constraint with these columns and this uniqueness exists.
  case missingIndex(table: String, columns: [String], unique: Bool)
  /// A warning.
  case extraIndex(table: String, name: String)
  /// An index with the model's name exists but covers other columns or differs in uniqueness.
  /// `detail` says what was found and what was expected.
  case indexDefinition(table: String, name: String, detail: String)
  case checks(table: String, expected: [String], actual: [String])
  case strict(table: String, expected: Bool)
  case withoutRowID(table: String, expected: Bool)
  case missingView(String)
  /// A warning.
  case extraView(String)
  case viewColumns(view: String, expected: [String], actual: [String])
  /// The view exists but SQLite cannot compile it: its definition names a table or column
  /// that does not exist. `message` is SQLite's text.
  case invalidView(view: String, message: String)
  /// A trigger that exists in one database and not in the other, or whose text differs;
  /// `detail` says which. Reported only by the strict comparison of `MigrationTesting`
  /// (§6.16); `validateSchema` does not look at triggers, because no model declares one.
  case trigger(table: String, name: String, detail: String)
  /// A virtual table whose stored `CREATE VIRTUAL TABLE` text, normalised, differs between the
  /// two databases. Reported only by the strict comparison of `MigrationTesting` (§6.16); a
  /// virtual table present in one database only is `missingTable`, with `presentAs` `nil`, or
  /// `extraTable`.
  case virtualTable(table: String, expected: String, actual: String)
  /// Not a difference but a note on the list it is in: the names of the migrations this run of
  /// `migrate` had committed, in the order they ran, before the DEBUG comparison inside the
  /// last pending migration failed (§6.3 rule 21). They are not rolled back, and the other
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
