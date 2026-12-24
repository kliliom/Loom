import LoomCore

/// SQLite storage types valid in `STRICT` tables.
public enum SQLStorageType: String, Sendable, Hashable {
  case integer = "INTEGER"
  case real = "REAL"
  case text = "TEXT"
  case blob = "BLOB"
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

/// `ON DELETE` / `ON UPDATE` actions.
public enum ForeignKeyAction: String, Sendable, Hashable {
  case noAction = "NO ACTION"
  case restrict = "RESTRICT"
  case setNull = "SET NULL"
  case setDefault = "SET DEFAULT"
  case cascade = "CASCADE"
}

/// One column of a table schema.
public struct ColumnSchema: Sendable, Hashable {
  public var name: String
  public var storage: SQLStorageType
  public var nullable: Bool
  /// Rendered verbatim after `DEFAULT`; a literal (`0`, `TRUE`, `1.0`, `'x'`, `X'dead'`) or a
  /// parenthesised expression. For a model column the macro fills it as `01` §6.9 says.
  public var defaultSQL: String?
  public var unique: Bool
  public var formerNames: [String]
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
  public var columns: [String]
  /// A Loom table record; `tableName` and `schema.primaryKey` are read when rendering.
  public var target: (any TableRecord.Type)?
  /// An explicit table name for `@Column(references: .table(_:column:))`.
  public var targetTable: String?
  /// Explicit target columns; `nil` means the target's primary key.
  public var targetColumns: [String]?
  public var onDelete: ForeignKeyAction
  public var onUpdate: ForeignKeyAction
  /// `false` for `@Column(index: false)`: no index is derived for these columns (§6.1 rule 6).
  public var index: Bool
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
  public var columns: [String]
  public var unique: Bool
  public var name: String?
  public init(columns: [String], unique: Bool = false, name: String? = nil) {
    self.columns = columns
    self.unique = unique
    self.name = name
  }
}

/// Everything needed to create and validate one table.
public struct TableSchema: Sendable {
  public var name: String
  /// Earlier names of the table (`@Table(_:formerly:)`). Read by `validateSchema` only: a
  /// missing table found under one of them is reported with `presentAs` (§6.4 rule 24).
  /// Nothing renames a table because of this list, and `rebuildTable` does not read it.
  public var formerNames: [String]
  public var columns: [ColumnSchema]
  public var primaryKey: [String]
  public var autoincrement: Bool
  public var foreignKeys: [ForeignKeySchema]
  /// Declared indexes, unique or not: `@Column(index: true)`, `#Index` and `#Unique` fill this.
  /// The entries a model declares are in source order of the struct body: that of
  /// `@Column(index: true)` at the position of its property, that of a freestanding `#Index`
  /// or `#Unique` at its own position (`01` §3.6). `@Column(unique: true)` adds no entry: it
  /// sets `ColumnSchema.unique` (§6.1 rule 5). Foreign-key indexes are not listed here either:
  /// `createIndexSQL()` derives them and renders them after the declared ones (§6.1 rule 6).
  public var indexes: [IndexSchema]
  /// Table-level `UNIQUE (…)` constraints. Only `TableBuilder.unique` produces these; on a
  /// model, `#Unique` expresses multi-column uniqueness as a unique index (§6.1 rule 5). The
  /// macros always pass `[]`.
  public var uniques: [[String]]
  /// `CHECK` expressions, rendered verbatim. `@Table(checks:)` fills this.
  public var checks: [String]
  public var strict: Bool
  public var withoutRowID: Bool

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
