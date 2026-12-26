# 01 — Models and macros

## 1. Purpose

This spec defines how a Swift struct becomes a Loom model: the `@Table`, `@View`, `@Column`, `@Transient` and `@Relation` attributes, the `#Index` and `#Unique` declarations, the protocols the generated code conforms to, the naming conventions, the column type system, and the exact code the macros emit. Every other spec consumes the members defined here (`Columns`, `Draft`, `Patch`, `schema`, the static SQL constants, `read(from:startingAt:)`).

## 2. Requirements

1. MUST: `@Table` applies to a `struct` and generates everything needed to read, insert, update, upsert and delete rows without any hand-written SQL or `Codable` conformance.
2. MUST: `@View("name")` applies to a `struct` and generates everything needed to read rows of a view. It MUST NOT generate write support.
3. MUST: every stored property with an explicit type annotation is a column unless it is a relationship, carries `@Transient`, or is a computed, `static`, or `lazy` property.
4. MUST: generated SQL lists every column explicitly in declaration order and never uses `SELECT *`.
5. MUST: rows are decoded positionally through LoomCore `Bindable.column(of:at:)` with a `ManagedIndex`; no reflection, no `Codable`.
6. MUST: the access level of the annotated type propagates to every generated member and extension member.
7. MUST: default names are snake_case singular for tables and snake_case for columns; `@Table("…")` and `@Column("…")` override them.
8. MUST: every type that conforms to LoomCore `Bindable` is a valid column type, including `Optional`, `RawRepresentable` enums, `Array`/`Dictionary` (JSON), `JSONBindable` types, `UUID`, `Date`, `Data`, and `TextDate`.
9. MUST: nullability is derived from the Swift type: `T?` columns are nullable, `T` columns are `NOT NULL`.
10. MUST: a column may declare a storage representation with `@Column(as:)` so the Swift property type and the SQL type differ (for example `Date` stored as `TextDate`).
11. MUST: the macro emits compile-time diagnostics for every unsupported shape listed in §6.6 rather than silently ignoring the property.
12. MUST: generated identifiers are reserved; a user property named like a generated member is a diagnostic.
13. MUST: `Equatable` is added unless the type already states the conformance, in its inheritance clause or in an extension. `Hashable` MUST NOT be added: a model is `Hashable` only when its author writes the conformance (§6.5).
14. SHOULD: macro output stays small; per-column work is emitted as data (`schema`, `columnNames`) and static strings, not as per-column functions.
15. MUST: everything the migrator creates for a table on a fresh install comes from the model, and the model can declare: columns with their type, nullability and default; the primary key and `AUTOINCREMENT`; single-column foreign keys with their actions; single-column indexes and uniqueness with `@Column(index:)` / `@Column(unique:)`; multi-column and named indexes with `#Index` / `#Unique` in the struct body; `CHECK` constraints with `@Table(checks:)`; `STRICT` and `WITHOUT ROWID`. What a model cannot declare in 1.0 — a table-level `UNIQUE (…)` constraint (`#Unique` creates a unique index instead), a composite foreign key, a partial or expression index, a trigger — is not created from the model. A partial or expression index and a trigger are created twice, in `Migrator.seed` for fresh installs and in one migration for databases that already exist (`09-schema-and-migrations.md` §6.19 rule 60, §12 Q6 here). A table-level `UNIQUE (…)` constraint and a composite foreign key exist only on tables a migration builds outside `Schema` (`09` §6.1 rule 5, `09` §12 Q9).
16. MUST: `@View` rejects relationship-shaped properties with a diagnostic; views load no relationships in 1.0 (`05-relationships.md` §4.4).
17. MUST: a key-path argument (`@Relation(via:)`, `@Relation(inverse:)`, `#Index`, `#Unique`) is read as syntax and validated by the macro: the root and the final component must name what the argument is documented to name.
18. MAY: `@Table` accepts `strict: false` and `withoutRowID: true` to change DDL.
19. MUST: an initial value written on a column or `@Transient` property becomes the default argument of the matching parameter of the generated initializers (§6.1); a `let` with an initial value MUST be a diagnostic, because no initializer could assign it.
20. MUST: a stored property whose type is the enclosing type or its optional MUST be a diagnostic (`relation.selfToOne`): a struct cannot store itself, so a to-one self-reference is not expressible (`05-relationships.md` §6.7).
21. MUST: the generated code compiles for every property name outside the reserved names of §6.6; inside a generated body a stored member is read and assigned through `self.` (§6.8).
22. MUST: every column a generated statement reads is table-qualified; a column named as a target (`INSERT` column list, `SET` left-hand side, `ON CONFLICT` target) is bare (§5 rule 1).
23. MUST: a model for which a generated statement would be invalid SQL, or valid SQL with another meaning, is a diagnostic: a table named `excluded`, a model without a column, a table without an insertable column, `insert: false` on a primary-key column (§6.6).
24. MUST: `default: .value(v)` renders the same literal in every process, the text of LoomCore's `asSQLLiteral()` for `v` in its stored form; the accepted payloads and the generated expression are fixed in §6.9.
25. MUST: a model nested in another type is supported; the generated extensions name it by its qualified name (§6.4).
26. MUST: a written type or an initial value that uses `Self` compiles in every generated member: in the generated nested types, where `Self` would be the nested type, the macro writes the model's name in its place (§6.8 rule 6).
27. MUST: `OwningRecord`, the one type name the expansion declares inside `Draft` and `Patch`, is reserved: a model of that name, and a column or relationship whose written type begins with it, are diagnostics (§6.6, §6.8 rule 7).

## 3. Public API

### 3.1 Row decoding

```swift
import LoomCore

/// A type that can be decoded positionally from the current row of a prepared statement.
///
/// Conforming types read their columns in a fixed order, advancing `index` once per column,
/// using LoomCore's `Bindable.column(of:at:)`. Generated by `@Table` and `@View`; hand-written
/// conformances are the escape hatch for ad-hoc rows (see `03-query-dsl.md` §3.7).
public protocol RowDecodable: Sendable {
  @DatabaseActor
  static func read(from stmt: borrowing StatementHandle, startingAt index: inout ManagedIndex) throws -> Self
}
```

### 3.2 Column namespaces

```swift
/// A value whose stored properties are `LoomCore.ColumnExpression` instances, one per column of a
/// relation, all qualified by the same table name or alias.
///
/// `@Table` and `@View` generate a nested `Columns` type conforming to this protocol. Query
/// closures receive it as `$0`; `select` and `order` also take key paths into it.
public protocol ColumnNamespace: Sendable {
  /// Creates the namespace with every column qualified by `qualifier` (an unquoted table name
  /// or alias). The namespace quotes it when rendering.
  init(qualifier: String)
}
```

### 3.3 Records

```swift
/// Shared read side of tables and views.
///
/// A `Record` knows its relation name, its column names in decoding order, a namespace of typed
/// column expressions, a pre-rendered select list, and how to load its relationship properties.
///
/// `RowDecodable` and the `Columns` associated type (`Columns: ColumnNamespace`) are inherited
/// from `JoinedRecord` (`03-query-dsl.md` §3.4), the protocol that a record and, for the
/// nullable side of a left join, an optional record share.
public protocol Record: JoinedRecord, Equatable {
  /// Unquoted SQL name of the table or view.
  static var tableName: String { get }

  /// Unquoted SQL column names, in exactly the order `read(from:startingAt:)` consumes them.
  static var columnNames: [String] { get }

  /// Column expressions qualified by `tableName`.
  static var columns: Columns { get }

  /// Pre-rendered `"table"."a", "table"."b", …` for use in `SELECT` lists. Rendered once.
  static var selectList: String { get }

  /// `true` when the type declares at least one relationship property. Fetch paths read it to
  /// decide whether a fetch needs one transaction around the parent and child statements.
  ///
  /// A protocol requirement, not only an extension member: generic code (`From.hasRelationships`
  /// inside `Query`) must reach the value the macro generated, and a member that exists only in a
  /// protocol extension is dispatched statically to the default.
  static var hasRelationships: Bool { get }

  /// Fills relationship properties of `rows` in place. Default implementation does nothing.
  /// See `05-relationships.md`.
  @DatabaseActor
  static func loadRelationships(into rows: inout [Self], on database: Database) async throws
}

extension Record {
  public static var hasRelationships: Bool { false }
  public static func loadRelationships(into rows: inout [Self], on database: Database) async throws {}
}

/// A record backed by a table. Adds a schema, an insert type, a patch type, and the static
/// insert statements. Write methods live in `04-writes.md`.
public protocol TableRecord: Record {
  /// The insert type: every insertable column, with defaults where the schema has them.
  /// `DraftProtocol` (`04-writes.md` §3.1) names the draft's record as `OwningRecord`, so `db.insert(draft)` infers the entity.
  associatedtype Draft: DraftProtocol where Draft.OwningRecord == Self
  /// The partial-update type: one `Field` per updatable column, `.unset` or `.set(value)`.
  associatedtype Patch: PatchProtocol where Patch.OwningRecord == Self

  /// Macro-generated schema used for `CREATE TABLE` and validation. See `09-schema-and-migrations.md`.
  static var schema: TableSchema { get }
  /// Foreign keys inferred from typed `EntityID` columns. See `02-identifiers.md` §3.
  static var foreignKeys: [ForeignKeyDescriptor] { get }

  /// `INSERT INTO … VALUES (…) RETURNING <selectList>`.
  static var insertSQL: String { get }
  /// `INSERT INTO … VALUES (…) ON CONFLICT DO NOTHING RETURNING <selectList>`.
  static var insertIfAbsentSQL: String { get }
  /// Binds a draft's columns in `insertSQL` order.
  static func insertBinder(_ draft: Draft) -> Database.ManagedBinder
  /// Binds a full row's columns in `insertSQL` order.
  static func insertBinder(_ row: Self) -> Database.ManagedBinder
}

/// A record backed by a view. Read-only; the migrator creates the view from `definition`.
public protocol ViewRecord: Record {
  static var definition: ViewDefinition { get }
}
```

Where the other protocols and types named here are specified:

| Type | Spec |
|---|---|
| `Identified`, `EntityIdentifier`, `EntityID`, `ForeignKeyDescriptor` | `02-identifiers.md` §3 |
| `IdentifiedTableRecord`, `DraftProtocol`, `PatchProtocol`, `Field` | `04-writes.md` §3.1 |
| `TableSchema`, `ColumnSchema`, `ForeignKeySchema`, `IndexSchema`, `ViewDefinition` | `09-schema-and-migrations.md` §3.1 |

`Expression` in this spec set always means `LoomCore.Expression`; Foundation declares a type of the same name, which is why generated code spells the module (`00-overview.md`, Conventions).

### 3.4 Column representations

```swift
/// A `Bindable` wrapper that stores a Swift value in a different SQL shape.
///
/// `@Column(as: TextDate.self) var createdAt: Date` keeps `Date` in the model, renders the column
/// as `ColumnExpression<TextDate>`, binds `TextDate(createdAt)` and reads `TextDate.column(…).value`.
public protocol ColumnRepresentation: Bindable {
  associatedtype Value: Sendable
  init(_ value: Value)
  var value: Value { get }
}

/// LoomCore's `TextDate` already has `init(_ date: Date)` and `date`.
extension TextDate: ColumnRepresentation {
  public var value: Date { date }
}

/// Stores a `Codable` value as JSON text through LoomCore's `JSONBindable`.
public struct JSON<T: Codable & Sendable>: ColumnRepresentation, JSONBindable {
  public var value: T
  public init(_ value: T) { self.value = value }

  /// Single-value coding: the stored text is exactly `T`'s JSON. Written by hand, because the
  /// synthesised conformance of a one-property struct encodes `{"value": …}`.
  public init(from decoder: any Decoder) throws {
    value = try decoder.singleValueContainer().decode(T.self)
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(value)
  }
}

extension JSON: Equatable where T: Equatable {}
extension JSON: Hashable where T: Hashable {}

/// Stores a `UUID` as its 36-character text form in upper case
/// (`E621E1F8-C36C-495A-93FC-0C247A3E6E5F`), for schemas that keep UUIDs as strings.
public struct UUIDText: ColumnRepresentation, Hashable {
  public var value: UUID
  public init(_ value: UUID) { self.value = value }

  public static var defaultSQLStorageType: String { "TEXT" }

  /// Binds `value.uuidString`, which is upper case.
  @DatabaseActor
  public static func bind(to stmt: borrowing StatementHandle, value: UUIDText, at index: Int32) throws {
    try String.bind(to: stmt, value: value.value.uuidString, at: index)
  }

  /// Reads `TEXT` in either letter case. Text that is not a UUID string throws
  /// `LoomError.core(.typeMappingFailed, …)` with a message that holds no part of the text.
  @DatabaseActor
  public static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> UUIDText {
    let text = try String.column(of: stmt, at: index)
    guard let uuid = UUID(uuidString: text) else {
      throw LoomError.core(
        .typeMappingFailed,
        message: "Column at index \(index) holds text that is not a UUID string, cannot return UUIDText.")
    }
    return UUIDText(uuid)
  }

  /// The upper-case text as a string literal: `'E621E1F8-C36C-495A-93FC-0C247A3E6E5F'`.
  public func asSQLLiteral() throws -> String { try value.uuidString.asSQLLiteral() }
}

/// Stores a `Date` as whole milliseconds since 1970-01-01 00:00:00 UTC in an `INTEGER` column.
public struct EpochMilliseconds: ColumnRepresentation, Hashable, Comparable {
  /// The stored integer. Equality, hashing and order are those of this value.
  public var milliseconds: Int64
  public init(milliseconds: Int64) { self.milliseconds = milliseconds }

  /// Rounds to the nearest millisecond, a tie away from zero. A date that has no `Int64`
  /// millisecond value is clamped to `Int64.min` or `Int64.max`.
  public init(_ value: Date) {
    let scaled = (value.timeIntervalSince1970 * 1000).rounded()
    self.milliseconds = Int64(exactly: scaled) ?? (scaled < 0 ? .min : .max)
  }

  public var value: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

  public static var defaultSQLStorageType: String { Int64.defaultSQLStorageType }

  @DatabaseActor
  public static func bind(to stmt: borrowing StatementHandle, value: EpochMilliseconds, at index: Int32) throws {
    try Int64.bind(to: stmt, value: value.milliseconds, at: index)
  }

  @DatabaseActor
  public static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> EpochMilliseconds {
    EpochMilliseconds(milliseconds: try Int64.column(of: stmt, at: index))
  }

  /// The integer in decimal: `1700000000123`.
  public func asSQLLiteral() throws -> String { try milliseconds.asSQLLiteral() }

  public static func < (lhs: EpochMilliseconds, rhs: EpochMilliseconds) -> Bool {
    lhs.milliseconds < rhs.milliseconds
  }
}
```

Built-in representations shipped by Loom:

| Representation | Swift value | SQL storage | Notes |
|---|---|---|---|
| `TextDate` | `Date` | `TEXT` `YYYY-MM-DD HH:MM:SS.SSS` UTC | For `DEFAULT CURRENT_TIMESTAMP` columns |
| `JSON<T>` | any `Codable & Sendable` type | `TEXT` | Keys sorted (LoomCore's `JSONBindable` encoder uses `.sortedKeys`); queryable with LoomCore's `jsonExtract(_:as:)` / `jsonValue(_:as:)`. The record's synthesised `Equatable` needs `T: Equatable` |
| `UUIDText` | `UUID` | `TEXT`, the 36-character form in upper case | For schemas that store UUID strings. Reads either letter case; a predicate compares text (below) |
| `EpochMilliseconds` | `Date` | `INTEGER`, milliseconds since 1970-01-01 00:00:00 UTC | For schemas with millisecond timestamps. Rounds to the nearest millisecond (below) |

A representation type applies to optional columns too: `@Column(as: TextDate.self) var deletedAt: Date?` renders `ColumnExpression<TextDate?>`.

JSON-backed columns (`JSON<T>`, a type that declares `JSONBindable`, and LoomCore's `Array` / `Dictionary` conformances) fail with Foundation's errors, not with `LoomError`: binding a value that cannot be encoded throws `EncodingError` before the statement runs, and reading a row whose text is not valid JSON for `T` throws `DecodingError`. Both propagate unchanged through every Loom entry point (`11-errors.md` §6.3).

The representation is what queries see. `where { $0.createdAt > TextDate(cutoff) }` compares in the stored shape, and a projection returns the stored shape: `select(\.createdAt)` yields `TextDate?`, not `Date?` (`03-query-dsl.md` §6.3). Only whole-record decoding (`read`) converts back with `.value`.

`UUIDText` and `EpochMilliseconds` are built on LoomCore's `String` and `Int64` readers and binders. The rules below were checked by running both types against LoomCore 1.0.1 and SQLite 3.54.0.

**`UUIDText`.**

- It binds `value.uuidString`, the hyphenated 8-4-4-4-12 form in upper case, and the column's storage type is `TEXT`.
- It reads text in either letter case. `UUID(uuidString:)` decides what a UUID string is: text without hyphens, text in braces and text with characters after the 36th are refused.
- Refused text throws `LoomError.core(.typeMappingFailed, message: "Column at index <i> holds text that is not a UUID string, cannot return UUIDText.")`. The message carries the column index and no part of the stored text, which is the rule `12-loomcore-changes.md` §3.20 sets for LoomCore's own decode messages. A value of another storage class and a `NULL` read as non-optional throw the errors of LoomCore's `String` reader, which name `String`: `typeMappingFailed` with `Column at index 0 has storage class BLOB, cannot return String.` and `nullValue` with `Column at index 0 is NULL, cannot return String.`
- A predicate compares the stored text with the bound upper-case text, byte for byte. `where { $0.token == UUIDText(id) }` therefore does not match a row whose text another program wrote in lower case, although reading that row succeeds. A table that holds such rows is brought to upper case in a migration (`UPDATE "t" SET "token" = upper("token")`) before it is queried by that column.
- It is `Hashable` over the `UUID` and not `Comparable`, so `==` and `!=` are available on such a column and `<`, `>` are not (LoomCore's ordering operators require `Comparable`).
- `asSQLLiteral()` returns the upper-case text as a string literal, which is what `default: .value(v)` renders (§6.9).

**`EpochMilliseconds`.**

- The stored property is the integer, and the column's storage type is `INTEGER`. `init(_ value: Date)` computes `(value.timeIntervalSince1970 * 1000).rounded()`: the nearest millisecond, a tie away from zero. `1.2344` seconds becomes `1234`, `1.2346` becomes `1235`, `-0.0006` becomes `-1`. The product is a binary floating-point number, so a time written as a decimal half-millisecond is not necessarily a tie: `0.0005` seconds becomes `0` and `0.0015` becomes `2`.
- A date that has no `Int64` millisecond value, which means one beyond about 292 million years from 1970 or one whose interval is infinite or not a number, is clamped: `Int64.min` when the product is negative, `Int64.max` otherwise. `Date.distantPast` and `Date.distantFuture` are in range (`-62135769600000` and `64092211200000`).
- `value` is `Date(timeIntervalSince1970: Double(milliseconds) / 1000)`. An integer read from the database converts to a `Date` and back to the same integer (checked for two million random values within ±253 402 300 800 000 ms, which reaches the year 10000, and for 100 000 consecutive values).
- A `Date` loses what is finer than a millisecond on its way through the column. The row a write returns is decoded from `RETURNING`, so it carries the rounded date, which can differ from the date that was passed in.
- Equality, hashing and order are those of the integer, so two values compare in Swift as the database compares them.
- Reading uses LoomCore's `Int64` reader: a value of another storage class, `REAL` included even when it is integral, throws `typeMappingFailed` with `Column at index 0 has storage class REAL, cannot return Int64.`, and a `NULL` read as non-optional throws `nullValue`.
- `asSQLLiteral()` returns the integer in decimal.

### 3.5 Macros

```swift
/// Declares a table-backed model.
///
/// - Parameters:
///   - name: SQL table name. Default: snake_case singular of the type name.
///   - formerly: previous table names. Schema validation reads them: a table that is missing
///     under its current name and exists under one of these is reported as a pending rename
///     (`SchemaDifference.missingTable(_:presentAs:)`, `09-schema-and-migrations.md` §3.1).
///     Nothing else reads them, and they are never used to alter a database automatically.
///   - strict: emit `STRICT` in `CREATE TABLE`. Default `true`. With `false` the table is an
///     ordinary SQLite table: declared types are affinities, not constraints, and a column whose
///     storage is `.any` (a custom `Bindable` with an unknown type spelling) is rendered without
///     a type name, so SQLite stores its values untouched. The type name `ANY` is not used
///     there: outside `STRICT` tables it has NUMERIC affinity and would turn the text `'00123'`
///     into the integer `123` (`09-schema-and-migrations.md` §6.1 rule 7).
///   - withoutRowID: emit `WITHOUT ROWID`. Default `false`. Such tables cannot be observed
///     (see `07-observation.md`).
///   - checks: `CHECK` constraint bodies, trusted SQL from source, rendered verbatim as
///     `CHECK (<text>)` in declaration order.
@attached(member, names: named(ID), named(id), named(Live), named(Columns), named(Draft), named(Patch), named(init))
@attached(
  extension,
  conformances: Record, TableRecord, Identified, IdentifiedTableRecord, Equatable,
  names: arbitrary)
public macro Table(
  _ name: String? = nil,
  formerly: [String] = [],
  strict: Bool = true,
  withoutRowID: Bool = false,
  checks: [String] = []
) = #externalMacro(module: "LoomMacros", type: "TableMacro")

/// Declares a view-backed, read-only model. `name` is required because views are always created
/// by the migrator from the type's `definition`.
@attached(member, names: named(ID), named(id), named(Live), named(Columns), named(init))
@attached(extension, conformances: Record, ViewRecord, Identified, Equatable, names: arbitrary)
public macro View(_ name: String) = #externalMacro(module: "LoomMacros", type: "ViewMacro")

/// Customises one column. A marker: `TableMacro` reads its arguments; it expands to nothing.
///
/// Swift requires labelled arguments in declaration order, so `as:` comes before `default:`
/// and `default:` before `insert:` at every use.
@attached(peer)
public macro Column(
  _ name: String? = nil,
  formerly: [String] = [],
  as representation: (any ColumnRepresentation.Type)? = nil,
  primaryKey: Bool = false,
  autoincrement: Bool = false,
  unique: Bool = false,
  index: Bool? = nil,
  default: ColumnDefault? = nil,
  version: Bool = false,
  references: Reference = .inferred,
  onDelete: ForeignKeyAction = .restrict,
  onUpdate: ForeignKeyAction = .cascade,
  insert: Bool = true,
  update: Bool = true
) = #externalMacro(module: "LoomMacros", type: "ColumnMacro")

/// Excludes a stored property from the table. The property needs an explicit type, and either
/// an initial value or an optional type (§6.1).
@attached(peer)
public macro Transient() = #externalMacro(module: "LoomMacros", type: "TransientMacro")

/// Resolves relationship inference. Both arguments are rooted key-path literals
/// (`\Revision.fileID`, `\Document.authorID`); see `05-relationships.md` §3.
@attached(peer)
public macro Relation(via: AnyKeyPath? = nil, inverse: AnyKeyPath? = nil)
  = #externalMacro(module: "LoomMacros", type: "RelationMacro")

/// Declares an index over one or more columns of the enclosing `@Table` struct.
///
/// Written in the struct body. `Root` is the enclosing type, spelled by name or as `Self`
/// (`#Index<Self>(\.createdAt)`); each argument is a one-component key path to a column
/// property. A marker: it expands to nothing and `TableMacro` reads it from the member list.
///
/// ```swift
/// @Table
/// struct Tag {
///   typealias RawID = Int
///   var id: ID
///   var ownerID: User.ID
///   var label: String
///   var createdAt: Date
///
///   #Unique<Tag>(\.ownerID, \.label)
///   #Index<Tag>(\.createdAt)
/// }
/// ```
///
/// - Parameter name: index name. Default `idx_<table>_<col1>_<col2>`.
@freestanding(declaration)
public macro Index<Root: TableRecord>(_ columns: PartialKeyPath<Root>..., name: String? = nil)
  = #externalMacro(module: "LoomMacros", type: "IndexMacro")

/// Like `#Index`, but `CREATE UNIQUE INDEX`. Default name `uq_<table>_<col1>_<col2>`.
@freestanding(declaration)
public macro Unique<Root: TableRecord>(_ columns: PartialKeyPath<Root>..., name: String? = nil)
  = #externalMacro(module: "LoomMacros", type: "IndexMacro")

/// A column default, the argument of `@Column(default:)`.
///
/// The macro reads the argument as syntax and copies the payload; no `ColumnDefault` value exists
/// at run time (§6.9).
public enum ColumnDefault: Sendable {
  /// A constant of the property's type: a literal (`0`, `-1`, `1.5`, `true`, `"new"`) or a
  /// reference to a constant written with its type (`Status.draft`, `Limits.quota`). It becomes
  /// the default argument of the `Draft` parameter and, rendered with LoomCore's
  /// `asSQLLiteral()`, the column's `DEFAULT` literal.
  case value(any Bindable & Sendable)
  /// A SQL expression, written as a string literal. Trusted SQL from source: rendered as
  /// `DEFAULT (<text>)` in DDL and as `COALESCE(?, <text>)` in `INSERT`.
  case sql(String)
}

/// Foreign-key target override, the argument of `@Column(references:)`.
public enum Reference: Sendable {
  /// Infer from the written type: `X.ID` / `X.ID?` references `X`. The default.
  case inferred
  /// The column is a plain value even if its type is spelled `X.ID`: no constraint, no index,
  /// no `ForeignKeyDescriptor`. A sibling `X?` property is still a to-one relationship
  /// (`02-identifiers.md` §6.9).
  case none
  /// Reference a table that is not a Loom record, or a non-key column. Emits a schema constraint
  /// only; it never takes part in relationship resolution.
  case table(String, column: String)
}

```

`ForeignKeyAction` (`.noAction`, `.restrict`, `.setNull`, `.setDefault`, `.cascade`) is declared in `09-schema-and-migrations.md` §3.1.

Macro arguments are read as syntax; the plugin cannot evaluate expressions. Every argument MUST therefore be a literal: a string, a boolean, an array of string literals, a `.case` of the enums above, `Type.self`, or a key-path literal. The payload of `default: .value(…)` is the one argument the macro copies instead of reading; §6.9 lists the forms it accepts.

Why indexes are declarations in the body and not an argument of `@Table`: an attribute argument such as `@Table(indexes: [.unique(\Tag.ownerID)])` makes the compiler resolve `Tag.ownerID` while it is still resolving the attribute that generates `Tag`'s members, and it stops with `circular reference resolving attached macro 'Table'` (checked with Swift 6.4). A freestanding declaration inside the body is type-checked after the members exist, and the generic argument gives the key paths their root, so `\.ownerID` needs no prefix. `@Relation` arguments sit on a member, not on the type, and do not have the problem; they still need a root (`\Revision.fileID` or `\Self.fileID`) because `AnyKeyPath?` gives the compiler none.

### 3.6 Column argument semantics

| Argument | Effect on `Columns` | Effect on `Draft` | Effect on `Patch` | Effect on DDL |
|---|---|---|---|---|
| `_ name` | renders that name | — | — | column name |
| `primaryKey` | — | see `02-identifiers.md` | excluded | PK |
| `autoincrement` | — | `id: ID? = nil` | — | `AUTOINCREMENT` (Int keys only) |
| `unique` | — | — | — | inline `UNIQUE` on the column |
| `index` | — | — | — | `CREATE INDEX "idx_<table>_<column>"`. `nil` (the default) means: yes for a foreign-key column that no other index already covers (`09-schema-and-migrations.md` §6.1 rule 6), no for every other column |
| `default: .value(v)` | — | defaulted parameter `= v` | — | `DEFAULT <literal>`, the text of `v`'s `asSQLLiteral()` (§6.9) |
| `default: .sql(s)` | — | parameter typed `T?`, `= nil`; insert renders `COALESCE(?, s)`, so `nil` means "use the default" (`04-writes.md` §6.2) | — | `DEFAULT (s)` |
| `version` | — | excluded; insert writes the literal `0` and binds nothing for the column (§5 rule 4) | excluded | `INTEGER NOT NULL DEFAULT 0` |
| `references` / `onDelete` / `onUpdate` | — | — | — | FK clause |
| `as:` | `ColumnExpression<Repr>` | parameter stays `Value` | field stays `Field<Value>` | `Repr.defaultSQLStorageType` |
| `insert: false` | — | excluded; the column is absent from every `INSERT` column list. Refused on a primary-key column and when it would leave the table without an insertable column (§6.6) | — | — |
| `update: false` | — | — | excluded | — |

Table-level declarations:

| Declaration | Effect |
|---|---|
| `#Index<T>(\.a, \.b)` | `IndexSchema(columns: ["a", "b"])` in `schema.indexes` → `CREATE INDEX "idx_<table>_a_b"` |
| `#Unique<T>(\.a, \.b)` | `IndexSchema(columns: ["a", "b"], unique: true)` → `CREATE UNIQUE INDEX "uq_<table>_a_b"`. Multi-column uniqueness is always an index, never a table constraint, so a migration can add or drop it without rebuilding the table (`09` §6.1 rule 5) |
| `name:` on either | replaces the default index name |
| `@Table(checks: ["…"])` | `schema.checks` → one `CHECK (…)` per entry |

Column names in `IndexSchema` are the SQL names of the properties the key paths name (`\.ownerID` → `owner_id`, or the `@Column("…")` override).

**Order of `schema.indexes`.** The entries appear in source order of the struct body: `@Column(index: true)` contributes its entry at the position of its property, and `#Index` / `#Unique` contribute theirs at their own position. A struct that declares `#Unique<Tag>(\.ownerID, \.label)`, then `@Column(index: true) var createdAt: Date`, then `#Index<Tag>(\.label)` has `indexes: [IndexSchema(columns: ["owner_id", "label"], unique: true), IndexSchema(columns: ["created_at"]), IndexSchema(columns: ["label"])]`. `@Column(unique: true)` adds no entry: it is the column's inline `UNIQUE` (`ColumnSchema.unique`). The foreign-key indexes are not entries either: `createIndexSQL()` derives them and renders them after the declared ones (`09-schema-and-migrations.md` §3.1, §6.1 rule 6).

## 4. Macro expansion

### 4.1 `@Table` on the running example

Input:

```swift
@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var total: Int { size * count }
  var file: File?
  var attributes: [Attributes]
}
```

Member expansion (inserted into the struct body):

```swift
  typealias ID = Loom.EntityID<UserFile, UUID>
  typealias Live = Loom.Live<UserFile>

  init(
    id: ID,
    userID: User.ID,
    fileID: File.ID,
    size: Int,
    count: Int,
    file: File? = nil,
    attributes: [Attributes] = []
  ) {
    self.id = id
    self.userID = userID
    self.fileID = fileID
    self.size = size
    self.count = count
    self.file = file
    self.attributes = attributes
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let userID: LoomCore.ColumnExpression<User.ID>
    let fileID: LoomCore.ColumnExpression<File.ID>
    let size: LoomCore.ColumnExpression<Int>
    let count: LoomCore.ColumnExpression<Int>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
      self.size = LoomCore.ColumnExpression("size", of: qualifier)
      self.count = LoomCore.ColumnExpression("count", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = UserFile
    var id: ID
    var userID: User.ID
    var fileID: File.ID
    var size: Int
    var count: Int
    init(id: ID = ID(UUID()), userID: User.ID, fileID: File.ID, size: Int, count: Int) {
      self.id = id
      self.userID = userID
      self.fileID = fileID
      self.size = size
      self.count = count
    }
    init(_ row: UserFile) {
      self.init(id: row.id, userID: row.userID, fileID: row.fileID, size: row.size, count: row.count)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = UserFile
    var userID: Loom.Field<User.ID> = .unset
    var fileID: Loom.Field<File.ID> = .unset
    var size: Loom.Field<Int> = .unset
    var count: Loom.Field<Int> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.userID { result.append(("\"user_id\"", value.managedBinder)) }
      if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
      if case .set(let value) = self.size { result.append(("\"size\"", value.managedBinder)) }
      if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
      return result
    }
  }
```

Extension expansion (emitted after the struct):

```swift
extension UserFile: Loom.Record {
  static let tableName: String = "user_file"
  static let columnNames: [String] = ["id", "user_id", "file_id", "size", "count"]
  static let columns: Columns = Columns(qualifier: "user_file")
  static let selectList: String =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> UserFile {
    UserFile(
      id: try ID.column(of: stmt, at: &index),
      userID: try User.ID.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index),
      size: try Int.column(of: stmt, at: &index),
      count: try Int.column(of: stmt, at: &index),
      file: nil,
      attributes: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [UserFile], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
  }
}

extension UserFile: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""user_file"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#
}

extension UserFile: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "user_file",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "size", storage: .strict(Int.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \UserFile.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \UserFile.fileID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: draft.id, at: &index)
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
      try Int.bind(to: stmt, value: draft.size, at: &index)
      try Int.bind(to: stmt, value: draft.count, at: &index)
    }
  }
  static func insertBinder(_ row: UserFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try Int.bind(to: stmt, value: row.size, at: &index)
      try Int.bind(to: stmt, value: row.count, at: &index)
    }
  }
}

extension UserFile: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "user_file" WHERE "user_file"."id" = ?"#
  static let updateSQL: String =
    #"UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static func updateBinder(_ row: UserFile) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try File.ID.bind(to: stmt, value: row.fileID, at: &index)
      try Int.bind(to: stmt, value: row.size, at: &index)
      try Int.bind(to: stmt, value: row.count, at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "file_id" = "excluded"."file_id", "size" = "excluded"."size", "count" = "excluded"."count" RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let upsertUpdatesOnConflict = true
}

extension UserFile: Equatable {}
```

Notes on the expansion:

- `Loom.` and `LoomCore.` qualification is always emitted so user types named `Record`, `Columns`, `Database` or `Expression` do not shadow the library.
- Inside a generated body every stored member is read and assigned through `self.` (`self.size = …` in `Columns.init`, `= self.size` in `Patch.assignments`), so a column may have the name of a parameter or local of that body. §6.8 states the rule and what remains reserved.
- The extensions name the type as the compiler hands it to the extension macro, which is the qualified name for a nested type: `extension Outer.Inner: Loom.Record`, `-> Outer.Inner`, `inout [Outer.Inner]`, `\Outer.Inner.userID`. `UserFile` is declared at file scope, so its qualified name is its own name. The member expansion sits inside the struct and uses the bare name (`typealias OwningRecord = Inner`). §6.4 has the rule for nested models.
- `Identifiable` is not written anywhere: `Loom.Identified` refines it, so the `Identified` extension makes the type `Identifiable` (§6.5).
- Actor isolation is written out (`@LoomCore.DatabaseActor` on `read` and `loadRelationships`); the macro does not rely on isolation being inferred from the protocol requirement.
- `schema.indexes` holds only what the model declares (`@Column(index: true)`, `#Index`, `#Unique`), in source order (§3.6). The two foreign-key indexes of `UserFile` (`idx_user_file_user_id`, `idx_user_file_file_id`) are not listed: `TableSchema.createIndexSQL()` derives them from `foreignKeys` at render time, skipping any that another index covers (`09` §6.1 rule 6). `@Column(index: false)` on a foreign-key column is emitted as `ForeignKeySchema(…, index: false)`, which switches the derivation off for that key.
- `TableSchema(…)` is emitted with every argument spelled out, defaults included, so the expansion text does not depend on the initializer's default values. `ForeignKeySchema` carries `index:` only when it is `false`. `ColumnSchema` carries `defaultSQL:`, `unique:` and `formerNames:` only for a column that has a default, is `unique`, or has former names (§4.3 shows `defaultSQL:`).
- For a `private` or `fileprivate` struct the generated members carry no access modifier (§6.4).
- `read` passes `nil`/`[]` for relationship properties; `loadRelationships` fills them later (`05-relationships.md`). `property:` carries the Swift property name for error messages.
- `deleteByIDSQL` belongs to `IdentifiedTableRecord`, not `Identified`: a view can be `Identified` and cannot be deleted from.
- The members of the `IdentifiedTableRecord` extension are emitted in one order for every table: `versionColumn`, `deleteByIDSQL`, `updateSQL`, `updateBinder`, `upsertSQL`, `upsertUpdatesOnConflict`.
- `upsertUpdatesOnConflict` says which conflict clause `upsertSQL` ends in (§5 rule 6). It is written without a type annotation, `static let upsertUpdatesOnConflict = true`, and carries the access modifier of its neighbours.
- `Draft` and `Patch` name their record as `OwningRecord`, the associated type of `DraftProtocol` and `PatchProtocol` (`04-writes.md` §3.1). Inside the two types that name is the alias, which is why no copied type may begin with it (§6.8 rule 7).
- The key predicate is table-qualified in every by-key statement (`WHERE "user_file"."id" = ?`); §5 rule 1 says where a name is qualified and why.
- The `RETURNING` list equals `selectList` so the returned row decodes with the same `read`.
- `Equatable` is synthesised by the compiler over all stored properties, relationships and transients included. Two fetches of the same row with and without relationships loaded are therefore not equal; `07-observation.md` relies on this when it compares refetched values. The last extension is emitted only when the type does not already state `Equatable`; `Hashable` is never emitted (§6.5).

### 4.2 `@View` on the running example

Input:

```swift
@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}
```

Expansion:

```swift
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)

  init(name: String? = nil) {
    self.name = name
  }

  struct Columns: Loom.ColumnNamespace {
    let name: LoomCore.ColumnExpression<String?>
    init(qualifier: String) {
      self.name = LoomCore.ColumnExpression("other_name", of: qualifier)
    }
  }
}

extension CustomerEvent: Loom.Record {
  static let tableName: String = "v_custom_data"
  static let columnNames: [String] = ["other_name"]
  static let columns: Columns = Columns(qualifier: "v_custom_data")
  static let selectList: String = #""v_custom_data"."other_name""#
  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> CustomerEvent {
    CustomerEvent(name: try String?.column(of: stmt, at: &index))
  }
}

extension CustomerEvent: Loom.ViewRecord {}

extension CustomerEvent: Equatable {}
```

A `@View` without `static let definition` is a diagnostic. A view never gets `Draft`, `Patch`, `schema`, `foreignKeys` or write SQL.

Two rules differ from tables:

- **No relationships.** The classification of §6.1 runs on views too, and a property it would classify as a relationship is an error (`relation.onView`, `05-relationships.md` §4.5) instead of being loaded or silently turned into a column. A view may still have a column typed `File.ID`; fetch the `File` yourself.
- **Keys are declared, not enforced.** A view that declares a key in any of the forms of `02-identifiers.md` §4.1 (`typealias RawID` with `var id: ID`, a stored `var id: T`, or `@Column(primaryKey: true)`) becomes `Identified` (and through it `Identifiable`) and gets `ID`, `Live`, `primaryKeyColumns`, `primaryKeyPredicate`, `selectByIDSQL` and `existsByIDSQL`; `primaryKeyIsRowID` is always `false`. That enables `find`, `require`, `exists`, `observe(id)` and `Live` for the view. SQLite does not enforce uniqueness of a view's columns: the key is the author's promise that the `SELECT` yields at most one row per key value (`02` §6.13).

### 4.3 Representations, transients, defaults, version

Input:

```swift
@Table("audit_log", formerly: ["audit"])
public struct AuditEntry {
  public typealias RawID = Int
  public var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) public var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) public var payload: [String: String]
  @Column(update: false) public let actor: String
  @Column(version: true) public var revision: Int
  @Transient public var isSelected: Bool = false
}
```

Relevant generated members:

```swift
  public typealias ID = Loom.EntityID<AuditEntry, Int>

  public struct Columns: Loom.ColumnNamespace {
    public let id: LoomCore.ColumnExpression<ID>
    public let createdAt: LoomCore.ColumnExpression<TextDate?>
    public let payload: LoomCore.ColumnExpression<Loom.JSON<[String: String]>>
    public let actor: LoomCore.ColumnExpression<String>
    public let revision: LoomCore.ColumnExpression<Int>
    …
  }

  public struct Draft: Loom.DraftProtocol {
    public typealias OwningRecord = AuditEntry
    public var id: ID?
    public var createdAt: Date?
    public var payload: [String: String]
    public var actor: String
    public init(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String)
  }

  public struct Patch: Loom.PatchProtocol {
    public typealias OwningRecord = AuditEntry
    public var createdAt: Loom.Field<Date?> = .unset
    public var payload: Loom.Field<[String: String]> = .unset
    public init() {}
    public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
      if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
      return result
    }
  }

extension AuditEntry: Loom.Record {
  public static let tableName: String = "audit_log"
  public static let columnNames: [String] = ["id", "created_at", "payload", "actor", "revision"]
  @LoomCore.DatabaseActor
  public static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> AuditEntry {
    AuditEntry(
      id: try ID.column(of: stmt, at: &index),
      createdAt: try TextDate?.column(of: stmt, at: &index)?.value,
      payload: try Loom.JSON<[String: String]>.column(of: stmt, at: &index).value,
      actor: try String.column(of: stmt, at: &index),
      revision: try Int.column(of: stmt, at: &index)
    )
  }
}

extension AuditEntry: Loom.TableRecord {
  public static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "audit_log",
    formerNames: ["audit"],
    columns: [
      Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "created_at", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: "(CURRENT_TIMESTAMP)"),
      Loom.ColumnSchema(name: "payload", storage: .strict(Loom.JSON<[String: String]>.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "actor", storage: .strict(String.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "revision", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: "0"),
    ],
    primaryKey: ["id"],
    …
  )
  public static let insertSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
      try String.bind(to: stmt, value: draft.actor, at: &index)
    }
  }
}

extension AuditEntry: Loom.IdentifiedTableRecord {
  public static let versionColumn: String? = "revision"
  public static let deleteByIDSQL: String = #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ?"#
  public static let updateSQL: String =
    #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING …"#
  …
  public static let upsertUpdatesOnConflict = true
}
```

The `…` in the last extension stands for `updateBinder` and `upsertSQL`, which follow `updateSQL` in that order. `upsertSQL` for this type numbers its placeholders so that the conflict branch can reuse the bound `created_at` value; the full text of the extension is in `04-writes.md` §4.3 and the rule is §5 rule 6 below.

`ColumnSchema` carries `defaultSQL:` only for a column that has a default: the `.sql` text in one pair of parentheses, `"0"` for the version column, and for `default: .value(v)` an expression that renders the literal when `schema` is first read. A column declared `@Column(default: .value(0)) var count: Int` expands to

```swift
      Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: try! (0 as Int).asSQLLiteral()),
```

and its `Draft` parameter to `count: Int = 0`. §6.9 has the rule, the form with `as:` and the resulting texts.

The memberwise `init` includes `isSelected: Bool = false` as a defaulted parameter, copied from the property's initial value (§6.1); `read` does not pass transients and relies on that default. `actor` is a `let`: it is in `Draft` and `insertSQL`, excluded from `Patch` and `updateSQL` because of `update: false`; a `let` without `update: false` is still patchable (the row is a value; "updating" produces a new value).

## 5. Generated SQL

For `UserFile` (UUID key, no version):

| Constant | SQL |
|---|---|
| `selectList` | `"user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"` |
| `selectByIDSQL` | `SELECT <selectList> FROM "user_file" WHERE "user_file"."id" = ?` |
| `existsByIDSQL` | `SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?` |
| `deleteByIDSQL` | `DELETE FROM "user_file" WHERE "user_file"."id" = ?` |
| `insertSQL` | `INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING <selectList>` |
| `insertIfAbsentSQL` | `INSERT INTO "user_file" (…) VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING <selectList>` |
| `updateSQL` | `UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING <selectList>` |
| `upsertSQL` | `INSERT INTO "user_file" (…) VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "file_id" = "excluded"."file_id", "size" = "excluded"."size", "count" = "excluded"."count" RETURNING <selectList>` |

Rendering rules:

1. Identifiers are always double-quoted; embedded `"` is doubled. A column that a statement *reads* is table-qualified: in select lists, in `RETURNING`, in every `WHERE` (the key predicate and the version predicate) and on the right-hand side of the version bump (`"audit_log"."revision" + 1`). A column that a statement *names as a target* is bare, because SQLite's grammar takes only a column name there: the `INSERT` column list, the left-hand side of `SET`, and the `ON CONFLICT (…)` target. SQLite 3.54 rejects a qualified name in the first two (`near ".": syntax error`) and accepts one in a conflict target; Loom writes the bare form in all three. The static statements are literals in the expansion, so their text is exact: one space after each comma, none inside parentheses.

   Why a read is qualified: SQLite as shipped by Apple reads a double-quoted name that matches no column as a string literal. `SELECT 1 FROM "setting" WHERE "id" = ?` against a table without an `id` column then prepares, compares the text `'id'` with the parameter, and a `DELETE` of that shape deletes every row when the bound value is `'id'`. A qualified name cannot be read as a string: `"setting"."id"` fails at prepare with `no such column: setting.id`. Loom turns the string reading off on every connection it opens (`10-database-and-configuration.md` §6.1), but the generated statements also run on a connection opened with LoomCore alone (the Phase 1 tests of `13-roadmap.md`, tools), and there the qualified form is what makes a missing or renamed key column an error. In a target position SQLite never falls back to a string and reports a missing column itself: `no such column: nope` for `SET`, `table setting has no column named id` for the column list, `ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint` for the conflict target (all checked on SQLite 3.54 with the string reading on).
2. Column order everywhere is declaration order of the stored properties, skipping relationships and transients.
3. The `RETURNING` clause is the full qualified `selectList`, so the same `read` decodes the result.
4. `VALUES` slots are `?` except: a `.sql` default renders `COALESCE(?, <sql>)`; a version column renders the literal `0`. Columns marked `insert: false` are absent from the column list and from `VALUES`. The column list is never empty and always holds every primary-key column: the macro refuses a table without an insertable column and `insert: false` on a key column (§6.6). SQLite has no `INSERT INTO "t" () VALUES ()` (`near ")": syntax error`), its `DEFAULT VALUES` form takes no `ON CONFLICT` clause (`near "ON": syntax error`), and an upsert whose insert list lacks a rowid key never conflicts on it: SQLite assigns a fresh rowid and stores a second row (all three checked on SQLite 3.54).
5. `SET` lists every column that is not a primary key, not `update: false`, and not the version column; the version column, if present, is appended as `"v" = "t"."v" + 1` and the `WHERE` gains `AND "t"."v" = ?` (`t` is the table, rule 1). A type with a version column and no other updatable column renders `SET "v" = "t"."v" + 1` alone. A type with neither has nothing to update, and `UPDATE "t" SET WHERE …` is a syntax error in SQLite: for such a type `updateSQL` is the text of `selectByIDSQL` and `updateBinder` binds the key only, so `update(row)` reads the stored row and writes nothing (`04-writes.md` §6.3 rule 7). A link table whose columns are all key columns is the usual case (`Favorite`, `04-writes.md` §5.6).
6. `ON CONFLICT (<pk columns>)` lists every primary-key column. `DO UPDATE SET` lists the columns that are in both the insert list and the `SET` list of rule 5 (so not keys, not `update: false`, not `insert: false`), with `"excluded"."col"` as the source, followed by the version bump when there is a version column (`"v" = "t"."v" + 1`: in `DO UPDATE SET`, the table's own name addresses the stored row and `"excluded"` the row the insert proposed). When there is no such column and no version column, `DO NOTHING` is emitted instead (`04-writes.md` §6.7 rule 4). `"excluded"` is why a table cannot be named `excluded` (§6.2).

   `upsertUpdatesOnConflict` records which of the two clauses was emitted: `true` for `DO UPDATE SET`, `false` for `DO NOTHING`. It is a requirement of `IdentifiedTableRecord` (`04-writes.md` §3.1), and `upsert` and `save` read it when the statement returns no row. The macro writes it from the decision that chose the clause and does not derive it from `updateSQL`: a table whose non-key columns are all `insert: false` and updatable has a real `UPDATE` in `updateSQL` and a `DO NOTHING` upsert, because no column is in both the insert list and the `SET` list (`Stamp`, `04-writes.md` §5.7).

   A column with a `.sql` default is the exception to `"excluded"."col"`: `excluded` holds the `COALESCE`d value, so a row whose property is `nil` would overwrite a stored `NULL` with the default. For a type that has such a column, `upsertSQL` numbers every placeholder (`?1 … ?n`, in binder order) and that column's source is its own parameter (`"created_at" = ?2`). The binder is unchanged: it still binds `n` values in order, and SQLite lets a numbered parameter appear twice. The conflict branch then writes exactly what `update(row)` would.
7. `deleteByIDSQL` has no `RETURNING` clause: `delete(_:id:)` reads SQLite's change count to learn whether a row existed (`04-writes.md` §6.8 rule 1). `RETURNING` costs 3 to 4 µs per statement inside SQLite (LoomBench, 2026-12-26), and a delete has no row to return.
8. The macro never renders a user-supplied `default: .sql(…)` through binding; it is trusted SQL from source code, inlined once in DDL and in `COALESCE`.

## 6. Semantics and edge cases

### 6.1 Member classification

The macro walks the struct body once and classifies each binding of each `VariableDecl`. Whether a binding is stored is decided from its syntax:

- A binding is **stored** when it has no accessor block, or when its accessor block holds only `willSet` and `didSet` observers. `var name: String { didSet { … } }` is a column, with or without an initial value.
- A binding whose accessor block is a getter (`{ size * count }`, `get`, `get` with `set`) is **computed** and ignored.
- A declaration with several bindings yields one property per binding, and each binding is classified by its own annotation: `var x: Double, y: Double` is two columns. In `var x, y: Double` the annotation is attached to `y` alone, so `x` gets the diagnostic `'x' needs an explicit type annotation` (§6.6).

| Declaration | Classification |
|---|---|
| stored property whose written type is the enclosing type or its optional (`var parent: Node?`, `Optional<Node>`, `Self?` inside `Node`), whatever its attributes | error `relation.selfToOne` (`05-relationships.md` §4.4): a struct cannot store itself |
| stored `var`/`let` with explicit type `T` where `T` is not a record or `[Record]` shape | column |
| stored `var` typed `R?` where another column in the same struct is typed `R.ID` or `R.ID?` | to-one relationship (`05-relationships.md`) |
| stored `var` typed `[R]` without `@Column` | to-many relationship |
| stored `var`/`let` typed `[X]` with `@Column` | JSON array column. `[X]` must be `Bindable`; LoomCore provides that when `X: Bindable` and `[X]: Codable` (`Bindable+Array.swift`), and stores the array as JSON text |
| `@Transient` stored property | not a column; needs an explicit type and either an initial value or an optional type |
| computed property, `static`, `lazy`, function, initializer, nested type, `typealias` | ignored (an initializer with the signature of the generated one is a diagnostic, §6.6) |
| stored property with property wrapper or without type annotation | diagnostic |

Type matching for relationships is textual on the written type: the relationship's type with one `?` removed (`File`, `Models.File`) must equal, token for token, the text before `.ID` on a sibling column (`File.ID`, `Models.File.ID`). `Models.File?` does not match a sibling typed `File.ID`. When the spellings differ, or when two siblings match, `@Relation(via:)` names the sibling explicitly (`05-relationships.md` §4.4).

`@View` uses the same table with two changes: a row that yields a relationship is the error `relation.onView`, and `@Column` arguments that only make sense for tables are ignored with a warning (§6.6).

**The memberwise initializer and initial values.** The generated `init` has one parameter per stored property that is a column, a relationship or a transient, in declaration order, labelled with the property name. A parameter is required unless a row of this table gives it a default. Every transient has one, because `read` does not pass transients (a non-optional transient without an initial value is a diagnostic, §6.6):

| Property | Default argument of its `init` parameter |
|---|---|
| column, `var` with an initial value (`var count: Int = 0`) | the initial value, copied as written (`count: Int = 0`) |
| column, `var` of optional type without an initial value | `nil`, as in Swift's own memberwise initializer |
| column, `let` without an initial value | none: the parameter is required, also when the type is optional |
| relationship | `nil` (to-one) or `[]` (to-many); any other initial value is `relation.initializer` (`05-relationships.md` §4.5) |
| `@Transient var` | its initial value, or `nil` for an optional type without one |
| `@Transient let` of optional type without an initial value | `nil` |
| `let` with an initial value, column or transient | error: `'kind' is a 'let' with an initial value; make it a 'var' or remove the value` |

Rules:

1. The `let` case is an error because Swift lets such a property be initialised exactly once, by its own initial value; the generated `init` could not assign it (`immutable value 'self.kind' may only be initialized once`). A constant that is not stored in the table is a `static let` or a computed property.
2. `read(from:startingAt:)` passes every column and relationship explicitly and omits transients. An initial value therefore never takes part in decoding, and a transient always has its default after a fetch.
3. `Draft.init` copies an explicit initial value the same way, unless the key rules or `@Column(default:)` give that column another default (`04-writes.md` §4.1). `Draft` is a nested type, so a `Self` in the copied expression is written there as the model's name (§6.8 rule 6). It does not add the implicit `nil` of an optional `var`: an optional column without an initial value is a required `Draft` parameter, because a draft describes a row to create and a column the model gives no default is spelled out. Write `var note: String? = nil` to default it in both initializers. An initial value does not reach the database: it is a Swift-side default and renders no `DEFAULT` clause; `@Column(default:)` is the DDL default.
4. The copied expression becomes a default argument, so it must be valid as one. For a `public` model that means literals and `public` declarations only; the compiler reports anything else inside the expansion (`let 'fallback' is internal and cannot be referenced from a default argument value`).

### 6.2 Naming algorithm

Table name, when `@Table` has no name argument:

1. Take the type's base name (no module, no generics).
2. Split into words at lower→upper boundaries and at the end of an upper-case run that is followed by lower-case (`HTMLSnippet` → `HTML`, `Snippet`).
3. Lowercase and join with `_`. No pluralisation.

Column name, when `@Column` has no name argument: the same algorithm applied to the property name (`userID` → `user_id`, `htmlURL` → `html_url`, `URLString` → `url_string`, `size2x` → `size2x`, `id` → `id`).

Every name is validated, whether it was derived or written as an argument: non-empty, no NUL byte, not starting with `sqlite_` or `_loom_` (diagnostic `invalid SQL name`, §6.6).

A table cannot be named `excluded`, in any letter case, whether the name is derived (`struct Excluded`) or given (`@Table("EXCLUDED")`); the macro reports it (§6.6). Inside `ON CONFLICT … DO UPDATE`, SQLite gives the name `excluded` to the row the insert proposed, and it resolves a table of that name to the stored row instead: `"x" = "excluded"."x"` in `upsertSQL` (§5 rule 6) then assigns each column its own stored value, so `upsert` returns the old row and writes nothing, without an error (checked on SQLite 3.54, for `excluded` and `EXCLUDED`). A *column* named `excluded` is not affected (`"excluded" = "excluded"."excluded"` writes the proposed value), and neither is a view.

### 6.3 Column types

A column's Swift type `T` must conform to `LoomCore.Bindable`. The compiler checks this when the generated `read`, binders and `schema` compile; `Columns` does not check it, because `ColumnExpression<T>` places no constraint on `T`. A type that is not `Bindable` is therefore reported inside the expansion, as `type 'T' has no member 'column'` (in `read`) and `type 'T' has no member 'defaultSQLStorageType'` (in `schema`). The macro uses:

- `T.defaultSQLStorageType` (via `.strict(…)`, see `09-schema-and-migrations.md`) for DDL;
- `T?` or `Optional<T>` syntax for nullability (`Optional.defaultSQLStorageType` reports the wrapped type, so the macro must look at the syntax; an alias that hides the optional is not seen, §6.7);
- `T.column(of:at:)` and `T.bind(to:value:at:)` for decoding and binding.

When `@Column(as: R.self)` is present, `R` takes the place of `T` in `Columns`, DDL, `read` and binders, and the conversions `R(value)` / `.value` are inserted. For optional columns the macro wraps with `map`.

Supported out of the box (every LoomCore `Bindable`): `Int`, `Int32`, `Int64`, `Bool`, `Float`, `Double`, `String`, `Data`, `UUID`, `Date`, `TextDate`, `Optional<Bindable>`, `RawRepresentable` enums with `Bindable` raw values that declare `Bindable`, `Array<E>` with `E: Bindable` and `Dictionary<K, V>` with `K`, `V: Bindable` when the collection is `Codable` (both stored as JSON text), any type that declares `JSONBindable` (which refines `Bindable` and `Codable`), `EntityID`.

### 6.4 Access control

The access modifier on the struct (`public`, `package`, internal by default) is copied onto: the memberwise `init`, `Columns`, `Draft`, `Patch`, their stored properties and inits, every static member of the generated extensions, and `read`.

`private` and `fileprivate` structs at file scope are supported, and so is a `fileprivate` struct nested in another type. For them the macro emits **no** modifier on generated members: a member without a modifier is internal, capped by the enclosing type, which is exactly as visible as the type itself. Copying `private` would not work, because a `private` member cannot witness a protocol requirement of a type that is visible in the whole file. A `private` struct nested in another type is not supported: the generated extensions are written at file scope, where the type cannot be named (`'Inner' is inaccessible due to 'private' protection level`). Declare it `fileprivate` (§6.7).

**Nested models.** A model may be nested in a type that is not generic (§6.7). Two rules follow from the generated extensions being written at file scope:

1. The extensions name the model by its qualified name, which is the type the compiler passes to the extension macro (`providingExtensionsOf`): `extension Outer.Inner: Loom.Record`, `-> Outer.Inner`, `inout [Outer.Inner]`, `\Outer.Inner.userID`. The bare name there does not compile (`cannot find type 'Inner' in scope`). The member expansion is inside the struct and uses the bare name (`typealias ID = Loom.EntityID<Inner, Int>`, `typealias OwningRecord = Inner`).
2. The macro copies the written type of every column and relationship into those extensions (`read`, the binders, `schema`, `foreignKeys`, `loadRelationships`), and inside `extension Outer.Inner` Swift does not look names up in `Outer`. A type that is declared in the enclosing type must therefore be written with its full name in a nested model: `var tagID: Outer.Tag.ID`, `var children: [Outer.Inner]`. `ID` and `Self` need no prefix: `var parentID: ID?`, `var parentID: Self.ID?`, `var children: [Self]`. `ID` is a member of the model, and `Self` is the model wherever the extensions use it; in the nested generated types the macro writes the model's name in its place (§6.8 rule 6). The macro cannot tell a nested type's short name from a file-scope name, so the short spelling is reported by the compiler inside the expansion, as `cannot find 'Inner' in scope`, or as a type mismatch when a file-scope type happens to have the same short name.

### 6.5 Conformances

- `Record` always. `TableRecord` for `@Table`. `ViewRecord` for `@View`.
- `Identified` when a key is declared (`02-identifiers.md` §4.1), on tables and on views. `IdentifiedTableRecord` (`04-writes.md` §3.1) for a `@Table` with a key.
- `Identifiable` is never written by the macro and is not in its `conformances:` list (§3.5). `Identified` refines `Identifiable`, so `extension T: Loom.Identified` makes every keyed model `Identifiable`, and a model that also states `Identifiable` itself, in its inheritance clause or in an extension in any file, stays legal: a conformance implied by a refining protocol may be restated. Writing `Identifiable` in the generated extension would be a compile error for exactly those models (`redundant conformance of 'User' to protocol 'Identifiable'`), and the macro cannot see an extension, least of all one in another file (`02-identifiers.md` §6.10).
- `Equatable`: the macro emits `extension T: Equatable {}` when, and only when, the compiler lists `Equatable` in the `conformingTo:` argument it hands to the extension macro. The compiler removes a protocol from that list once the type states the conformance itself, in its inheritance clause or in an extension, in this file or another, so a duplicate conformance cannot occur and the macro does not inspect the inheritance clause. (A type that states only `Hashable` keeps `Equatable` in the list; the emitted extension is then redundant and legal.) The compiler synthesises `==` over all stored properties (columns, relationships and transients; each type must be `Equatable`) unless the type declares its own `==`, in which case that one is used. `Record` refines `Equatable`, so every model is `Equatable` either way.
- `Hashable` is never added. A model that should be hashable says so: `struct UserFile: Hashable { … }`, or `extension UserFile: Hashable {}` in the file that declares the struct (Swift synthesises `hash(into:)` nowhere else). Synthesis then needs every stored property type to be `Hashable`, and the compiler reports a missing one at the struct, not inside an expansion. A model with its own `==` that wants `Hashable` writes the matching `hash(into:)`. Loom never hashes a record: identity maps, `find(ids:)` and relationship loading key on `ID`, which is always `Hashable` (`02-identifiers.md` §3).
- `Sendable`: the struct is implicitly `Sendable` when all columns are (every `Bindable` is `Sendable`); relationships are records and therefore `Sendable`. The macro does not add an explicit conformance.
- `Codable` is never added. Users may add it themselves; `EntityID` is `Codable` when its raw value is, and codes as the bare raw value (`02-identifiers.md` §6.1).
- `typealias Live = Loom.Live<Self>` is generated only for `Identified` types, because `Live` requires a primary key.
- `static let hasRelationships: Bool = true` and `loadRelationships(into:on:)` are emitted when the type declares at least one relationship property (`05-relationships.md`); otherwise neither is emitted and the defaults of §3.3 (`false`, no-op) witness the requirements.

### 6.6 Diagnostics

Relationship diagnostics are defined once, in `05-relationships.md` §4.5, with their full text and fix-its; the rows below that name a `relation.…` identifier only say when the macro reaches them. A row whose message cell starts with a `table.…` identifier defines that diagnostic here: the identifier is the name tests and other specs use for it, and the text after it is the message the user sees.

| Condition | Severity | Message |
|---|---|---|
| `@Table`/`@View` on a non-struct | error | `@Table can only be applied to a struct` |
| stored property without type annotation, column or `@Transient` (`var count = 0`) | error | `'x' needs an explicit type annotation` |
| property wrapper on a column | error | `property wrappers are not supported on columns; use @Column(as:)` |
| `@Transient` without default and non-optional | error | `@Transient property 'x' needs a default value` |
| `let` with an initial value, column or `@Transient` (§6.1) | error | `'x' is a 'let' with an initial value; make it a 'var' or remove the value` |
| stored property typed as the enclosing type or its optional (`var parent: Node?` in `Node`) | error | `relation.selfToOne` (`05-relationships.md` §4.5) |
| relationship property with an initial value other than `nil` / `[]` | error | `relation.initializer` (`05-relationships.md` §4.5) |
| non-optional `X` next to a sibling column typed `X.ID` (`var owner: User` with `ownerID: User.ID`) | error | `relation.nonOptionalToOne` (`05-relationships.md` §4.5) |
| two sibling columns typed `File.ID` for `var file: File?` | error | `relation.ambiguousToOne` (`05-relationships.md` §4.5) |
| `let` relationship property | error | `relation.mustBeVar` (`05-relationships.md` §4.5) |
| `typealias RawID` outside the body, or `id` typed `ID` without `RawID` | error | `declare 'typealias RawID' inside the struct` |
| `@Column(primaryKey: true)` on a property other than `id` while `RawID` is declared (`02-identifiers.md` §4.1) | error | `'RawID' already declares the primary key` |
| `@Column(primaryKey: true)` on a property other than `id` while a stored `id` is declared without `RawID` | error | `'id' is reserved for the primary key` |
| `autoincrement: true` on a non-Int key | error | `AUTOINCREMENT requires an Int primary key` |
| `version: true` on a non-`Int` column, or twice | error | `version column must be a single Int` |
| `@Column` argument that is not a literal | error | `macro arguments must be literals` |
| user member named `ID`, `Live`, `Columns`, `Draft`, `Patch`; a `@Table` or `@View` struct that itself has one of those five names (inside its own body the generated member of that name would hide the model: `typealias OwningRecord = Draft` would name the draft) or the name `OwningRecord` (inside `Draft` and `Patch` that name is the generated alias, and a table of that name would expand to `typealias OwningRecord = OwningRecord`, which refers to itself); any member, of any kind, named `Loom` or `LoomCore` (it hides the module name the expansion writes, §6.8); a `static` member named `schema`, `columns`, `tableName`, `columnNames`, `selectList`, `foreignKeys`, `hasRelationships`, `primaryKeyColumns`, `primaryKeyPredicate`, `primaryKeyIsRowID`, `rowID`, `versionColumn`, `upsertUpdatesOnConflict`, `read`, `loadRelationships`, or ending in `SQL`/`Binder`; a column property named `assignments` that `Patch` would contain (it would redeclare `Patch.assignments`); a stored or computed `id` where the macro generates one (`02-identifiers.md` §4.1) | error | `'x' is reserved for generated members` |
| an `init` in the struct body with the labels and written parameter types of the generated memberwise initializer (§6.1) | error | `'init(id:name:)' is generated by @Table; remove this initializer or give it other parameters` (`@View` in the text for a view) |
| `#Index` / `#Unique` outside the body of a `@Table` struct | error | `#Index must be declared inside a @Table struct` |
| `#Index<X>` / `#Unique<X>` where `X` is neither the enclosing type nor `Self` | error | `#Index<X> must name the enclosing type 'Tag'` |
| `#Index` / `#Unique` argument that is not a one-component key-path literal to a column property (a relationship, a transient, a computed property, `\.a.b`) | error | `'x' is not a column of 'Tag'` |
| `#Index` / `#Unique` without columns, or repeating a column | error | `an index needs one or more distinct columns` |
| two declarations with the same columns and uniqueness, or the same `name:` | error | `duplicate index` |
| table/column name empty, contains NUL, or starts with `sqlite_`/`_loom_` | error | `invalid SQL name` |
| `@Table` whose table name, derived or given, is `excluded` in any letter case (§6.2) | error | `a table cannot be named 'excluded'; SQLite uses that name for the proposed row in ON CONFLICT DO UPDATE` |
| `@Table` or `@View` struct without a column | error | `'X' declares no columns` |
| `#if` block among the members of a `@Table` or `@View` struct (§6.7) | error | `'#if' inside a model is not supported; put the condition around the whole type` |
| `@Table` in which every column is `insert: false` | error | `'X' has no insertable column; remove 'insert: false' from at least one column` |
| `insert: false` on a primary-key column, single or composite | error | `primary-key column 'x' cannot be 'insert: false'` |
| `default: .value(…)` whose payload is not one of the forms of §6.9 (a call, an interpolated string, an array or dictionary literal, an operator expression other than a leading `-` on a number, `nil`) | error | `'.value' takes a literal or a reference to a constant; use '.sql' for an expression` |
| `@View` without `static let definition` | error | `@View requires 'static let definition: ViewDefinition'` |
| `@View` column with `autoincrement`, `unique`, `index`, `default`, `version`, `references`, `onDelete`, `onUpdate`, `insert` or `update` | warning | `argument ignored on a view column` |
| relationship-shaped property in a `@View` | error | `relation.onView` (`05-relationships.md` §4.5) |
| `#Index` / `#Unique` in a `@View`; `checks:` cannot occur (`@View` has no such parameter) | error | `views have no indexes` |
| `@Relation` together with `@Column` or `@Transient` | error | `relation.conflictingAttributes` (`05-relationships.md` §4.5). `@Column` alone on an `[X]` or `X?` property is not an error: it makes the property a column (§6.1) |
| `insert: false` on a non-optional column without `default:` | error | `column 'x' is excluded from inserts but has no default; make it optional or add default:` |
| a column or relationship property whose written type, or whose `@Column(as:)` type, names `OwningRecord` without a qualifier: the type itself or a type written inside it (the wrapped type of an optional, an array element, a dictionary key or value, a generic argument) begins with the identifier `OwningRecord`, as in `OwningRecord`, `OwningRecord.ID?`, `[OwningRecord]`, `Loom.JSON<OwningRecord.Meta>`. `Models.OwningRecord` is not reported, because the qualifier names the outer type (§6.8 rule 7) | error | `table.reservedTypeName`: `'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name` |
| `typealias RawID` in the body of a `@Table` or `@View` struct that has no stored property named `id` (`02-identifiers.md` §4.1) | error | `table.rawIDWithoutIDProperty`: `'RawID' declares the key type, but 'X' has no stored 'id'; add 'var id: ID'` |
| a stored `id` whose written type is not `ID`, `Self.ID` or `<StructName>.ID` while `RawID` is declared; `ID?` and a raw type such as `Int` are reported alike (`02-identifiers.md` §4.1) | error | `table.idTypeWithRawID`: `'id' must be typed 'ID' when 'RawID' is declared` |
| `@Table(withoutRowID: true)` on a struct that declares no primary key in any form of `02-identifiers.md` §4.1 | error | `table.withoutRowIDWithoutKey`: `a WITHOUT ROWID table needs a primary key; add 'typealias RawID' with 'var id: ID', or '@Column(primaryKey: true)'` |

### 6.7 Macro limits the user must know

- The macro sees only the annotated declaration. It cannot verify that `User` exists, is `Identified`, or what its table is called; those are checked by the compiler when the generated code compiles (`User.ID` must resolve) and by the runtime schema validation.
- Conditional compilation blocks (`#if`) inside the struct body are not supported in 1.0; the macro reports them (§6.6).
- A `@Table` or `@View` struct cannot be nested in a generic type. The generated extensions declare `static let` constants, which Swift does not allow in an extension of a type nested in a generic type (`static stored properties not supported in generic types`). Declare the model outside the generic type.
- A `@Table` or `@View` struct cannot be declared inside a function body, a common place for test fixtures. The compiler refuses it before the macro runs: `local type cannot have attached extension macro`. Declare the type at file scope or nested in another type.
- A `private` struct nested in another type cannot carry `@Table` or `@View` (§6.4); `fileprivate` works.
- A to-one relationship that leads back to the declaring type makes a struct contain itself, which Swift does not allow. The macro reports the direct case (`relation.selfToOne`). A cycle across types (`User.profile: Profile?` together with `Profile.user: User?`) is invisible to it and is reported by the compiler on each type: `value type 'User' cannot have a stored property that recursively contains it`. `05-relationships.md` §6.7 says what to declare instead.
- An initial value is copied into default arguments (§6.1), so the initial values of a `public` model may only use literals and `public` declarations.
- Labelled `@Column` arguments must appear in declaration order (`as:` before `default:` before `insert:`); the compiler, not the macro, reports a wrong order (`argument 'default' must precede argument 'as'`).
- An argument of `@Table` itself cannot mention the type's own members (§3.5); that is why table-level declarations that need column references are `#Index` / `#Unique`.
- **Type aliases hide what the macro reads from a type's spelling.** Three decisions are taken from the written type, and an alias defeats each of them:
  - Nullability is `T?` or `Optional<T>` as written (§6.3). With `typealias MaybeDate = Date?`, `var deletedAt: MaybeDate` is declared `NOT NULL` although the Swift property accepts `nil`: `schema` reports `nullable: false`, the memberwise `init` gets no implicit `nil` default, and inserting a `nil` fails at the statement with `.notNullViolation`. With `@Column(as:)` such a column does not compile (`value of optional type 'MaybeDate' (aka 'Optional<Date>') must be unwrapped to a value of type 'Date'`). Write the `?`.
  - An integer key is recognised when `RawID`, or the type of a bare key, is written `Int`, `Int32` or `Int64` (`02-identifiers.md` §6.4). With `typealias Serial = Int`, both `typealias RawID = Serial` and `var id: Serial` give `primaryKeyIsRowID == false` and a required `Draft.id`; nothing is wrong, but the table loses key assignment by SQLite and row-level observation.
  - Relationship and foreign-key inference compare spellings (§6.1, `02-identifiers.md` §6.9).
- A user-written initializer with the signature of the generated memberwise initializer cannot exist next to it. In the struct body the macro reports it (§6.6). In an extension the macro cannot see it and the compiler reports the extension's initializer: `invalid redeclaration of 'init(id:name:)'`. `read` and `Draft` depend on the generated initializer, so it is always emitted; any other initializer is allowed, in the body or in an extension, and delegates with `self.init(…)`. An initializer with the same labels and other parameter types is a legal overload.
- A type named `Loom` or `LoomCore` anywhere in a module that declares models hides the library module of that name, and every expansion in that module fails (`'Record' is not a member type of struct 'MacroApp.Loom'`, where `MacroApp` is the module). The macro reports a *member* of a model with one of these names (§6.6); a type elsewhere in the module is outside what it sees.
- A type nested in a model and named like a standard type the expansion spells without a module, such as `String` or `Bool`, hides that type inside the generated extensions, which then fail to compile (`cannot convert value of type 'Bool' to specified type 'Note.Bool'`). Rename the nested type or declare it outside the model.
- In a nested model, a type declared in the enclosing type is written with its full name (§6.4).

### 6.8 Names inside generated code

A property may have any name Swift accepts, apart from the reserved names of §6.6. The generated code is written so that a column's name cannot collide with a name the expansion introduces:

1. **`self.` on every stored member.** Wherever a generated body reads or assigns a stored member of the type it belongs to, it writes `self.`: `self.size = LoomCore.ColumnExpression("size", of: qualifier)` in `Columns.init`, `if case .set(let value) = self.size` in `Patch.assignments`, `value: self.userID` in the `bind` of a composite `ID`, `ID(userID: self.userID, groupID: self.groupID)` in the computed `id`, and `self.x = x` in every generated `init`. A parameter or local of that body (`qualifier`, `result`, `value`, `stmt`, `index`) then never stands where a member is meant. Without `self.`, a column named `result` makes `Patch.assignments` read its own local array, a column named `qualifier` assigns to the `init` parameter (`cannot assign to value: 'qualifier' is a 'let' constant`), and a composite-key column named `index` or `stmt` binds the method's parameter.
2. **Everything else goes through a named value.** A row, a draft or a patch is reached through the parameter that holds it (`row.size`, `draft.size`), so a column named `row`, `draft`, `stmt` or `index` is `row.row`, `draft.draft`, `row.stmt`, `row.index` there.
3. **Library names are module-qualified** (`Loom.`, `LoomCore.`, §4.1). Both names resolve in a file that writes `import Loom` only, because `Loom` re-exports `LoomCore` (`00-overview.md`, Conventions 8). A member named `Loom` or `LoomCore` would hide the module and is reserved (§6.6).
4. **Static and instance members do not collide.** A column may be named like a generated static member (`tableName`, `schema`, `columns`, `selectList`, `read`, `insertSQL`): Swift keeps instance and static members apart. Only a *static* user member of such a name is reserved.
5. **Escaped names.** A property whose name needs backticks (`` var `default`: Int ``) keeps them in declarations and member accesses and loses them in argument labels (`Draft(default: 1)`), where Swift does not need them and warns about them (`keyword 'default' does not need to be escaped in argument list`).
6. **`Self` in copied text.** Wherever the macro copies a written type (a property's type, a `@Column(as:)` type) or an expression (an initial value, the payload of `default: .value(…)`) into a generated nested type (`Columns`, `Draft`, `Patch`, a composite `ID`), it replaces every token `Self` with the model's simple name: the struct's own name, which is in scope there because the nested type sits in the struct's body. Inside those types `Self` would be the nested type. `var parentID: Self.ID?` in `Node` therefore gives `let parentID: LoomCore.ColumnExpression<Node.ID?>` in `Columns`, `var parentID: Node.ID?` in `Draft` and `var parentID: Loom.Field<Node.ID?> = .unset` in `Patch`, and `var count: Int = Self.start` in `Counter` gives `Draft.init(…, count: Int = Counter.start)`. Text copied into the memberwise `init`, which is a member of the struct, and into the generated extensions keeps `Self`, because there `Self` is the model: `count: Int = Self.start`, `try Self.ID?.column(of: stmt, at: &index)`. Without the replacement the two examples do not compile (`'ID' is not a member type of struct 'Node.Columns'`, `type 'Counter.Draft' has no member 'start'`).
7. **`OwningRecord`.** `Draft` and `Patch` each declare `typealias OwningRecord = <Model>`, the witness of the associated type of `DraftProtocol` and `PatchProtocol` (`04-writes.md` §3.1). It is the one type name the expansion adds to a scope into which written types are copied, and there it hides an outer type of the same name. A model therefore cannot be named `OwningRecord`, and a column or relationship whose written type or `@Column(as:)` type begins with that name is the error `table.reservedTypeName` (§6.6). The name was chosen so that ordinary model names stay free: a model named `Owner`, and a column `var ownerID: Owner.ID` next to `var owner: Owner?` in another model, expand and compile like any other. The macro inspects written types only. An initial value or a `default: .value(…)` payload that mentions a type named `OwningRecord` is copied into `Draft.init` as it is written, where the name is the alias.

Checked with a macro implementation that emits the text of §4 (Swift 6.4): models with the columns `result`, `qualifier`, `index`, `stmt`, `value`, `row`, `draft`, `rows`, `database`, `binder`, `column`, `patch`, `isEmpty` and `description`, with composite keys made of `index`, `stmt` and `result`, and with instance columns named like the generated static members (`tableName`, `schema`, `columns`, `columnNames`, `selectList`, `foreignKeys`, `read`, `rowID`, `hasRelationships`, `loadRelationships`, `insertSQL`, `upsertSQL`, `insertBinder`, `updateBinder`, `versionColumn`, `primaryKeyColumns`, `primaryKeyPredicate`, `primaryKeyIsRowID`), compile. What does not compile is listed in §6.6 (`assignments`, `Loom`, `LoomCore`) and §6.7 (nested types named like standard types).

### 6.9 Column defaults

`@Column(default:)` takes `.value(v)` or `.sql("…")`, written out at the attribute; the macro reads which case it is and copies the payload.

1. **`.value(v)`: accepted payloads.** `v` is one of:
   - an integer, floating-point, boolean or string literal; a number may have a leading `-`; a string literal has no interpolation;
   - a reference to a constant, written with its type: an enum case or a `static let` (`Status.draft`, `Limits.quota`, `Defaults.epoch`).

   Anything else is a diagnostic (§6.6). The compiler type-checks the argument on its own, against the parameter type `any Bindable & Sendable` (§3.5), which is why an implicit member (`.value(.draft)`: `type 'any Bindable' has no member 'draft'`) and an array literal do not compile; name the type, or reference a constant. A value that needs a call (`Date(timeIntervalSince1970: 0)`, `Data(…)`) is declared as a `static let` and referenced.
2. **The value must be constant.** The same text must come out on every launch: it is part of the `CREATE TABLE` statement, and schema validation compares it with the text stored in the database (`09-schema-and-migrations.md` §6.4). The macro cannot check what a referenced constant evaluates to; a `static var now: Date { Date() }` used as a default is a model error that shows up as a schema mismatch.
3. **Where `v` goes.** Let `T` be the property's type with one optional layer removed.
   - `Draft.init` gets the default argument `= v` (`04-writes.md` §4.1), with `Self` written as the model's name (§6.8 rule 6).
   - `ColumnSchema` gets `defaultSQL: try! (v as T).asSQLLiteral()`. With `@Column(as: R.self)` the stored form is rendered: `defaultSQL: try! R(v as T).asSQLLiteral()`. The cast gives a literal the column's type, so `.value(1)` on a `Double` column renders `1.0`.
   - `asSQLLiteral()` is LoomCore's `Bindable` requirement. The expression is evaluated once, when `schema` is first read, in the process that uses the model. LoomCore's own implementations throw only for a JSON-backed value that cannot be encoded; `try!` then stops the process at that first read, on every launch, so the first test that touches the model finds it.
4. **The resulting text** is what LoomCore's `asSQLLiteral()` returns, rendered verbatim after `DEFAULT`:

   | Property and default | `defaultSQL` |
   |---|---|
   | `Int`, `.value(0)`; `Int?`, `.value(-5)` | `0`; `-5` |
   | `Bool`, `.value(true)` / `.value(false)` | `TRUE` / `FALSE` |
   | `Double`, `.value(1.0)` or `.value(1)`; `.value(-0.5)`; `.value(0.00001)`; `.value(1e30)` | `1.0`; `-0.5`; `1e-05`; `1e+30` (Swift's `description` of the `Double`) |
   | `String`, `.value("it's")`; `.value("")` | `'it''s'`; `''` |
   | a `String`-backed enum, `.value(Status.draft)` | `'draft'` (the raw value's literal) |
   | `Data`, a constant holding the bytes `DE AD` | `X'dead'` |
   | `UUID`, a constant | `X'00112233445566778899aabbccddeeff'` (the 16 bytes as a blob literal, as `UUID` is stored) |
   | `Date`, a constant holding the epoch | `0.0` (seconds since 1970, as `Date` is stored) |
   | `@Column(as: TextDate.self)` on `Date` or `Date?`, the same constant | `'1970-01-01 00:00:00.000'` (the literal of `TextDate(v)`) |
   | `[String]` (with or without `@Column(as: JSON<[String]>.self)`), a constant holding `[]`; `[String: Int]`, a constant holding `["a": 1]` | `'[]'`; `'{"a":1}'` (the JSON text as a string literal) |
   | `@Column(as: UUIDText.self)` on `UUID`, the constant of the `UUID` row | `'00112233-4455-6677-8899-AABBCCDDEEFF'` (the literal of `UUIDText(v)`: the upper-case text) |
   | `@Column(as: EpochMilliseconds.self)` on `Date` or `Date?`, a constant holding the epoch | `0` (the literal of `EpochMilliseconds(v)`: the integer) |

   SQLite accepts each of these after `DEFAULT` in a `STRICT` table and stores the declared storage class (`TRUE` as integer `1`, `1.0` as real; checked on SQLite 3.54). The rows were produced by running the generated expression against LoomCore.
5. **`.sql("text")`.** The argument is a string literal without interpolation. `ColumnSchema` gets `defaultSQL: "(text)"`, the text in one pair of parentheses, which is the form SQLite requires for an expression default; `insertSQL` renders `COALESCE(?, text)` (§5 rule 4), and the `Draft` parameter becomes `T? = nil` (`04-writes.md` §6.2 rule 4).
6. **The version column** gets `defaultSQL: "0"` without any `default:` argument (`04-writes.md` §6.5).
7. A `.value` default reaches the database in two ways. A row inserted through Loom binds the draft's value, which defaults to `v`, so the DDL default is not consulted; a row inserted by other SQL, a column marked `insert: false`, and `AlterTable.addColumn` on a table that has rows use the DDL default. Both come from the same `v`.
8. **Agreement with migrations.** Each text of rule 4 is a literal of the column's storage class in the forms `AlterTable.addColumn` accepts on a `STRICT` table (`09-schema-and-migrations.md` §6.15 rule 51): digits or `TRUE` / `FALSE` for an integer column, a decimal numeric literal for a real column, a string literal for text, a blob literal for a blob. Validation compares the default stored in the database with `defaultSQL` as text, after collapsing whitespace and removing one pair of outer parentheses (`09-schema-and-migrations.md` §6.4 rule 26), so a migration that adds such a column writes the same text: `default: "TRUE"` for `.value(true)`, not `1`; `default: "1.0"` for `.value(1)` on a `Double`, not `1`.
9. **Values without a literal.** A `Double` that is not finite has no SQLite literal: LoomCore renders NaN as `NULL` and the infinities as `9.0e999` and `-9.0e999`. A NaN default therefore declares `DEFAULT NULL`; do not use one.

## 7. Safety defaults

- Every generated statement binds values; identifiers are quoted.
- `STRICT` tables unless `strict: false`.
- No `SELECT *`, so a column added to the database but not to the model is simply not read, and a column removed from the database surfaces as a prepare-time SQLite error, never as misaligned data.
- Nullability comes from the type: a non-optional property is always `NOT NULL`.
- `OR REPLACE` is never generated.
- `WITHOUT ROWID` is opt-in and documented as unobservable.
- Trusted SQL (`default: .sql`, `checks:`, view definitions) comes only from source literals.
- A view key is never assumed to be a rowid and never used for writes.
- Every column a generated statement reads is table-qualified, so a missing or renamed column fails at prepare on any connection, including one that still reads unknown double-quoted names as strings (§5 rule 1).
- Shapes for which no valid statement exists are refused at compile time: a table named `excluded`, a table without an insertable column, `insert: false` on a key column (§6.6).

## 8. Errors

The macro produces compile-time diagnostics only (§6.6). The one generated expression that can stop the process is the `try!` around the literal of a `.value` default, evaluated when `schema` is first read (§6.9 rule 3). Runtime errors from generated code are LoomCore decoding errors (`typeMappingFailed`, `nullValue`) when the database schema disagrees with the model, which the DEBUG schema validation in `09-schema-and-migrations.md` is designed to catch first, and Foundation's `EncodingError` / `DecodingError` from JSON-backed columns (§3.4), which no validation can anticipate because they depend on the stored text.

## 9. Interaction with other specs

- `02-identifiers.md` defines `Identified`, `EntityID`, composite IDs, `primaryKey*` members, `ForeignKeyDescriptor`, and identified views.
- `03-query-dsl.md` consumes `Columns`, `selectList`, `read`, `tableName` and `hasRelationships`.
- `04-writes.md` defines `IdentifiedTableRecord`, `DraftProtocol`, `Field`, `PatchProtocol`, and executes `insertSQL`/`updateSQL`/`upsertSQL`/`deleteByIDSQL`.
- `05-relationships.md` defines classification details, `@Relation` validation, `RelationshipLoader` and `loadRelationships`.
- `07-observation.md` relies on `primaryKeyIsRowID`, `rowID(of:)` and `Equatable`.
- `08-live-objects.md` consumes the `Live` typealias.
- `09-schema-and-migrations.md` consumes `schema` and `definition`, renders the DDL for `#Index`, `#Unique` and `checks:`, and derives foreign-key indexes. `ColumnSchema.defaultSQL` holds the texts of §6.9, which `09` renders verbatim after `DEFAULT` and compares during validation.
- `10-database-and-configuration.md` §6.1 turns SQLite's double-quoted-string reading off on connections Loom opens; §5 rule 1 keeps the generated statements safe where it is still on.
- `12-loomcore-changes.md` §3.6 provides `quotedSQLIdentifier`; the macro plugin embeds the same algorithm for the static SQL it renders at compile time, because a compiler plugin cannot link LoomCore.

## 10. Prior art and rationale

- **RelationalSwift** (`/Users/liliomk/git/kliliom/RelationalSwift`): the static-SQL-plus-binder expansion, `_TableRef` with aliasing, per-column `insert:`/`update:` flags and composite keys are kept. Dropped: `SELECT *` by position, mandatory `@Column` on every property, literal-only Int32 keys, missing access modifiers, no transient or computed members.
- **StructuredQueries** (Point-Free): `@Table` on structs, `Draft` with an optional key, `@Column(as: Representation.self)`, `@Ephemeral` (here `@Transient`), generated-column support (roadmap). Rejected: pluralised default table names (needs an inflector), removal of `==` (LoomCore already has typed operators; `03-query-dsl.md` handles NULL).
- **GRDB**: `Columns` namespace, singular table names, index-based decoding advice (Codable is 3–7× slower), `databaseSelection`. Rejected: protocol-only declaration with hand-written `Columns`.
- **Blackbird**: model-declared indexes and uniques (`@Column(unique:)`, `index:`). Rejected: Codable/`CodingKeys` hacks, automatic schema migration.
- **Lighter**: separate table/view/keyed capabilities and decoding by column index from a prepared statement.
- **SwiftData**: `originalName` for renames (here `formerly:`); `#Unique<T>` / `#Index<T>` as freestanding declarations in the type body, taken as they are, including the reason they are not attribute arguments (§3.5). Rejected: class-based `@Model`, no user-defined primary key.
- **Fluent**: property-wrapper models were rejected because reflection over wrappers was FluentKit's main performance bottleneck and wrappers hide the value semantics.
- **Room / Drift**: `@Embedded`-style grouping and `@DatabaseView` are the model for `@View`; Room's `@ColumnInfo(defaultValue)` for `default:`.
- **`Equatable` yes, `Hashable` no.** Observation compares refetched values, so every record must be `Equatable` (`07-observation.md`). Nothing in Loom hashes a record; ids are the keys. Generating `Hashable` would force every column type, every JSON value and every relationship target to be `Hashable`, and would hash loaded children on every `Set` insertion, for a conformance most models never use. One line (`: Hashable`) opts in.
- **Initial values as init defaults.** Swift's own memberwise initializer does this, and a macro that replaces that initializer should not make `var count: Int = 0` mean less than it does on a plain struct.

## 11. Test plan

`LoomMacrosTests` (swift-syntax `assertMacroExpansion`):

- `TableMacroExpansionTests`: the full `UserFile` expansion in §4.1 byte-for-byte; `User` (Int key); `Membership` (composite, see `02`); `AuditEntry` (§4.3); `Tag` with `#Unique`, `#Index`, `name:` and `checks:` (`09` §5.1); a table with every supported column type; `public` and `package` propagation; a `private` struct (no modifiers emitted); `@Table("name", formerly:)`; `strict: false`; `withoutRowID: true`; `@Column(index: false)` on a foreign key → `ForeignKeySchema(…, index: false)`; `Favorite`, whose columns are all key columns (`04` §5.6): `updateSQL` is character for character `selectByIDSQL`, `updateBinder` binds the key only, `Patch` has no fields, `upsertSQL` ends in `DO NOTHING RETURNING …` and `upsertUpdatesOnConflict` is `false`; `upsertUpdatesOnConflict` is `true` in the expansions of `UserFile`, `User`, `Membership` and `AuditEntry`, where it follows `upsertSQL` as `static let upsertUpdatesOnConflict = true` with the access modifier of its neighbours; `Stamp`, whose one non-key column is `insert: false` and updatable (`04` §5.7): `updateSQL` is an `UPDATE`, `upsertSQL` ends in `DO NOTHING RETURNING …` and `upsertUpdatesOnConflict` is `false` (§5 rule 6); in every expansion the `IdentifiedTableRecord` extension lists `versionColumn`, `deleteByIDSQL`, `updateSQL`, `updateBinder`, `upsertSQL`, `upsertUpdatesOnConflict` in that order; a type whose only updatable column is its version column: `SET "v" = "t"."v" + 1 WHERE "t"."id" = ? AND "t"."v" = ?`; initial values (`var count: Int = 0`, `var note: String?`, `let actor: String`, `@Transient var isSelected: Bool = false`) → the memberwise and `Draft` defaults of §6.1; the same type expanded with and without `Equatable` in `conformingTo:` → the `Equatable` extension is present and absent, and no expansion of any example type contains the word `Hashable`; `Node` with `var id: Node.ID` and a self-reference column spelled `ID?`, `Self.ID?` and `Node.ID?` → each of the three expansions has one `ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true)`, one `ForeignKeySchema(columns: ["parent_id"], target: Node.self, …)` and none of either for `id` (`02` §6.9 rule 1); the memberwise `init` and the extensions carry the spelling as it is written (`parentID: Self.ID? = nil`, `try Self.ID?.column(of: stmt, at: &index)`), and `Columns`, `Draft` and `Patch` of the `Self.ID?` model are character for character those of the `Node.ID?` model, because `Self` is replaced there (§6.8 rule 6); `selfInCopiedText`: `Counter` with `static let start = 10` and `var count: Int = Self.start` → the memberwise `init` has `count: Int = Self.start` and `Draft.init` has `count: Int = Counter.start`; a composite key column typed `Self.Kind` is `var kind: Counter.Kind` in the generated `struct ID`; and the `Self` spellings of `Node` and `Counter` compile and round-trip in `LoomTests`; `#Index<Self>(\.createdAt)` expands like `#Index<Note>(\.createdAt)`; `hygieneOfLocalNames`: a table with the columns `result`, `qualifier`, `index`, `stmt` and `value`, and a table whose composite key is made of `index`, `stmt` and `result` → `Columns.init`, `Patch.assignments`, `ID.bind` and the computed `id` read and assign every member through `self.` (§6.8), and both tables compile in `LoomTests`; `nestedModel`: `enum Outer { @Table struct Inner { … var tagID: Outer.Tag.ID; var children: [Outer.Inner] } }` → every extension is `extension Outer.Inner: …`, `read` returns `Outer.Inner`, the key paths are `\Outer.Inner.…`, and the member expansion says `typealias OwningRecord = Inner` (§6.4); `modelNamedOwner`: `@Table struct Owner` (an `Int` key and `name`) and `@Table struct Pet` with `var ownerID: Owner.ID` and `var owner: Owner?` → `Owner.Draft` and `Owner.Patch` say `typealias OwningRecord = Owner`, `Pet.Draft` has `var ownerID: Owner.ID` and `Pet.Patch` has `var ownerID: Loom.Field<Owner.ID> = .unset`, and in `LoomTests` both compile, `Pet.Draft(ownerID: owner.id)` inserts, a patch built with `.set(owner.id)` updates and `owner` is loaded (§6.8 rule 7); `indexOrder`: a struct that declares `#Unique<T>(\.a, \.b)`, then `@Column(index: true) var c`, then `#Index<T>(\.b)` and a `@Column(unique: true) var d` → `schema.indexes` holds the three entries in that order and none for `d`, and with the `#Index` line moved above the `#Unique` line its entry is the first of the three (§3.6); `observersAreStored`: `var name: String { didSet { } }` and `var count: Int = 0 { willSet { } }` are columns, `var total: Int { get { size * count } }` is not, and `var x: Double, y: Double` is two columns (§6.1); `defaultExpansion`: `@Column(default: .value(0)) var count: Int`, `@Column(default: .value(1)) var ratio: Double`, `@Column(as: TextDate.self, default: .value(Defaults.epoch)) var born: Date?` and `@Column(default: .sql("CURRENT_TIMESTAMP"))` → the `defaultSQL:` arguments `try! (0 as Int).asSQLLiteral()`, `try! (1 as Double).asSQLLiteral()`, `try! TextDate(Defaults.epoch as Date).asSQLLiteral()` and `"(CURRENT_TIMESTAMP)"`, and the `Draft` defaults `= 0`, `= 1`, `= Defaults.epoch`, `= nil` (§6.9); no expansion of any example type contains the word `Identifiable`.
- `ViewMacroExpansionTests`: §4.2; a view with a key (`Identified`, `Live`, by-id statements, no `deleteByIDSQL`, `primaryKeyIsRowID == false`); a relationship-shaped property → `relation.onView`.
- `NamingTests`: the table and column naming algorithm on `UserFile`, `HTMLSnippet`, `URLString`, `userID`, `htmlURL`, `size2x`, `id`, `a`, `ABC`.
- `TableMacroDiagnosticsTests`: one test per row of §6.6. Among them, by name: `tableNamedExcluded` (`@Table struct Excluded`, `@Table("excluded")` and `@Table("EXCLUDED")` are refused; a column named `excluded` and `@View("excluded")` are not); `modelNamedLikeGeneratedMember` (a `@Table` struct named `ID`, `Live`, `Columns`, `Draft`, `Patch` or `OwningRecord`, and a `@View` struct named `Columns` or `OwningRecord`); `reservedTypeName` (`var ownerID: OwningRecord.ID`, `var owner: OwningRecord?`, `var all: [OwningRecord]`, `@Column var meta: Loom.JSON<OwningRecord.Meta>` and `@Column(as: OwningRecord.Text.self) var note: String` → `table.reservedTypeName` at the property; `var ownerID: Models.OwningRecord.ID` and a column typed `Owner.ID` → no diagnostic); `rawIDWithoutIDProperty`, `idTypeWithRawID` and `withoutRowIDWithoutKey` (the three `table.…` rows on keys; the cases are listed in `02-identifiers.md` §11); `memberNamedLoom` (a stored property, a static property and a method named `Loom` or `LoomCore`); `columnNamedAssignments` (refused when patchable, accepted as a key column or with `update: false`); `noInsertableColumn` (every column `insert: false`); `insertFalseOnKeyColumn` (single key and one column of a composite key); `emptyModel`; `valueDefaultPayload` (`.value(Date())`, `.value("a\(b)")`, `.value(1 + 1)` and `.value(nil)` are refused; `.value(-1)`, `.value(Status.draft)` are accepted); `memberwiseInitInBody` (refused with the same labels and types, accepted with the same labels and other types, and an `init(named:)` is accepted).
- `ColumnArgumentTests`: each `@Column` argument's effect on `Columns`, `Draft`, `Patch`, `schema` and SQL constants (table in §3.6).

`LoomTests` (behavioural; an in-memory LoomCore database whose tables are created with `createTableSQL()` and `createIndexSQL()`, `13-roadmap.md` Phase 1; a case that needs the migrator, `find` or a `Query` runs in the phase that delivers it):

- `GeneratedSQLTests`: execute every static statement of `UserFile`, `User`, `AuditEntry` against a fresh schema; round-trip every supported column type; `COALESCE` default fills `CURRENT_TIMESTAMP`; version column starts at 0.
- `RepresentationTests`: `TextDate`, `JSON<T>`, `UUIDText`, `EpochMilliseconds` round-trips and comparisons in `where`. For `UUIDText` (§3.4): the stored value is `text` and equals `uuidString` in upper case; a row whose text was written in lower case by raw SQL reads as the same `UUID` and is not matched by `$0.token == UUIDText(id)`; `not-a-uuid`, the 32 hexadecimal digits without hyphens, the braced form and a 38-character text each throw `typeMappingFailed` with the message `Column at index 0 holds text that is not a UUID string, cannot return UUIDText.`, which holds none of the stored text; a blob and an integer throw `typeMappingFailed`, `NULL` throws `nullValue`, and `UUIDText?` reads `NULL` as `nil`; `asSQLLiteral()` is the quoted upper-case text. For `EpochMilliseconds`: the stored value is `integer`; `1.2344` s → `1234`, `1.2346` s → `1235`, `-0.0006` s → `-1`; `Date(timeIntervalSince1970: 1e300)`, an infinite and a not-a-number interval store `Int64.max`, the negative ones `Int64.min`; `Date.distantPast` and `Date.distantFuture` store `-62135769600000` and `64092211200000`; every integer of a random sample and of a run of consecutive values converts to a `Date` and back to itself; two values made from dates in the same millisecond are equal and hash alike; a `REAL` and a `TEXT` value throw `typeMappingFailed`; `$0.seenAt > EpochMilliseconds(cutoff)` compares integers; a row inserted with a date that has a sub-millisecond part is returned with the rounded date.
- `ConformanceTests`: `Equatable` synthesised over columns, relationships and transients (two rows that differ only in a transient are unequal); a model with a column type that is `Equatable` but not `Hashable` compiles; a model declared `: Hashable` goes into a `Set`; a model with its own `==`, stated in the inheritance clause, in an extension in another file, or not stated at all, compares with that `==`; `Sendable` by compile check; `Identifiable` for keyed types, read through `func f<T: Identifiable>(_: T.Type)`, for a model that does not mention it, for one that states it in its inheritance clause, for one that states it in an extension in the same file and for one that states it in an extension in another file (all four compile and none has a second conformance); `hasRelationships` read through a generic function (`func f<T: Record>(_: T.Type) -> Bool { T.hasRelationships }`) is `true` for `UserFile` and `false` for `User`.
- `JSONRepresentationTests`: `JSON<[String: String]>` stores `{"k":"v"}`, not `{"value":{…}}`; `JSON<Int>` stores `7`; round trip through a column; a row whose JSON text was overwritten with `not json` by raw SQL makes `fetch` throw `DecodingError`, unwrapped; inserting a `JSON<Double>` holding `.nan` throws `EncodingError` and the recording shows that no statement ran.
- `ModelCoverageTests` (requirement 15): a fixture that uses every declarable feature (typed and optional columns, `default: .value` and `.sql`, an `Int` key with `autoincrement`, a foreign key with non-default actions and `index: false`, `@Column(unique:)`, `@Column(index:)`, `#Index`, `#Unique` with `name:`, `checks:`, `formerly:`, `strict: false`, `withoutRowID: true` on a second fixture) has a `schema` equal, field by field, to a hand-written `TableSchema`, and, from Phase 2 on, a fresh install of it followed by `validateSchema` reports no difference (`09` §6.4); for every example type `schema.uniques` is empty and every `ForeignKeySchema` has exactly one column, which pins the part of requirement 15 that says what a model cannot declare.
- `ColumnDefaultTests` (§6.9): for a fixture with one column per row of the table in §6.9 rule 4, `schema.columns[i].defaultSQL` equals the listed text character for character; the fixture's `CREATE TABLE` runs on a `STRICT` table; a row inserted by raw SQL that names only the key reads back, through `find`, with every default equal to the value `Draft()` carries for that column; a fixture column `@Column(default: .value("x"), insert: false)` is absent from `insertSQL` and reads back `"x"`.
- `GeneratedSQLQualificationTests` (§5 rule 1): on a database opened with LoomCore alone (double-quoted strings still on), every by-key statement of `UserFile`, `Membership` and `AuditEntry` run against a table that lacks the key column fails at prepare with `no such column`, and so do `updateSQL` and, from Phase 3 on, the rendered empty-patch select of `AuditEntry` against a table that lacks `revision`; in no static statement of any example type does a `WHERE` clause contain an unqualified column, and no `INSERT` column list, `SET` target or `ON CONFLICT` target contains a qualified one.
- `InitialValueTests`: a fixture with a `RawID = Int` key, `var count: Int = 0`, `@Column var tags: [String] = []`, `var note: String?`, `let kind: String` and `@Transient var isSelected: Bool = false`. `Fixture(id: 1, kind: "a")` has `count == 0`, `tags == []`, `note == nil`, `isSelected == false`; `Fixture.Draft(note: nil, kind: "a")` compiles and `Fixture.Draft(kind: "a")` does not (`note` is required in a draft); a row inserted from an instance with `isSelected == true` is fetched with `false`; the `CREATE TABLE` text has no `DEFAULT` clause for `count` or `tags`. Expansion tests: `let kind: String = "a"` and `@Transient let cache: Int = 0` → the `let`-with-initial-value diagnostic; `@Transient var cache = 0` → the type-annotation diagnostic.
- `NonStrictTests`: a `strict: false` table with a column of a custom `Bindable` whose storage is `.any` stores the text `00123` and reads it back unchanged (`typeof` is `text`).
- `SwiftUICoexistenceTests`: a file that imports both SwiftUI and Loom declares `@View("v") struct …` and a SwiftUI `View`; it compiles and the struct is a `ViewRecord`.

`CompileFailTests` (the target described in `03-query-dsl.md` §11): `@Column(default: …, as: …)` in the wrong order; `@Column(default: .value(.draft))` (an implicit member has no type at the attribute); a nested model that names a sibling type by its short name (`var tagID: Tag.ID` inside `enum Outer`, §6.4); a memberwise-signature `init` in an extension of a model; a type nested in a model and named `Bool`; a module that declares a type named `Loom` next to a model; `@Relation(via: \.fileID)` without a root; `@Table struct` declared in a function body; `@Table struct` nested in a generic type; `@Table private struct` nested in another type; two tables with a to-one property to each other; a `public` model whose column initial value names an internal constant; a model declared `: Hashable` with a column type that is only `Equatable`; `#Index<Self>(\.nonexistent)`; `$0.token < UUIDText(id)` on a `UUIDText` column (the representation is not `Comparable`, §3.4).

Expected SQL in behavioural tests is compared after `normalizedSQL(_:)` (`00-overview.md`, Conventions); the static statements of §5 are compared verbatim.

## 12. Open questions

1. **Bare `[X]` is a relationship.** This makes `var tags: [String]` without `@Column` a compile error inside generated code ("`String` does not conform to `TableRecord`"). Proposed default: keep the rule, and have the macro emit a clearer diagnostic when `X` is a known `Bindable` standard type (`String`, `Int`, `UUID`, …): `use @Column for JSON array columns`.
2. **Generated columns** (`GENERATED ALWAYS AS`): not in 1.0. Proposed: `@Column(generated: .stored("expr"))` later, excluded from `Draft`/`Patch`.
3. **`#if` inside the struct body**: unsupported in 1.0.
4. **`Codable` synthesis opt-in** (`@Table(codable: true)`): roadmap.
5. **Macro compile-time cost**: the expansion is large for wide tables. Proposed: measure on a 40-column table in the first spike; if slow, move static SQL rendering into a runtime `static let` computed from `columnNames` (one-time cost at first use, still cached).
6. **Partial and expression indexes.** `#Index` takes columns only. Proposed default: not declarable in 1.0; create them in `Migrator.seed` and in one migration (`09` §6.19 rule 60) and accept the `extraIndex` warning from validation (`09` §6.4).
7. **An initial value next to `@Column(default:)`.** `@Column(default: .value(0)) var count: Int = 5` gives the memberwise `init` the default `5`, and `Draft` and the DDL the default `0` (§6.1 rule 3). Proposed default: allowed as specified, since the two defaults answer different questions (what a Swift value starts as, what the database stores when the column is omitted). A warning when both are literals and differ is a candidate.

Resolved since the first draft:

- **Column names that collide with generated locals.** Members are reached through `self.` (§6.8); the first drafts wrote them bare, and columns named `result`, `qualifier`, `index` or `stmt` did not compile.
- **`Identifiable`.** Never written by the macro (§6.5); writing it was a compile error for a model that stated the conformance itself.
- **Key predicates.** Table-qualified in every by-key statement (§5 rule 1).
- **`default: .value(v)` in the schema.** Rendered through `asSQLLiteral()` when `schema` is first read (§6.9).
- **`@View` next to SwiftUI.** `@View("…")` in a file that imports SwiftUI resolves to the macro; SwiftUI's `View` is a protocol and does not take part in attribute lookup (checked with Swift 6.4). `@Loom.View` remains available for readers who prefer it.
- **Root-less key paths in `@Relation`.** Not accepted by the compiler; the rooted form is the only form (§3.5, `05` §4.3).
- **Indexes as `@Table` arguments.** Impossible (circular reference); replaced by `#Index` / `#Unique`.
- **`private` model types.** Supported at file scope; nested, `fileprivate` is the narrowest level that works (§6.4).
- **`#Index<Self>`.** Accepted next to the named form. `#Index<Self>(\.createdAt)` and `#Unique<Self>(\.title, \.createdAt)` inside a `@Table` struct compile and are type-checked like `#Index<Note>(…)`: a wrong member is reported as `value of type 'Note' has no member 'nonexistent'` (checked with Swift 6.4).
