import LoomCore

/// SQLite storage types valid in `STRICT` tables.
public enum SQLStorageType: String, Sendable, Hashable {
  /// `INTEGER`.
  case integer = "INTEGER"
  /// `REAL`.
  case real = "REAL"
  /// `TEXT`.
  case text = "TEXT"
  /// `BLOB`.
  case blob = "BLOB"
  /// `ANY`: the column stores every value as given. Rendered without a type name in a table
  /// that is not `STRICT`, where the name `ANY` would give the column NUMERIC affinity.
  case any = "ANY"

  /// Maps a LoomCore `defaultSQLStorageType` spelling to a STRICT type:
  /// `INTEGER`/`INT`/`BOOLEAN` → `.integer`; `REAL`/`DOUBLE`/`FLOAT` → `.real`; `TEXT` → `.text`;
  /// `BLOB` → `.blob`; anything else → `.any`.
  public static func strict(_ declared: String) -> SQLStorageType {
    switch SQLName.folded(declared) {
    case "integer", "int", "boolean": return .integer
    case "real", "double", "float": return .real
    case "text": return .text
    case "blob": return .blob
    default: return .any
    }
  }
}

/// `ON DELETE` / `ON UPDATE` actions. The raw value is the SQL keyword.
public enum ForeignKeyAction: String, Sendable, Hashable {
  /// `NO ACTION`: the change fails if the constraint is still violated when the statement ends.
  case noAction = "NO ACTION"
  /// `RESTRICT`: the change to the parent row fails at once while child rows reference it.
  case restrict = "RESTRICT"
  /// `SET NULL`: the child's key columns become `NULL`.
  case setNull = "SET NULL"
  /// `SET DEFAULT`: the child's key columns take their column defaults.
  case setDefault = "SET DEFAULT"
  /// `CASCADE`: child rows are deleted with the parent, or follow its new key.
  case cascade = "CASCADE"
}

/// One column of a table schema.
public struct ColumnSchema: Sendable, Hashable {
  /// The column name, unquoted.
  public var name: String
  /// The type the column is declared with.
  public var storage: SQLStorageType
  /// `false` renders `NOT NULL`. A column of a table-level primary key is rendered `NOT NULL`
  /// whatever this says, and the rowid alias (`INTEGER PRIMARY KEY`) never is.
  public var nullable: Bool
  /// Rendered verbatim after `DEFAULT`; a literal (`0`, `TRUE`, `1.0`, `'x'`, `X'dead'`) or a
  /// parenthesised expression. For a model column the macro fills it from `@Column(default:)`:
  /// the SQL literal of a `.value`, or the text of a `.sql` in parentheses.
  public var defaultSQL: String?
  /// `true` renders `UNIQUE` on the column. `@Column(unique: true)` sets it.
  public var unique: Bool
  /// Earlier names of the column (`@Column(formerly:)`). Read by schema validation only: a
  /// missing column found under one of them is reported with `presentAs`. Nothing renames a
  /// column because of this list.
  public var formerNames: [String]
  /// A column. Nothing is validated here; the values are rendered as given.
  public init(
    name: String,
    storage: SQLStorageType,
    nullable: Bool,
    defaultSQL: String? = nil,
    unique: Bool = false,
    formerNames: [String] = []
  ) {
    self.name = name
    self.storage = storage
    self.nullable = nullable
    self.defaultSQL = defaultSQL
    self.unique = unique
    self.formerNames = formerNames
  }
}

/// A foreign-key constraint. Exactly one of `target` and `targetTable` is set.
public struct ForeignKeySchema: Sendable {
  /// The referencing columns of this table, in the order of the target's columns.
  public var columns: [String]
  /// A Loom table record; `tableName` and `schema.primaryKey` are read when rendering.
  public var target: (any TableRecord.Type)?
  /// An explicit table name for `@Column(references: .table(_:column:))`.
  public var targetTable: String?
  /// Explicit target columns; `nil` means the target's primary key.
  public var targetColumns: [String]?
  /// The `ON DELETE` action.
  public var onDelete: ForeignKeyAction
  /// The `ON UPDATE` action.
  public var onUpdate: ForeignKeyAction
  /// `false` for `@Column(index: false)`: `createIndexSQL()` derives no index for these columns.
  public var index: Bool
  /// A key that references a Loom table record: its primary key, or `targetColumns` when given.
  public init(
    columns: [String],
    target: any TableRecord.Type,
    targetColumns: [String]? = nil,
    onDelete: ForeignKeyAction = .restrict,
    onUpdate: ForeignKeyAction = .cascade,
    index: Bool = true
  ) {
    self.columns = columns
    self.target = target
    self.targetTable = nil
    self.targetColumns = targetColumns
    self.onDelete = onDelete
    self.onUpdate = onUpdate
    self.index = index
  }
  /// A key that references a table by name, with the referenced columns spelled out.
  public init(
    columns: [String],
    targetTable: String,
    targetColumns: [String],
    onDelete: ForeignKeyAction = .restrict,
    onUpdate: ForeignKeyAction = .cascade,
    index: Bool = true
  ) {
    self.columns = columns
    self.target = nil
    self.targetTable = targetTable
    self.targetColumns = targetColumns
    self.onDelete = onDelete
    self.onUpdate = onUpdate
    self.index = index
  }
}

/// An index. `name` defaults to `idx_<table>_<col1>_<col2>` or `uq_<table>_…` when unique.
public struct IndexSchema: Sendable, Hashable {
  /// The indexed columns, in index order.
  public var columns: [String]
  /// `true` renders `CREATE UNIQUE INDEX`.
  public var unique: Bool
  /// The index name; `nil` means the default name built from the table and `columns`.
  public var name: String?
  /// An index on `columns`.
  public init(columns: [String], unique: Bool = false, name: String? = nil) {
    self.columns = columns
    self.unique = unique
    self.name = name
  }
}

/// Everything needed to create and validate one table.
public struct TableSchema: Sendable {
  /// The table name, unquoted.
  public var name: String
  /// Earlier names of the table (`@Table(_:formerly:)`). Read by `validateSchema` only: a
  /// missing table found under one of them is reported with `presentAs`.
  /// Nothing renames a table because of this list, and `rebuildTable` does not read it.
  public var formerNames: [String]
  /// The columns, in the order `CREATE TABLE` lists them.
  public var columns: [ColumnSchema]
  /// The primary-key columns, in key order; empty for a table without a primary key. A single
  /// column of `.integer` storage is rendered inline as `INTEGER PRIMARY KEY`, the rowid alias;
  /// any other key as a table-level `PRIMARY KEY (…)`.
  public var primaryKey: [String]
  /// `true` renders `AUTOINCREMENT` on an inline `INTEGER PRIMARY KEY`. Not rendered for any
  /// other key.
  public var autoincrement: Bool
  /// The foreign-key constraints, rendered at table level in this order.
  public var foreignKeys: [ForeignKeySchema]
  /// Declared indexes, unique or not: `@Column(index: true)`, `#Index` and `#Unique` fill this.
  /// The entries a model declares are in source order of the struct body: that of
  /// `@Column(index: true)` at the position of its property, that of a freestanding `#Index`
  /// or `#Unique` at its own position. `@Column(unique: true)` adds no entry: it
  /// sets `ColumnSchema.unique`. Foreign-key indexes are not listed here either:
  /// `createIndexSQL()` derives them and renders them after the declared ones.
  public var indexes: [IndexSchema]
  /// Table-level `UNIQUE (…)` constraints. Only `TableBuilder.unique` produces these; on a
  /// model, `#Unique` expresses multi-column uniqueness as a unique index. The
  /// macros always pass `[]`.
  public var uniques: [[String]]
  /// `CHECK` expressions, rendered verbatim. `@Table(checks:)` fills this.
  public var checks: [String]
  /// `true` renders the `STRICT` table option. The default of `@Table` and of the initialiser.
  public var strict: Bool
  /// `true` renders the `WITHOUT ROWID` table option.
  public var withoutRowID: Bool

  /// A table. Nothing is validated here; `createTableSQL()` renders the values as given.
  public init(
    name: String,
    formerNames: [String] = [],
    columns: [ColumnSchema],
    primaryKey: [String] = [],
    autoincrement: Bool = false,
    foreignKeys: [ForeignKeySchema] = [],
    indexes: [IndexSchema] = [],
    uniques: [[String]] = [],
    checks: [String] = [],
    strict: Bool = true,
    withoutRowID: Bool = false
  ) {
    self.name = name
    self.formerNames = formerNames
    self.columns = columns
    self.primaryKey = primaryKey
    self.autoincrement = autoincrement
    self.foreignKeys = foreignKeys
    self.indexes = indexes
    self.uniques = uniques
    self.checks = checks
    self.strict = strict
    self.withoutRowID = withoutRowID
  }
}

/// Name comparison as SQLite does it: only the ASCII letters fold (`09` §6.18 rule 59).
enum SQLName {
  static func folded(_ name: String) -> String {
    String(
      String.UnicodeScalarView(
        name.unicodeScalars.map { scalar in
          (65...90).contains(scalar.value) ? Unicode.Scalar(UInt8(scalar.value + 32)) : scalar
        }
      )
    )
  }

  static func equal(_ lhs: String, _ rhs: String) -> Bool { folded(lhs) == folded(rhs) }

  /// `true` when `columns` are the first columns of `other`, in order.
  static func isPrefix(_ columns: [String], of other: [String]) -> Bool {
    columns.count <= other.count && zip(columns, other).allSatisfy { equal($0, $1) }
  }
}
