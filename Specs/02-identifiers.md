# 02 — Identifiers

## 1. Purpose

This spec defines how a Loom record is addressed by primary key: the `EntityIdentifier` protocol, the typed `EntityID<Entity, RawValue>` wrapper, the rowid-alias policy for integer keys, composite keys generated as a nested `struct ID`, the `Identified` protocol members the macro emits (`primaryKeyColumns`, `primaryKeyPredicate`, `primaryKeyIsRowID`, `rowID(of:)`, the by-id statements), keys declared on views, batched lookup by a set of ids, and foreign-key inference from typed ids with its `ForeignKeyDescriptor`. It is the contract that `04-writes.md`, `05-relationships.md`, `07-observation.md` and `08-live-objects.md` build on when they say "by id".

## 2. Requirements

1. `EntityID<Entity, RawValue>` MUST be a distinct nominal type per entity so that `User.ID` and `File.ID` are not interchangeable at compile time, even when both wrap the same raw type.
2. `EntityID` MUST conform to `RawRepresentable`, `Hashable`, `Sendable`, `Bindable`, `EntityIdentifier`, `CustomStringConvertible`; conditionally to `Encodable` / `Decodable` (coding as the bare raw value, implemented by hand), `CodingKeyRepresentable` (when the raw value is), `Comparable`, and `ExpressibleByIntegerLiteral` when `RawValue == Int`.
3. `EntityID.defaultSQLStorageType` MUST equal `RawValue.defaultSQLStorageType`; a typed id column MUST be stored exactly as the raw value would be.
4. `typealias RawID = T` in a `@Table` body together with `var id: ID` MUST generate `typealias ID = Loom.EntityID<Self, T>`. `RawID` without `var id: ID` MUST be a diagnostic (`table.rawIDWithoutIDProperty`, `01-models-and-macros.md` §6.6).
5. A stored `var id: T` without `RawID` MUST make `T` the `ID`; `T` MUST conform to `EntityIdentifier`.
6. Two or more `@Column(primaryKey: true)` properties MUST generate a nested `struct ID: EntityIdentifier` that binds and reads the key columns in declaration order, plus a computed `var id: ID`.
7. A single-column key that the macro can see is an integer, on a rowid table, MUST be declared `INTEGER PRIMARY KEY` (rowid alias) with `primaryKeyIsRowID == true`, and `Draft.id` MUST be `ID?` defaulting to `nil`. The macro sees an integer key in two spellings: `typealias RawID` written `Int`, `Int32` or `Int64`, and a key property whose own type is written `Int`, `Int32` or `Int64`. A key typed with another record's id (`var id: User.ID`), through a type alias, or with a user type is explicit like every other key (requirement 8), whatever it stores (§6.4 rule 6).
8. Every other key MUST be explicit: `Draft` carries it as a required field, except a key declared with `typealias RawID` written `UUID` or `Foundation.UUID`, whose `Draft.id` defaults to a fresh identifier, `ID(UUID())` or `ID(Foundation.UUID())` as the type is written. A UUID key spelled any other way has no default (§6.3 rule 5).
9. `Identified` MUST refine `Identifiable`. The macro MUST NOT write an `Identifiable` conformance: the `Identified` extension implies it, and a model MAY also state `Identifiable` itself, in its inheritance clause or in any extension (§6.10).
10. `primaryKeyPredicate` MUST render `"t"."a" = ?` for single keys and `"t"."a" = ? AND "t"."b" = ?` for composite keys, each column qualified with the table (or view) name, in `primaryKeyColumns` order.
11. `find(ids:)` and `delete(ids:)` MUST render `"t"."id" IN (?, …)` for single keys and a row value compared with a `VALUES` list, `("t"."a", "t"."b") IN (VALUES (?, ?), …)`, for composite keys, each column qualified with the table (or view) name and with no parentheses around the predicate (§6.7 rules 3 and 6), MUST chunk at 500 ids per statement, and MUST return results in input order with duplicates removed and missing ids omitted.
12. A column whose written type is `X.ID` or `X.ID?` MUST be inferred as a foreign key to `X` unless `@Column(references: .none)` or `@Column(references: .table(_:column:))` is present. The key property of a `RawID` table names the table's own key and MUST NOT be inferred as a foreign key, however its type is spelled (`ID`, `Self.ID`, `<StructName>.ID`); any other column typed with one of those three spellings MUST be inferred as a self-reference (§6.9 rule 1). Foreign-key columns MUST get an index by default unless another index already starts with them (`09-schema-and-migrations.md` §6.1 rule 6).
13. Foreign-key targets MUST be resolved at runtime from `target.tableName` and `target.schema.primaryKey`. The target MUST be a `TableRecord` (the generated code does not compile otherwise); a target table without a primary key MUST fail with `LoomORMError.unsupported` when the schema is rendered (§6.9 rule 3).
14. Tables MUST be rowid tables unless `@Table(withoutRowID: true)` is written. `AUTOINCREMENT` MUST be emitted only for `@Column(autoincrement: true)` on a rowid-alias key.
15. `$0.userID == user.id` MUST type-check inside a query closure; `$0.userID == file.id` MUST NOT.
16. `EntityID` MUST encode as its bare raw value (`42`, `"3B2C…"`), never as `{"rawValue": …}`, so that `JSON<T>` columns and `Codable` DTOs carry plain raw values; a dictionary keyed by an id whose raw value is `Int` or `String` MUST encode as a JSON object.
17. `Identified` MUST expose `rowID(of:)` so that generic code can match a key against a rowid reported by SQLite without knowing the key's concrete type.
18. A `@View` MAY declare a key and thereby become `Identified`; such a key MUST never be treated as a rowid, MUST never be a foreign-key target, and MUST never be written through.
19. `User.ID` MAY be constructed from an integer literal in tests and fixtures (`let id: User.ID = 42`).

## 3. Public API

```swift
import Foundation
import LoomCore

/// A value that occupies one or more primary-key columns.
///
/// Single-column keys (`Int`, `Int64`, `Int32`, `String`, `UUID`, any `EntityID`) get their
/// conformance from the `Bindable` default implementation below. Composite keys are
/// generated by `@Table` as a nested `struct ID` that binds and reads several columns.
///
/// Binding and reading are positional and use LoomCore's `ManagedIndex`, so an
/// identifier can be dropped into any binder or stepper closure that is already
/// walking a statement.
public protocol EntityIdentifier: Hashable, Sendable {
  /// Number of key columns this identifier occupies. `1` for single-column keys.
  static var columnCount: Int { get }

  /// Binds every key column, in `primaryKeyColumns` order, advancing `index` once per column.
  @DatabaseActor
  func bind(to stmt: borrowing StatementHandle, at index: inout ManagedIndex) throws

  /// Reads every key column, in `primaryKeyColumns` order, advancing `index` once per column.
  @DatabaseActor
  static func read(from stmt: borrowing StatementHandle, at index: inout ManagedIndex) throws -> Self
}

extension EntityIdentifier where Self: Bindable {
  /// A `Bindable` identifier occupies exactly one column.
  public static var columnCount: Int { 1 }

  // `bind(to:at:)` is satisfied by `Bindable`'s existing instance method of the same
  // signature (`Bindable.swift`, "Instance Method Conveniences"); no witness is declared here.

  /// Reads the single key column through `Bindable.column(of:at:)`.
  @DatabaseActor
  public static func read(from stmt: borrowing StatementHandle, at index: inout ManagedIndex) throws -> Self {
    try column(of: stmt, at: &index)
  }
}

extension Int: EntityIdentifier {}
extension Int32: EntityIdentifier {}
extension Int64: EntityIdentifier {}
extension String: EntityIdentifier {}
extension UUID: EntityIdentifier {}

/// A primary-key value tagged with the entity it identifies.
///
/// `User.ID` and `File.ID` are different types even when both wrap `Int`, so a
/// `File.ID` cannot be passed where a `User.ID` is expected and a query predicate
/// cannot compare the two columns by accident.
///
/// Storage is the raw value's storage: `EntityID<User, Int>` is an `INTEGER`,
/// `EntityID<File, UUID>` a 16-byte `BLOB`. The type adds no bytes and no indirection.
///
/// ```swift
/// let id = UserFile.ID(UUID())
/// let rows = try await db.from(UserFile.self).where { $0.userID == user.id }.fetch()
/// ```
public struct EntityID<Entity: Record, RawValue: Bindable & Hashable>:
  RawRepresentable, Hashable, Sendable, Bindable, EntityIdentifier, CustomStringConvertible
{
  /// The stored key value.
  public var rawValue: RawValue

  /// Creates an identifier from a raw key value. Never fails.
  public init(rawValue: RawValue) { self.rawValue = rawValue }

  /// Creates an identifier from a raw key value. Unlabelled form of `init(rawValue:)`.
  public init(_ rawValue: RawValue) { self.rawValue = rawValue }

  /// `"User#42"`, `"UserFile#3B2C…"`. Used in `LoomORMError.notFound` and `.staleEntity` messages.
  public var description: String { "\(Entity.self)#\(rawValue)" }
}

// `Bindable` witnesses (`bind`, `column`, `asSQLLiteral`, `defaultSQLStorageType`) come from
// LoomCore's `extension Bindable where Self: RawRepresentable, RawValue: Bindable`
// (Bindable+RawRepresentable.swift). `defaultSQLStorageType` is `RawValue.defaultSQLStorageType`.
// `EntityIdentifier` witnesses come from `extension EntityIdentifier where Self: Bindable` above.

// Coding is written out. The compiler would otherwise synthesise keyed coding from the stored
// property and produce `{"rawValue": 42}`; the standard library's single-value defaults exist
// only for concrete raw types (`RawValue == Int`, `== String`, …), not for a generic `RawValue`.

extension EntityID: Encodable where RawValue: Encodable {
  /// Encodes exactly as `rawValue` does: `42`, `"3B2C1A00-…"`.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

extension EntityID: Decodable where RawValue: Decodable {
  public init(from decoder: any Decoder) throws {
    self.init(rawValue: try decoder.singleValueContainer().decode(RawValue.self))
  }
}

/// Lets `[User.ID: T]` encode as a JSON object (`{"42": …}`) when the raw value is `Int` or
/// `String`. `UUID` is not `CodingKeyRepresentable`, so `[UserFile.ID: T]` encodes as
/// `[UUID: T]` does: a flat array of alternating keys and values.
extension EntityID: CodingKeyRepresentable where RawValue: CodingKeyRepresentable {
  public var codingKey: any CodingKey { rawValue.codingKey }
  public init?<T: CodingKey>(codingKey: T) {
    guard let rawValue = RawValue(codingKey: codingKey) else { return nil }
    self.init(rawValue: rawValue)
  }
}

extension EntityID: Comparable where RawValue: Comparable {
  /// Orders by raw value.
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension EntityID: ExpressibleByIntegerLiteral where RawValue == Int {
  /// Allows `let id: User.ID = 42` in fixtures and tests.
  public init(integerLiteral value: Int) { self.init(rawValue: value) }
}

extension EntityID where RawValue == UUID {
  /// Creates an identifier with a fresh random UUID. Same as `ID(UUID())`.
  public init() { self.init(rawValue: UUID()) }
}

/// A record addressable by a key.
///
/// Generated by `@Table` and `@View` whenever the struct declares a key (see §4). `ID` is either
/// an `EntityID`, a raw `EntityIdentifier` such as `Int`, or a generated composite `struct ID`.
/// For a table the key is the primary key. For a view it is a declared key that SQLite does not
/// enforce (§6.13). Write support for keyed tables is `IdentifiedTableRecord` (`04-writes.md` §3.1).
public protocol Identified: Record, Identifiable where ID: EntityIdentifier {
  /// Unquoted key column names, in the order `ID` binds and reads them.
  static var primaryKeyColumns: [String] { get }

  /// Predicate over the key columns, each qualified with `tableName`: `"user_file"."id" = ?` or
  /// `"membership"."user_id" = ? AND "membership"."group_id" = ?`. Qualified so that a missing
  /// key column fails at prepare on every connection (`01-models-and-macros.md` §5 rule 1).
  static var primaryKeyPredicate: String { get }

  /// `true` when the key is a single `INTEGER PRIMARY KEY` on a rowid table and the macro could
  /// see that from the declaration (§6.4), so the key value *is* the rowid. Enables
  /// rowid-precise observation and `Live` refresh filtering, which apply unless the type's
  /// relationship loads read the type's own table (`07-observation.md` §6.9 rule 34,
  /// `08-live-objects.md` §6.8 rule 32). Always `false` for views.
  static var primaryKeyIsRowID: Bool { get }

  /// The rowid of the row with key `id`; `nil` when `primaryKeyIsRowID` is `false`.
  ///
  /// The macro emits `Int64(id.rawValue)` (or `Int64(id)` for a bare integer key) for
  /// rowid-alias keys. Every other type uses the default implementation, which returns `nil`.
  /// Observation calls it to compare a key with `RowChange.rowID` (`07-observation.md`).
  static func rowID(of id: ID) -> Int64?

  /// `SELECT <selectList> FROM "t" WHERE <primaryKeyPredicate>`.
  static var selectByIDSQL: String { get }

  /// `SELECT 1 FROM "t" WHERE <primaryKeyPredicate>`.
  static var existsByIDSQL: String { get }
}

extension Identified {
  public static func rowID(of id: ID) -> Int64? { nil }
}

/// A foreign key of a table that points at another Loom table, as emitted by `@Table` into
/// `static let foreignKeys`.
///
/// Only foreign keys inferred from typed IDs (`@Column(references: .inferred)`, the default)
/// appear here. `.none` and `.table(_:column:)` references have no Loom target type; `.table`
/// is listed in `schema.foreignKeys` only and `.none` nowhere.
///
/// The macro fills `target` from the written column type (`User.ID` → `User.self`). The target's
/// table and key column names are *not* captured at expansion time; they are read from
/// `target.tableName` and `target.schema.primaryKey` when DDL is rendered
/// (`09-schema-and-migrations.md`). Relationship resolution compares `target` and reads
/// `columns` and `keyPath`; it does not read the target's key columns (`05-relationships.md` §6.3).
public struct ForeignKeyDescriptor: Sendable {
  /// Unquoted referencing column names, in the order of the target's key columns. One element
  /// for every macro-emitted descriptor in 1.0.
  public let columns: [String]

  /// The first (and in 1.0 the only) referencing column.
  public var column: String { columns[0] }

  /// The referenced table record.
  public let target: any TableRecord.Type

  /// Key path from the referencing record to the foreign-key property (`\UserFile.userID`).
  /// Its value type is `Target.ID` or `Target.ID?`.
  ///
  /// The type is `any AnyKeyPath & Sendable` because the descriptor lives in a `static let`; a
  /// plain `AnyKeyPath` is not `Sendable` in the Swift 6 language mode. A key-path literal
  /// without captures converts implicitly. Compare and apply it as `AnyKeyPath`:
  /// `(descriptor.keyPath as AnyKeyPath) == inverse`, `row[keyPath: descriptor.keyPath as AnyKeyPath]`.
  public let keyPath: any AnyKeyPath & Sendable

  /// `true` when the referencing property is optional (`User.ID?`).
  public let nullable: Bool

  public init(column: String, target: any TableRecord.Type, keyPath: any AnyKeyPath & Sendable, nullable: Bool)
  public init(columns: [String], target: any TableRecord.Type, keyPath: any AnyKeyPath & Sendable, nullable: Bool)

  /// `target.tableName`.
  public var targetTableName: String { target.tableName }

  /// `target.schema.primaryKey`.
  ///
  /// - Throws: `LoomORMError.unsupported` when the target table has no primary key.
  public func resolvedTargetColumns() throws -> [String]
}

extension Database {
  /// Fetches the rows whose keys are in `ids`, relationships loaded.
  ///
  /// Results are in the order of `ids` (first occurrence), without duplicates; ids with no
  /// row are omitted. Empty `ids` returns `[]` without touching the database. Chunked at
  /// 500 ids per statement. All chunks and the relationship batches run in one deferred
  /// transaction; inside a transaction of the caller they simply run in it (§6.7).
  ///
  /// `ids` crosses to `DatabaseActor`, so the collection must be `Sendable`. Every standard
  /// collection of ids is: `[T.ID]`, `Set<T.ID>`, `ArraySlice<T.ID>`, a dictionary's `keys`.
  public func find<T: Identified>(_ type: T.Type, ids: some Collection<T.ID> & Sendable) async throws -> [T]
}
```

The attributes this spec relies on (`@Table`, `@View`, `@Column(primaryKey:autoincrement:index:references:onDelete:onUpdate:)`, the `Reference` enum) are declared in `01-models-and-macros.md` §3.5 and not repeated here. `named(ID)` and `named(id)` in the macros' `names:` lists exist for the members §4 generates.

## 4. Macro expansion

### 4.1 Key declaration forms

| Declaration | Generated `ID` | `primaryKeyIsRowID` | DDL | `Draft.id` | INSERT behaviour |
|---|---|---|---|---|---|
| `typealias RawID = Int` (or `Int32`, `Int64`) + `var id: ID` | `typealias ID = Loom.EntityID<Self, Int>` | `true` (rowid table) | `"id" INTEGER PRIMARY KEY` | `var id: ID? = nil` | `nil` binds `NULL`; SQLite assigns the rowid; `RETURNING` fills `id` |
| `typealias RawID = UUID` (or `Foundation.UUID`) + `var id: ID` | `typealias ID = Loom.EntityID<Self, UUID>` | `false` | `"id" BLOB NOT NULL`, `PRIMARY KEY ("id")` | `var id: ID`, `init` default `= ID(UUID())`, or `= ID(Foundation.UUID())` for the qualified spelling (§6.3 rule 5) | explicit; default is a fresh UUID |
| `typealias RawID = String` (or any other `Bindable & Hashable`) + `var id: ID` | `typealias ID = Loom.EntityID<Self, String>` | `false` | `"id" TEXT NOT NULL`, `PRIMARY KEY ("id")` | `var id: ID` (required) | explicit |
| no `RawID`, stored `var id: T` | `typealias ID = T`; `T: EntityIdentifier` required | `true` iff `T` is written `Int`/`Int32`/`Int64` and rowid table; `false` for every other spelling, `X.ID` and aliases included (§6.4 rule 6) | as above by `T` | `T?` when `primaryKeyIsRowID`; otherwise `T`, required, with no default even when `T` is `UUID` (§6.3 rule 5) | as above; a `UUID` key is explicit and has no default |
| single `@Column(primaryKey: true) var code: T` (property not named `id`) | `typealias ID = T`; `var id: ID { self.code }` | as above by `T` | `PRIMARY KEY ("code")` | `code` as above | as above |
| 2+ `@Column(primaryKey: true)` | nested `struct ID: Loom.EntityIdentifier`; `var id: ID { … }` | `false` | `PRIMARY KEY ("a", "b")` | every key field required | explicit |
| no key at all | none; type is `TableRecord` only, not `Identified` | n/a | implicit rowid, no `PRIMARY KEY` | n/a (no `id` field) | plain insert; `RETURNING` returns the row |

Rules that apply to every row of the table:

- `@Table(withoutRowID: true)` turns `primaryKeyIsRowID` to `false` and makes every key explicit (`Draft.id` is non-optional). A `WITHOUT ROWID` table with no key is a diagnostic (`table.withoutRowIDWithoutKey`, `01-models-and-macros.md` §6.6): SQLite requires a `PRIMARY KEY`.
- `RawID` together with `@Column(primaryKey: true)` on a property *other than* `id` is a diagnostic (`'RawID' already declares the primary key`). On `id` itself the argument is accepted and redundant: `@Column("pk", primaryKey: true) var id: ID` and `@Column("pk") var id: ID` mean the same.
- `var id` with a written type other than `ID`, `Self.ID` or `<TypeName>.ID` while `RawID` is present is a diagnostic (`table.idTypeWithRawID`, `01-models-and-macros.md` §6.6). `RawID` without a stored `id` is one as well (`table.rawIDWithoutIDProperty`).
- A user-written `var id` together with a `@Column(primaryKey: true)` on a differently named property is a diagnostic (`'id' is reserved for the primary key`): `id` is the key accessor.
- The `typealias RawID` stays in the struct unchanged; `UserFile.RawID` remains `UUID`.
- The generated `typealias ID`, `struct ID` and `var id` take the struct's access level.
- The table applies to `@View` as well, with three differences: `primaryKeyIsRowID` is always `false`; there is no DDL, no `Draft` and no insert; `autoincrement` is ignored with a warning (§6.13).

### 4.2 UUID key — `UserFile`

Input (from `00-overview.md`):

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

Identifier-related members and extensions. The complete expansion is `01-models-and-macros.md` §4.1; the text here is an excerpt of it, not a variant.

```swift
  typealias ID = Loom.EntityID<UserFile, UUID>

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = UserFile
    var id: ID
    …
    init(id: ID = ID(UUID()), userID: User.ID, fileID: File.ID, size: Int, count: Int) { … }
    init(_ row: UserFile) { … }
  }
```

```swift
extension UserFile: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""user_file"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#
}

extension UserFile: Loom.TableRecord {
  // … schema, insertSQL, binders (01 §4.1)
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \UserFile.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \UserFile.fileID, nullable: false),
  ]
}

extension UserFile: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "user_file" WHERE "user_file"."id" = ?"#
  // … updateSQL, updateBinder, upsertSQL, upsertUpdatesOnConflict (01 §4.1)
}
```

No `rowID(of:)` is emitted: the key is not a rowid, and the protocol default returns `nil`.

### 4.3 Integer rowid key — `User`

```swift
@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}
```

Members:

```swift
  typealias ID = Loom.EntityID<User, Int>
  typealias Live = Loom.Live<User>

  init(id: ID, name: String) {
    self.id = id
    self.name = name
  }

  struct Columns: Loom.ColumnNamespace {
    let id: LoomCore.ColumnExpression<ID>
    let name: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.id = LoomCore.ColumnExpression("id", of: qualifier)
      self.name = LoomCore.ColumnExpression("name", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = User
    var id: ID?
    var name: String
    init(id: ID? = nil, name: String) {
      self.id = id
      self.name = name
    }
    init(_ row: User) {
      self.init(id: row.id, name: row.name)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = User
    var name: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
      return result
    }
  }
```

Identifier extension:

```swift
extension User: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""user"."id" = ?"#
  static let primaryKeyIsRowID: Bool = true
  static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
  static let selectByIDSQL: String = #"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "user" WHERE "user"."id" = ?"#
}
```

`Draft.id` is `ID?`; the insert binder binds `ID?` with LoomCore's `Optional` conformance, so `nil` becomes `sqlite3_bind_null` and SQLite assigns the rowid. The `INSERT … RETURNING` row carries the assigned key (`04-writes.md` §6.2). `rowID(of:)` is emitted only when `primaryKeyIsRowID` is `true`; for a bare `var id: Int` it reads `Int64(id)`.

### 4.4 Composite key — `Membership`

`Group` is a second integer-keyed table used only by this example:

```swift
@Table
struct Group {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var role: String
}
```

Full expansion of `Membership`. Members:

```swift
  struct ID: Loom.EntityIdentifier {
    var userID: User.ID
    var groupID: Group.ID
    init(userID: User.ID, groupID: Group.ID) {
      self.userID = userID
      self.groupID = groupID
    }
    static let columnCount: Int = 2
    @LoomCore.DatabaseActor
    func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
      try User.ID.bind(to: stmt, value: self.userID, at: &index)
      try Group.ID.bind(to: stmt, value: self.groupID, at: &index)
    }
    @LoomCore.DatabaseActor
    static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
      ID(
        userID: try User.ID.column(of: stmt, at: &index),
        groupID: try Group.ID.column(of: stmt, at: &index)
      )
    }
  }

  var id: ID {
    ID(userID: self.userID, groupID: self.groupID)
  }

  typealias Live = Loom.Live<Membership>

  init(userID: User.ID, groupID: Group.ID, role: String) {
    self.userID = userID
    self.groupID = groupID
    self.role = role
  }

  struct Columns: Loom.ColumnNamespace {
    let userID: LoomCore.ColumnExpression<User.ID>
    let groupID: LoomCore.ColumnExpression<Group.ID>
    let role: LoomCore.ColumnExpression<String>
    init(qualifier: String) {
      self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
      self.groupID = LoomCore.ColumnExpression("group_id", of: qualifier)
      self.role = LoomCore.ColumnExpression("role", of: qualifier)
    }
  }

  struct Draft: Loom.DraftProtocol {
    typealias OwningRecord = Membership
    var userID: User.ID
    var groupID: Group.ID
    var role: String
    init(userID: User.ID, groupID: Group.ID, role: String) {
      self.userID = userID
      self.groupID = groupID
      self.role = role
    }
    init(_ row: Membership) {
      self.init(userID: row.userID, groupID: row.groupID, role: row.role)
    }
  }

  struct Patch: Loom.PatchProtocol {
    typealias OwningRecord = Membership
    var role: Loom.Field<String> = .unset
    init() {}
    var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.role { result.append(("\"role\"", value.managedBinder)) }
      return result
    }
  }
```

Extensions:

```swift
extension Membership: Loom.Record {
  static let tableName: String = "membership"
  static let columnNames: [String] = ["user_id", "group_id", "role"]
  static let columns: Columns = Columns(qualifier: "membership")
  static let selectList: String =
    #""membership"."user_id", "membership"."group_id", "membership"."role""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Membership {
    Membership(
      userID: try User.ID.column(of: stmt, at: &index),
      groupID: try Group.ID.column(of: stmt, at: &index),
      role: try String.column(of: stmt, at: &index)
    )
  }
}

extension Membership: Loom.Identified {
  static let primaryKeyColumns: [String] = ["user_id", "group_id"]
  static let primaryKeyPredicate: String = #""membership"."user_id" = ? AND "membership"."group_id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
}

extension Membership: Loom.TableRecord {
  static let schema: Loom.TableSchema = Loom.TableSchema(
    name: "membership",
    formerNames: [],
    columns: [
      Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "group_id", storage: .strict(Group.ID.defaultSQLStorageType), nullable: false),
      Loom.ColumnSchema(name: "role", storage: .strict(String.defaultSQLStorageType), nullable: false),
    ],
    primaryKey: ["user_id", "group_id"],
    autoincrement: false,
    foreignKeys: [
      Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
      Loom.ForeignKeySchema(columns: ["group_id"], target: Group.self, onDelete: .restrict, onUpdate: .cascade),
    ],
    indexes: [],
    uniques: [],
    checks: [],
    strict: true,
    withoutRowID: false
  )
  static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
    Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Membership.userID, nullable: false),
    Loom.ForeignKeyDescriptor(column: "group_id", target: Group.self, keyPath: \Membership.groupID, nullable: false),
  ]

  static let insertSQL: String =
    #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static let insertIfAbsentSQL: String =
    #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: draft.userID, at: &index)
      try Group.ID.bind(to: stmt, value: draft.groupID, at: &index)
      try String.bind(to: stmt, value: draft.role, at: &index)
    }
  }
  static func insertBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
      try String.bind(to: stmt, value: row.role, at: &index)
    }
  }
}

extension Membership: Loom.IdentifiedTableRecord {
  static let versionColumn: String? = nil
  static let deleteByIDSQL: String = #"DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
  static let updateSQL: String =
    #"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static func updateBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try String.bind(to: stmt, value: row.role, at: &index)
      try User.ID.bind(to: stmt, value: row.userID, at: &index)
      try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
    }
  }
  static let upsertSQL: String =
    #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT ("user_id", "group_id") DO UPDATE SET "role" = "excluded"."role" RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
  static let upsertUpdatesOnConflict = true
}

extension Membership: Equatable {}
```

Observations on this expansion:

- `struct ID` and `var id` are member expansions, so the macro's `names:` list carries `named(ID)` and `named(id)`.
- `ID` is `Hashable`/`Sendable` by synthesis (both fields are `EntityID`). It is not `Codable`; a user may write `extension Membership.ID: Codable {}` and get synthesis. It is not `Bindable` either: it occupies two columns, and a `Bindable` is one value in one column.
- The `Patch` contains only `role`: key columns are never patchable (§6.6).
- `upsertUpdatesOnConflict` is `true` because `upsertSQL` ends in `DO UPDATE SET` (`01-models-and-macros.md` §5 rule 6). A table whose columns are all key columns gets `DO NOTHING` and `false`.
- `Draft` requires every key field; there is nothing to auto-assign.
- The key columns, being `User.ID`/`Group.ID`, are also foreign keys, and both get a descriptor. Only `group_id` gets an index (`idx_membership_group_id`): the primary key's own index starts with `user_id` and already serves that foreign key (`09` §5.1, §6.1 rule 6).
- Actor isolation is written out on `bind` and `read` (`@LoomCore.DatabaseActor`); the macro does not rely on inference from the protocol requirement.
- `ID.bind` and the computed `id` read the key properties through `self.`, so a key column may be named `stmt` or `index` like the parameters of `bind` (`01-models-and-macros.md` §6.8).
- No `Identifiable` is written; `Loom.Identified` implies it (§6.10).

### 4.5 Bare raw key and no key

```swift
@Table struct Setting { var id: String; var value: String }
// → typealias ID = String; primaryKeyColumns = ["id"]; Draft.id: String (required); primaryKeyIsRowID = false

@Table struct Counter { var id: Int; var hits: Int }
// → typealias ID = Int; primaryKeyIsRowID = true; Draft.id: Int? = nil

@Table struct LogLine { var message: String; var at: Double }
// → no ID, no Identified (hence not Identifiable), no IdentifiedTableRecord; Draft(message:at:); insert works; find/update(row)/delete(id) unavailable
```

`Counter` also gets `static func rowID(of id: ID) -> Int64? { Int64(id) }`.

### 4.6 Key on a view

```swift
@View("v_file_usage")
struct FileUsage {
  var id: File.ID          // one row per file: the view groups by it
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
}
```

Identifier-related expansion:

```swift
  typealias ID = File.ID
  typealias Live = Loom.Live<FileUsage>
```

```swift
extension FileUsage: Loom.Identified {
  static let primaryKeyColumns: [String] = ["id"]
  static let primaryKeyPredicate: String = #""v_file_usage"."id" = ?"#
  static let primaryKeyIsRowID: Bool = false
  static let selectByIDSQL: String =
    #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
  static let existsByIDSQL: String = #"SELECT 1 FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
}
```

`db.find(FileUsage.self, id: file.id)`, `db.observe(FileUsage.self, id: file.id)` and `FileUsage.Live` work; there is no `Draft`, no `deleteByIDSQL` and no `IdentifiedTableRecord` conformance. The key reuses `File.ID`, so a file's id addresses its usage row directly. Rules are in §6.13.

## 5. Generated SQL

Placeholders are `?`; identifiers are double-quoted; the select list and the key predicate are both table-qualified, as every column a statement reads is (`01-models-and-macros.md` §5 rule 1).

### 5.1 `UserFile` (UUID key)

```sql
-- selectByIDSQL
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?
-- existsByIDSQL
SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?
-- deleteByIDSQL (IdentifiedTableRecord)
DELETE FROM "user_file" WHERE "user_file"."id" = ?
```

### 5.2 `Membership` (composite key)

```sql
-- selectByIDSQL
SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?
-- existsByIDSQL
SELECT 1 FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?
-- deleteByIDSQL
DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?
```

### 5.3 `find(ids:)` and `delete(ids:)` (rendered at runtime, see §6.7)

```sql
-- UserFile, 3 ids → padded to list size 4 (last id repeated)
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" IN (?, ?, ?, ?)
DELETE FROM "user_file" WHERE "user_file"."id" IN (?, ?, ?, ?)

-- Membership, 2 ids → list size 2
SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE ("membership"."user_id", "membership"."group_id") IN (VALUES (?, ?), (?, ?))
DELETE FROM "membership" WHERE ("membership"."user_id", "membership"."group_id") IN (VALUES (?, ?), (?, ?))
```

### 5.4 DDL fragments (owned by `09-schema-and-migrations.md` §5.1, shown here on one line each for the key forms)

```sql
CREATE TABLE "user" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT
CREATE TABLE "user_file" ("id" BLOB NOT NULL, "user_id" INTEGER NOT NULL, "file_id" BLOB NOT NULL, "size" INTEGER NOT NULL, "count" INTEGER NOT NULL, PRIMARY KEY ("id"), FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE, FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE) STRICT
CREATE TABLE "membership" ("user_id" INTEGER NOT NULL, "group_id" INTEGER NOT NULL, "role" TEXT NOT NULL, PRIMARY KEY ("user_id", "group_id"), FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE, FOREIGN KEY ("group_id") REFERENCES "group" ("id") ON DELETE RESTRICT ON UPDATE CASCADE) STRICT
-- @Column(autoincrement: true) on User.id:
CREATE TABLE "user" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "name" TEXT NOT NULL) STRICT
```

## 6. Semantics and edge cases

### 6.1 `EntityID` conformances

1. `Bindable` is satisfied entirely by LoomCore's `RawRepresentable` defaults. `bind` forwards to `RawValue.bind`; `column` reads `RawValue` and calls `init?(rawValue:)` (never `nil` for `EntityID`); `asSQLLiteral` forwards; `defaultSQLStorageType` is `RawValue.defaultSQLStorageType` — `BLOB` for `UUID`, `INTEGER` for `Int`/`Int32`/`Int64`, `TEXT` for `String`. STRICT mapping (`09`) therefore applies to the raw type.
2. Because `Bindable: Expression<Self>`, an `EntityID` value is an expression whose `ExpressionValue` is the `EntityID` type itself. This is what makes typed comparisons work (§6.8).
3. `Hashable`, `Equatable`, `Sendable` are synthesized from the single stored property; `Entity` is a phantom parameter and contributes nothing.
4. `Encodable` and `Decodable` are implemented by hand with a single-value container (§3): `EntityID<User, Int>(42)` encodes as `42`, `EntityID<File, UUID>` as the uppercase `8-4-4-4-12` string. There is no keyed container and no `rawValue` key. Leaving the conformance to synthesis would produce `{"rawValue": 42}`: the standard library's single-value defaults for `RawRepresentable` are declared per concrete raw type and do not apply to a generic `RawValue`.
5. `Comparable` compares raw values. `ExpressibleByIntegerLiteral` is only for `RawValue == Int`; `Int64`/`Int32` keys use `ID(7)`.
6. `description` is `"<Entity>#<rawValue>"`, where `<Entity>` is the unqualified type name.
7. `EntityID` must not also conform to `JSONBindable` (LoomCore's two default witness sets collide); it never does.
8. `CodingKeyRepresentable` forwards to the raw value. `[User.ID: String]` therefore encodes as `{"42": "…"}`, like `[Int: String]`. `UUID` does not conform, so `[UserFile.ID: Int]` encodes as `[UUID: Int]` does: `["3B2C…", 1, …]`.

### 6.2 `EntityIdentifier`

1. Single-column identifiers (`Int`, `Int32`, `Int64`, `String`, `UUID`, every `EntityID`, and any user type that is `Bindable & Hashable` and declares the conformance) report `columnCount == 1`. Their `bind(to:at:)` is `Bindable`'s managed-index instance method; `read(from:at:)` forwards to `column(of:at:)`.
2. Composite identifiers are only ever macro-generated. They bind and read in `primaryKeyColumns` order, which is the declaration order of the `@Column(primaryKey: true)` properties.
3. `columnCount` must equal `primaryKeyColumns.count` of the owning record; the runtime asserts this in DEBUG when it first renders an `IN` list for the type.

### 6.3 `typealias RawID` → `typealias ID`

1. The macro scans the struct body for `typealias RawID = <Type>` and emits `typealias ID = Loom.EntityID<<StructName>, <Type>>` as a member. `<Type>` is copied syntactically, so `typealias RawID = Foundation.UUID` yields `EntityID<UserFile, Foundation.UUID>`.
2. The stored property `var id: ID` (or `let id: ID`) is required. The written type may be `ID`, `Self.ID`, or `<StructName>.ID`. The three spellings mean the same thing: the table's own key. On this property none of them is a foreign key, although the last two have the member-type shape `X.ID` that §6.9 looks for (§6.9 rule 1). The macro copies the written spelling into the memberwise `init` and the generated extensions; in `Columns`, `Draft` and `Patch`, where `Self` would be the nested type, it writes the struct's name in place of `Self` (`01-models-and-macros.md` §6.8 rule 6), so `var id: Self.ID` in an integer-keyed `Node` gives `var id: Node.ID?` in `Draft`.
3. The `id` property is a column named `id` (overridable with `@Column("…")`), and it is the single primary key. No `@Column(primaryKey: true)` is needed.
4. `RawID` declared in an extension rather than the body is invisible to the macro and is a diagnostic at the point where the macro finds `var id: ID` with no declared `ID` (the type does not exist yet when the macro runs, so the diagnostic text names `RawID`).
5. **The default of a UUID key.** `Draft.id` defaults to a fresh identifier when the model declares `typealias RawID` written `UUID` or `Foundation.UUID`. The default argument calls the type as `RawID` writes it: `id: ID = ID(UUID())` for `typealias RawID = UUID`, and `id: ID = ID(Foundation.UUID())` for `typealias RawID = Foundation.UUID`. The qualified spelling is what a module that declares a type of its own named `UUID` writes, and there `ID(UUID())` would construct the module's type and fail with `cannot convert value of type '<Module>.UUID' to expected argument type 'Foundation.UUID'`. A UUID key spelled any other way has no default, and `Draft.init` requires it: `RawID` given through an alias (`typealias Key = UUID`, `typealias RawID = Key`), a key property declared without `RawID` (`var id: UUID`), and `@Column(primaryKey: true) var token: UUID`. The reason is the one behind §6.4 rule 6: the macro acts on the spelling it can see. For a key declared without `RawID` there is a second reason: `ID` is then the raw type itself, and `ID(UUID())` would read `UUID(UUID())`, which does not compile (`no exact matches in call to initializer`).

### 6.4 Integer keys and rowid

1. A single key column that the macro can see is an integer, on a rowid table, is declared `INTEGER PRIMARY KEY`. SQLite makes it an alias of the rowid. `primaryKeyIsRowID == true`. The macro sees an integer key in exactly two spellings: `typealias RawID = Int` (or `Int32`, `Int64`) with `var id: ID`, and a key property whose own type is written `Int`, `Int32` or `Int64` (`var id: Int`, `@Column(primaryKey: true) var code: Int64`). Rule 6 covers every other spelling.
2. `Draft.id` is optional and defaults to `nil`. Inserting `nil` binds `NULL`, SQLite assigns `max(rowid) + 1` (or a random unused value after `Int64.max`), and the generated `INSERT … RETURNING` returns the row with the key filled in. Inserting a non-nil `Draft.id` or an existing row (`insert(row)`) binds the explicit value.
3. `Int32` keys: SQLite rowids are 64-bit. A rowid outside `Int32` range cannot be read back as `Int32` and throws `LoomError.core(.typeMappingFailed, …)` on decode. `Int32` keys are allowed for compatibility with existing schemas but `Int` is the recommended raw type.
4. `@Column(autoincrement: true)` adds `AUTOINCREMENT`. It is accepted only on a rowid-alias key; on any other column it is a diagnostic. Default is off because `AUTOINCREMENT` costs a `sqlite_sequence` write per insert; it is useful when rowids must never be reused after deletion (e.g. ids stored outside the database).
5. On a `WITHOUT ROWID` table an `INTEGER PRIMARY KEY` is an ordinary key: `NULL` is rejected, nothing is assigned. The macro therefore makes `Draft.id` non-optional and `primaryKeyIsRowID == false` for every key on such a table.
6. **Integer keys the macro cannot see.** A macro reads syntax. For a key typed with another record's id (`var id: User.ID`, `@Column(primaryKey: true) var userID: User.ID`), through a type alias (`typealias Serial = Int`, as `RawID` or as the property's type), or with a user-defined `EntityIdentifier`, it cannot know that the stored value is an integer, and it treats the key as it treats a `String` key: `primaryKeyIsRowID == false`, no generated `rowID(of:)` (the protocol default returns `nil`), and a required `Draft.id` of the written type. Three consequences:
   - Loom binds such a key explicitly in every insert; SQLite never assigns it.
   - Observation and `Live` are table-level for the type (§6.5 rule 4).
   - The DDL is unaffected. `09-schema-and-migrations.md` §6.1 rule 2 chooses `INTEGER PRIMARY KEY` from the key column's storage class when the statement is rendered, so the column is still a rowid alias inside SQLite; Loom just does not rely on it. `autoincrement: true` on such a key is the diagnostic `AUTOINCREMENT requires an Int primary key`, because the macro cannot confirm the type.

   A table that shares another table's integer key and wants SQLite to assign nothing loses nothing by this. A table that wants assigned keys declares its own `RawID`.

### 6.5 Rowid vs `WITHOUT ROWID` policy

1. Every table is a rowid table unless `@Table(withoutRowID: true)` is written.
2. Reason: `sqlite3_update_hook` — the source of `rowDidChange` in `07-observation.md` — does not fire for `WITHOUT ROWID` tables. Writes to such tables are invisible to `ValueObservation`, `Live` and the `LiveRegistry`; only `db.notifyChanges(tables:)` or `pollExternalChanges` can surface them.
3. `withoutRowID: true` is documented as "unobservable"; in DEBUG, opening a database whose schema contains an observed `WITHOUT ROWID` table logs a warning when the first observation on it starts.
4. Rowid-precise observation (`observe(id)` filtering on `RowChange.rowID`) is only possible when `primaryKeyIsRowID`; the value to compare with is `T.rowID(of: id)`. For UUID keys, composite keys, integer keys the macro cannot see (§6.4 rule 6) and views observation is table-level, and so it is for a rowid-keyed type whose relationship loads read its own table, such as `Node.children: [Node]` (`07-observation.md` §6.9 rule 34).

### 6.6 Composite keys

1. Two or more `@Column(primaryKey: true)` stored properties, in declaration order, form the key. Their order is `primaryKeyColumns` order, `ID` field order, bind order, read order and DDL `PRIMARY KEY (…)` order.
2. The generated `struct ID` has memberwise `init` with labels equal to the property names, `static let columnCount`, `bind`, `read`. It is nested, so its name is `Membership.ID`.
3. `var id: ID` is computed and read-only. It is not a column. `Columns` has no `id` member; queries address key columns individually (`$0.userID`).
4. Key columns are absent from `Patch` and from the `SET` list of `updateSQL`. Changing a key is a delete plus insert. A table whose columns are all key columns (a link table) therefore has nothing to update: its `Patch` has no fields and its `updateSQL` is `selectByIDSQL` (`04-writes.md` §6.3 rule 7).
5. Key columns remain in `Draft` as required fields and in the `INSERT` column list.
6. `Hashable` for `ID` is synthesized; this is what `find(ids:)` and the `LiveRegistry` key on.

### 6.7 `find(ids:)` and `delete(ids:)`

1. `ids` is deduplicated preserving first occurrence. Empty input returns `[]` / `0` without preparing a statement or opening a transaction.
2. The list is split into chunks of at most 500 ids. Each chunk is padded to the next size in `[1, 2, 4, 8, 16, 32, 64, 128, 256, 500]` by repeating its last id, so a table has at most ten `IN`-list SQL variants in the statement cache instead of five hundred. Duplicates inside an `IN` list are harmless.
3. Single-column keys render `WHERE "t"."id" IN (?, ?, …)`; composite keys render `WHERE ("t"."a", "t"."b") IN (VALUES (?, ?), (?, ?), …)`: a row value on the left and a `VALUES` list as the subquery on the right, the form SQLite documents for row-value `IN` (row values, 3.15). A parenthesised list of row values, `IN ((?, ?), (?, ?))`, is accepted by SQLite 3.54 but is not in the documentation, which requires a subquery on the right; Loom does not render it. A `VALUES` list is not subject to the limit on compound `SELECT` terms (1 200 rows are accepted where a 1 200-term `UNION ALL` is refused), and the planner searches the key index once per row (`SEARCH membership USING INDEX sqlite_autoindex_membership_1 (user_id=? AND group_id=?)`, and the same search with `USING COVERING INDEX` for `DELETE … RETURNING`; checked on SQLite 3.54 with 2 and with 500 rows, on a table without `ANALYZE` statistics. With statistics that show the first key column to be nearly unique, the planner searches on that column alone and filters the second). Every key is bound through `EntityIdentifier.bind`, so one `?` group per id regardless of `columnCount`.
4. `find(ids:)` runs all chunks and one `loadRelationships` over the union inside one `db.transaction(kind: .deferred)`, so the result is a consistent snapshot. When the calling task is already inside a transaction it opens nothing, not even a savepoint: it only reads, and the enclosing transaction already provides the snapshot (`03-query-dsl.md` §6.3 rule 19). One chunk of a type without relationships is a single statement and opens no transaction either. Results are keyed by `id` into a dictionary and emitted in input order; ids with no row are skipped.
5. `delete(ids:)` returns the sum of the chunks' change counts (`execReturningChangeCount`; the statements have no `RETURNING` clause, `04` §6.8 rule 3). One chunk is one autocommit statement. Several chunks run inside `write {}`: an immediate transaction, or a savepoint when the caller is already in one, so a failing chunk undoes the earlier ones.
6. The SQL text is built at runtime from `T.tableName`, `T.primaryKeyColumns` and `T.selectList` with `quotedSQLIdentifier` (`12-loomcore-changes.md` §3.6); it is cached per `(table, list size)`. One internal renderer produces every by-key `IN` statement of Loom: `find(ids:)`, `delete(ids:)` and the relationship batches of `05-relationships.md` §6.4 (`inListSQL`). The text of a `SELECT` over the key columns is therefore the same whoever asks: `find(File.self, ids:)` with two ids and the to-one batch that loads two `File` rows execute the same statement and share one cache entry. The exact shapes, with no parentheses around the `IN` predicate, are those of §5.3; a relationship batch over a foreign-key column differs only in the column it names and in its `ORDER BY` (`05-relationships.md` §5).

### 6.8 Typed-ID ergonomics

1. `$0.userID` is `ColumnExpression<User.ID>`; `user.id` is `User.ID`, which is an `Expression` with `ExpressionValue == User.ID`. LoomCore's `==` requires `R.ExpressionValue == ExpressionValue`, so `$0.userID == user.id` type-checks and renders `"user_file"."user_id" = ?` binding the raw value. The named form `$0.userID.eq(user.id)` follows the same rule (`03` §3.6).
2. `$0.userID == file.id`: `File.ID` is `EntityID<File, UUID>`; no `==` overload unifies `EntityID<User, Int>` with it. The call does not compile. The message depends on LoomCore's set of `==` overloads; with the overloads of `12-loomcore-changes.md` §3.12 in place Swift 6.4 reports `operator function '==' requires the types 'EntityID<File, UUID>' and 'ColumnExpression<User.ID>.ExpressionValue?' (aka 'Optional<EntityID<User, Int>>') be equivalent`. `CompileFailTests` asserts that the line fails, not the wording. Comparing by raw value is explicit: `$0.userID.rawValue`-style accessors do not exist on columns; write `$0.userID == User.ID(file.id.rawValue as Int)` only if the raw types happen to match, which is a deliberate hurdle.
3. Optional foreign keys (`User.ID?`) compare with LoomCore's optional overloads: `$0.ownerID == user.id` works, and `$0.ownerID == nil` renders `"t"."owner_id" IS NULL` (`t` is the table), the same as `$0.ownerID.isNull()` (`03-query-dsl.md` §3.6). Comparing with an optional *variable* (`$0.ownerID == maybeID`) keeps SQL `=` semantics and matches nothing when the variable is `nil`; `.is(maybeID)` is the null-safe form.
4. `User.ID` values can be sorted (`Comparable`) and used as dictionary keys and in `Set`.
5. `let id: User.ID = 42` works in tests; `UserFile.ID()` makes a fresh UUID key; `UserFile.ID(uuid)` wraps an existing one.

### 6.9 Foreign-key inference

1. The macro inspects the written type of each stored property that is a column. If it is a member type `X.ID`, `X.ID?`, or `Optional<X.ID>` — where `X` is one or more dotted identifiers — and `@Column(references:)` is `.inferred` (the default), the column is a foreign key to `X`. The macro emits `ForeignKeyDescriptor(column:target: X.self, keyPath:nullable:)` and `ForeignKeySchema(columns: [col], target: X.self, onDelete:onUpdate:)`. Two refinements concern the table's own id type:
   - **The own key is not a foreign key.** The key property of a `RawID` table (`var id: ID`, also spelled `Self.ID` or `<StructName>.ID`, §6.3) gets no descriptor, no constraint and no derived index. Without this rule `var id: Node.ID` would be a foreign key from `node.id` to `node.id`, and it would compete with the real self-reference when `children: [Node]` is resolved (`05-relationships.md` §6.3 rule 8). A key typed with *another* record's id is unaffected: `var id: File.ID` (a table that shares `File`'s key) and `@Column(primaryKey: true) var userID: User.ID` are keys and foreign keys at once. Two things follow for such a table, say `FileNote` with `var id: File.ID`. Its `ID` *is* `File.ID`, so a call that infers the entity from the id's type addresses `File`, not `FileNote`: `db.update(note.id) { … }` is an update of the `file` table. Every keyed call on a shared-key table names the type: `db.update(FileNote.self, id: note.id) { … }`, `db.find(FileNote.self, id:)`, `db.delete(FileNote.self, id:)` (`04-writes.md` §6.14). And the key is explicit even when `File.RawID` is an integer: `primaryKeyIsRowID == false` and `Draft.id` is required (§6.4 rule 6).
   - **Self-references in any spelling.** In a table with a single-column key, a column that is not the key and is typed `ID`, `Self.ID` or `<StructName>.ID`, optional or not, is a foreign key to the enclosing table: `var parentID: ID?`, `var parentID: Self.ID?` and `var parentID: Node.ID?` all emit `ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true)`. The macro knows the enclosing type's name, so the bare and `Self` spellings need no member-type shape. All three compile: the `Self` spelling is kept in the extensions and replaced by the struct's name in `Columns`, `Draft` and `Patch` (`01-models-and-macros.md` §6.8 rule 6). In a table without a key the macro generates no `ID`, and a bare `ID` there is whatever type the surrounding scope gives that name: an ordinary column.
2. `X` must conform to `TableRecord` for `X.self` to type-check as `any TableRecord.Type`; otherwise the generated extension does not compile (`cannot convert value of type 'X.Type' to expected argument type 'any TableRecord.Type'`). `X.ID` not existing is a compiler error at the property. Two cases reach the first error and have the same fix, `@Column(references: .none)`: `X` is a `@View` with its own `EntityID` key (a view cannot be referenced by a constraint), and `X` is a hand-written `Record`.
3. The target's table and key columns are not known to the macro. `ForeignKeySchema` reads `target.tableName` and `target.schema.primaryKey` when `createTableSQL()` runs, and `ForeignKeyDescriptor.resolvedTargetColumns()` reads the same key for a caller that asks for it. A target table without a primary key (possible only for a hand-written `TableRecord`; a `@Table` type without a key has no `ID` to name) throws `LoomORMError.unsupported("Foreign key \"user_file\".\"user_id\" references \"user\", which has no primary key")` in both places (`createTableSQL()` and `renderDDL()` are throwing for this reason, `09` §3.1). Relationship loading does not read the target's key columns and never throws this error: `RelationshipLoader` matches a descriptor to a parent by its `target` and builds the child statement from the descriptor's own `columns` (`05-relationships.md` §6.3 rule 2, §6.4), and its parent is `Identified` by a compile-time constraint.
4. Composite-key targets are not supported in 1.0. The macro cannot detect the case, because it cannot see that `Membership.ID` is a generated composite struct; the compiler does: a column must be `Bindable` and a composite `ID` is not. `Columns` still compiles, because `ColumnExpression<T>` does not constrain `T`; the errors come from the generated `read` (`type 'Membership.ID' has no member 'column'`) and `schema` (`type 'Membership.ID' has no member 'defaultSQLStorageType'`). Store the parts as separate columns (`userID: User.ID`, `groupID: Group.ID`); each is then an ordinary foreign key to its own table. A constraint on the pair is written in a migration (`09` §3.3).
5. `@Column(references: .none)` suppresses the constraint. The column is a plain `Bindable` of type `X.ID` with no `FOREIGN KEY` clause, no derived index and no `ForeignKeyDescriptor`. Consequences for relationships (`05-relationships.md` §6.2–6.3): a sibling `var x: X?` is still a to-one relationship, because to-one loading only needs the key value and `X: Identified`; the column cannot be the inverse of a to-many relationship, because inverse resolution reads descriptors. Use it for soft references, for ids of rows in other databases, and for references to identified views.
6. `@Column(references: .table("legacy_user", column: "pk"))` emits a `ForeignKeySchema` with explicit names and no `TableRecord` target. It never produces a `ForeignKeyDescriptor` and never takes part in relationship resolution. The written type need not be an `EntityID`.
7. Index. The columns of every foreign key, inferred or explicit, get an index `idx_<table>_<column>` unless `@Column(index: false)` is written or another index already starts with them: the primary key, a `unique` column, a `#Unique`/`#Index` declaration (`09` §6.1 rule 6). For `Membership` this means `user_id` (the first key column) gets none and `group_id` gets `idx_membership_group_id`. The rule is applied when DDL is rendered, not by the macro; `index: false` is carried as `ForeignKeySchema(…, index: false)`.
8. `onDelete` defaults to `.restrict`, `onUpdate` to `.cascade`. With `foreign_keys = ON` (default), a `delete(User.self, id:)` that still has `user_file` rows fails with `LoomORMError.foreignKeyViolation`. SQLite reports a `RESTRICT` failure with its own extended code, not with the one it uses for other foreign-key failures; the mapping in `11-errors.md` §6.1 covers both, so the Loom error is the same.
9. Nullable foreign keys (`User.ID?`) are `NULL`-able columns; `nullable: true` lets `RelationshipLoader.loadToOne` skip `nil` parents.

### 6.10 `Identifiable`

1. `Identified: Identifiable`, and the macro never writes `Identifiable`: the generated extension is `extension User: Loom.Identified { … }`, and `Identifiable` is not in the macro's `conformances:` list (`01-models-and-macros.md` §3.5, §6.5). The refinement makes every keyed model `Identifiable`. A model may state `Identifiable` itself as well, in its inheritance clause, in an extension in the same file or in another file: restating a conformance that a refining protocol implies is legal. If the macro wrote it too, each of those models would fail to compile with `redundant conformance of 'User' to protocol 'Identifiable'`, an error and not a warning, and the macro could not avoid it by looking at the inheritance clause, because it cannot see extensions (checked with Swift 6.4: the error for a conformance stated in the inheritance clause and for one stated in an extension; no error in any placement when the macro writes only `Loom.Identified`).
2. For single stored keys, `id` is the stored property, so `Identifiable` is satisfied directly. For composite keys and for `@Column(primaryKey: true)` on a property not named `id`, the macro generates `var id: ID { … }`.
3. Types without a key are not `Identifiable`. Lists of them in SwiftUI need an explicit `id:` key path.
4. `Live<Entity>` requires `Identified`; it forwards `id`.

### 6.11 `EntityID` in JSON columns and `Codable` models

1. Inside a `JSON<T>` column (`@Column var meta: JSON<Meta>`), a `Meta` field of type `User.ID` is encoded as a bare number (`{"owner": 42}`) and a `File.ID` as a bare UUID string. There is no `rawValue` wrapper.
2. LoomCore's JSON functions extract a node as a typed expression: `$0.meta.jsonExtract("$.owner", as: User.ID.self) == user.id` renders `(JSON_EXTRACT("t"."meta", '$.owner') = ?)` and binds the raw integer, which works because the JSON holds a number and the id binds as one. For UUID raw values the two sides have different shapes: the id binds as a 16-byte `BLOB` while the JSON holds the text form, so the comparison never matches. Extract as text and compare with the string instead: `$0.meta.jsonExtract("$.file", as: String.self) == file.id.rawValue.uuidString`.
3. A `Codable` DTO that contains `User.ID` round-trips through `JSONEncoder`/`JSONDecoder` without custom coding keys.
4. A composite `ID` is not `Codable` by default (§4.4).

### 6.12 Concurrency

1. `EntityID` and all generated `ID` structs are `Sendable` value types; they cross actor boundaries freely.
2. `find(ids:)` / `delete(ids:)` run on `DatabaseActor`. When a call spans several statements (more than one chunk, or relationship loading) it runs them inside one transaction (§6.7 rules 4–5), and other tasks' statements wait at LoomCore's transaction gate until it ends; a single statement opens none.

### 6.13 Keys on views

1. A `@View` declares a key with the same forms as a table (§4.1) and becomes `Identified`, and through it `Identifiable`. It never becomes `TableRecord` or `IdentifiedTableRecord`, so every write entry point rejects it at compile time.
2. The key is a declaration, not a constraint. SQLite cannot enforce uniqueness of a view's columns; the author guarantees that the `SELECT` yields at most one row per key value (a `GROUP BY` on the key, or the key of the single table the view filters). When `selectByIDSQL` yields more than one row, `find` returns the first row SQLite produced and, in DEBUG builds, logs a fault once per view type. The fault names the view and its key columns (`primaryKeyColumns`) and never the key value, which is stored data. `find(ids:)` keeps the first row per key. `Live` and the identity map (`08-live-objects.md`) hold one object per key.
3. `primaryKeyIsRowID` is `false` and `rowID(of:)` returns `nil`, whatever the key's type: a view has no rowid, and SQLite's update hook reports changes of the underlying tables, not of the view. `observe(id)` and `Live` on a view are therefore table-level over the tables the view reads (`07-observation.md`).
4. A key column that is `NULL` in some row fails decoding with LoomCore's `nullValue`, as any non-optional column does. A view over an outer join must not use a column from the optional side as its key.
5. A view is never a foreign-key target (§6.9 rule 2). When the view's key reuses a table's id type (`var id: File.ID`), other tables' `File.ID` columns reference `File`, as they always do, and the view row is reachable through the same value.
6. `autoincrement` on a view key is ignored with the warning of `01-models-and-macros.md` §6.6; `withoutRowID` does not exist on `@View`.

## 7. Safety defaults

| Default | Value | Override |
|---|---|---|
| Table kind | rowid table | `@Table(withoutRowID: true)` |
| Integer key | `INTEGER PRIMARY KEY`, no `AUTOINCREMENT` | `@Column(autoincrement: true)` |
| Key column nullability | `NOT NULL` (non-rowid keys) | none |
| FK inference | on for `X.ID` / `X.ID?` | `@Column(references: .none)` / `.table` |
| FK index | created unless another index already starts with the column | `@Column(index: false)` |
| FK actions | `ON DELETE RESTRICT ON UPDATE CASCADE` | `onDelete:` / `onUpdate:` |
| `foreign_keys` pragma | `ON` (`10`) | `DatabaseConfiguration.foreignKeys` |
| `IN` list size | ≤ 500, padded to fixed sizes | none |
| Key predicate | every key column table-qualified | none |
| Integer key the macro cannot see (`X.ID`, an alias) | explicit key: never assigned by SQLite, never treated as a rowid | declare `typealias RawID = Int` |
| Cross-entity id comparison | compile error | compare raw values explicitly |
| `== nil` on an id column | renders `IS NULL` | — |
| `== optionalVariable` on an id column | SQL `=`: no match when `nil` | `.is(_:)` for null-safe equality |
| View key | declared, unenforced, never a rowid | none |

Refused without asking: `WITHOUT ROWID` without a key; `autoincrement` on non-rowid keys; composite foreign keys (by the compiler, §6.9 rule 4); a foreign key whose target is a view (by the compiler, §6.9 rule 2); `RawID` plus `@Column(primaryKey: true)` on another property; a user `var id` beside a differently named `@Column(primaryKey: true)`.

## 8. Errors

| Situation | Error |
|---|---|
| `require(T.self, id:)` finds no row | `LoomORMError.notFound(entity: T.tableName, id: String(describing: id))`, e.g. `entity: "user_file"`, `id: "UserFile#3B2C…"` |
| FK target table has no primary key, at DDL rendering (`createTableSQL()`, `renderDDL()`) and from `ForeignKeyDescriptor.resolvedTargetColumns()` | `LoomORMError.unsupported(String)` |
| FK violation on insert/update/delete, including a parent delete or key change refused by `RESTRICT` | `LoomORMError.foreignKeyViolation(message:)` (mapping in `11-errors.md` §6.1) |
| Duplicate key on insert | `LoomORMError.uniqueViolation(table:columns:)` (`SQLITE_CONSTRAINT_PRIMARYKEY` / `_UNIQUE`) |
| Rowid outside `Int32` read into an `Int32` key | `LoomError.core(.typeMappingFailed, …)` (LoomCore, unchanged) |
| `EntityID.column` on `NULL` | `LoomError.core(.nullValue, …)` (LoomCore, unchanged) |

Compile-time diagnostics from the macro, with their texts in `01-models-and-macros.md` §6.6: `RawID` without `var id: ID` (`table.rawIDWithoutIDProperty`); `var id` of wrong type (`table.idTypeWithRawID`); `RawID` with `@Column(primaryKey: true)` on another property; `withoutRowID` without key (`table.withoutRowIDWithoutKey`); `autoincrement` misuse; reserved name `id`/`ID` conflict.

Compile-time errors from the compiler in generated code, with their documented meaning: `type 'Membership.ID' has no member 'column'` and `type 'Membership.ID' has no member 'defaultSQLStorageType'` (a column typed with a composite key, §6.9 rule 4); `cannot convert value of type 'X.Type' to expected argument type 'any TableRecord.Type'` (foreign key to a view or a hand-written record, §6.9 rule 2).

## 9. Interaction with other specs

- `01-models-and-macros.md` §3–4: the `@Table` attribute, `@Column` arguments (`primaryKey`, `autoincrement`, `references`, `index`, `onDelete`, `onUpdate`), naming (`userID → user_id`), access-level propagation, reserved names.
- `03-query-dsl.md` §3.5–3.6, §6.6: `==` typing on `ColumnExpression<EntityID>`, `== nil` rendering `IS NULL`, `.is(_:)`, typed `in(_:)` with id columns.
- `04-writes.md` §3–6: `IdentifiedTableRecord` (with `deleteByIDSQL`), `Draft.id` shapes, `insert` filling rowid keys from `RETURNING`, `update(row)` and `delete(row)` using `primaryKeyPredicate`, `find`/`require`/`exists`, `delete(ids:)`; §6.14: which table a keyed call addresses when two tables share an id type.
- `05-relationships.md` §6: `ForeignKeyDescriptor` matching (`target == Parent.self`), `nullable`, to-one loading through `references: .none` columns, select-in batches, which use the bucketing, the row-value form and the renderer of §6.7 (rule 6; `05-relationships.md` §6.4).
- `07-observation.md` §6: `primaryKeyIsRowID` and `rowID(of:)` for rowid-level filtering; `WITHOUT ROWID` unobservability; table-level observation of identified views.
- `08-live-objects.md` §6: `LiveRegistry` keyed by entity type and id; batched refresh through `find(ids:)`; `rowID(of:)` for row-precise refresh; live objects of identified views.
- `09-schema-and-migrations.md` §5–6: `INTEGER PRIMARY KEY [AUTOINCREMENT]`, `PRIMARY KEY (…)`, FK constraints resolved from `target`, derived FK indexes (rule 6), `WITHOUT ROWID`.
- `11-errors.md`: `notFound`, `unsupported`, constraint mapping.
- `12-loomcore-changes.md` §3.6: `quotedSQLIdentifier` used by the runtime `IN`-list renderer; §3.15: `recordingExecutedSQL` and `statementStatistics` used by the tests below.

## 10. Prior art and rationale

| Source | Taken | Rejected |
|---|---|---|
| StructuredQueries `PrimaryKeyedTable`, `Draft` with optional key, `@Selection ID` for composites | Optional `Draft.id` for auto keys; composite key as a generated selection-like struct | Its `ID` is untyped (`Int`); Loom wraps it so entity ids cannot be mixed |
| Point-Free `Tagged` | The phantom-type idea behind `EntityID<Entity, RawValue>` | A general-purpose `Tagged<Tag, Raw>`; Loom's wrapper is specialised so `Bindable`/`Identifiable`/FK inference can key on it |
| Hibernate/JPA `@EmbeddedId`, `@IdClass` | Nested value-type composite id with ordered fields | `@IdClass` (duplicate field declarations); annotations on a separate class |
| Drift `Companion` / `Value.absent()` | Auto-assigned keys are absent from the insert companion | `Value<T>` wrapper on every field (Loom uses `ID?` only for the key; `Patch` covers partial updates) |
| SeaORM `ActiveValue::NotSet` | Same absence idea | Per-field tri-state on inserts |
| GORM zero-value pitfall (`ID == 0` means "insert", `WHERE id = 0` silently matches nothing) | Motivates `ID?` with `nil`, never `0`, as "unassigned" | Sentinel values |
| GRDB `inserted(_:)`/`didInsert(with:)` using `last_insert_rowid` | Filling the key after insert | `lastInsertedRowID` — it is a connection-global counter that races across `await`; `RETURNING` is atomic |
| RelationalSwift `KeyType` tuples `(Int32, String)` with `key.0`/`key.1` | Positional bind/read of composite keys; `PrimaryKeyAccessible` split | Tuples are not `Hashable`/nominal: cannot be dictionary keys, cannot carry `Identifiable`, cannot be typed per entity |
| SQLite docs on `WITHOUT ROWID` and `sqlite3_update_hook` | Rowid by default so change hooks fire | `WITHOUT ROWID` by default for clustered keys |
| SQLite docs on `AUTOINCREMENT` ("should be avoided if not strictly needed") | Opt-in | Auto on every integer key |
| Spring Data `findAllById` | `find(ids:)` with input-order results | Unspecified order |

Rejected alternatives:

- **`Identifiable.ID` directly as the raw type (`var id: Int`) as the recommended form.** Supported for migration ease, but `RawID` + `EntityID` is the documented default because an `Int` id of a `User` and of a `File` are interchangeable at the call site.
- **Generating `struct ID` for single keys too.** It would be uniform but costs a nominal type per table; `EntityID` gives the same guarantee without per-table code.
- **Capturing the target table name in the macro (`references: "user"`)**. The macro sees only the token `User`; hard-coding the table name would break under `@Table("accounts")` on the target. Runtime resolution through `tableName` is exact.
- **JSON-aggregate or subselect for `find(ids:)`.** An `IN` list with bound values is cacheable and index-friendly; padding bounds the variant count.
- **`WHERE rowid IN (…)` for rowid tables.** Equivalent to the key form when `primaryKeyIsRowID`; one code path is simpler.

## 11. Test plan

`EntityIDTests` (`LoomTests`, Swift Testing):

- `rawRepresentableRoundTrip` — `User.ID(rawValue: 7).rawValue == 7`, `User.ID(7) == User.ID(rawValue: 7)`.
- `hashableAndSendable` — distinct raw values hash differently; ids usable as `Set`/`Dictionary` keys; `Sendable` checked by passing across a `Task`.
- `storageTypeMatchesRaw` — `User.ID.defaultSQLStorageType == "INTEGER"`, `UserFile.ID.defaultSQLStorageType == "BLOB"`, `EntityID<Setting, String>.defaultSQLStorageType == "TEXT"`.
- `bindsAndReadsThroughLoomCore` — insert a `UserFile.ID` with `db.exec(raw:binding:)`, read it with `UserFile.ID.column(of:at:)`; UUID stored as a 16-byte BLOB.
- `codableIsSingleValue` — `JSONEncoder` emits `42` and `"8-4-4-4-12"`, never `{"rawValue":…}`; decoding the same text yields equal ids; a DTO with `User.ID` and `File.ID` fields round-trips.
- `dictionaryKeys` — `[User.ID: String]` encodes as a JSON object keyed by number text (`{"7":"a"}`); `[UserFile.ID: Int]` encodes as a flat array (`["<uuid>",1]`), exactly as `[UUID: Int]` does; both round-trip.
- `comparableOrdersByRaw` — `[User.ID]` sorts ascending by raw value.
- `integerLiteral` — `let id: User.ID = 42`; does not compile for `UserFile.ID` (negative test via `#if` documentation only).
- `descriptionFormat` — `"User#42"`, `"UserFile#<uuid>"`.
- `freshUUIDInitializer` — `UserFile.ID()` produces distinct values.
- `typedComparisonTypeChecks` — `where { $0.userID == user.id }` renders `"user_file"."user_id" = ?` and binds `Int`.

`IdentifierMacroTests` (`LoomMacrosTests`, `assertMacroExpansion`):

- `rawIDIntGeneratesEntityIDAndRowidFlag` — `User` expansion from §4.3.
- `rawIDUUIDGeneratesDraftDefault` — `UserFile.Draft.init(id: ID = ID(UUID()), …)`, `primaryKeyIsRowID = false`, no `rowID(of:)`. `uuidKeyDefaultFollowsSpelling` (§6.3 rule 5) — `typealias RawID = Foundation.UUID` → `Draft.init(id: ID = ID(Foundation.UUID()), …)`, and the model compiles in a module that declares its own type named `UUID`; `typealias RawID = UUID` → `ID(UUID())`; `typealias Key = UUID` with `typealias RawID = Key`, a bare `var id: UUID`, and `@Column(primaryKey: true) var token: UUID` → `Draft.init` has no default for the key; a draft of each of the three built without its key is a `CompileFailTests` case, and with an explicit key each inserts in `LoomTests`.
- `rowIDAccessor` — `User` and `Counter` get `rowID(of:)`; called through a generic `T: Identified` it returns the key as `Int64` for them and `nil` for `UserFile` and `Membership`.
- `rawIDStringRequiresDraftID` — no default on `Draft.id`.
- `bareIntIDIsRowid` — `Counter`: `typealias ID = Int`, `Draft.id: Int? = nil`.
- `bareStringID` — `Setting`: `typealias ID = String`, required `Draft.id`.
- `primaryKeyColumnNotNamedID` — `@Column(primaryKey: true) var code: String` → `typealias ID = String`, `var id: ID { self.code }`.
- `noKeyGeneratesNoIdentified` — `LogLine` has no `Identified` and no `IdentifiedTableRecord` extension and no `ID`; `LogLine` is not `Identifiable` (compile-fail: passing it to `func f<T: Identifiable>(_: T.Type)`).
- `viewKey` — `FileUsage` (§4.6): `Identified` extension without `deleteByIDSQL`, `primaryKeyIsRowID = false`, `typealias ID = File.ID`, `Live` typealias; `autoincrement` on a view key warns.
- `rawIDWithRedundantPrimaryKeyOnID` — `@Column("pk", primaryKey: true) var id: ID` with `RawID` expands like `@Column("pk") var id: ID`.
- `withoutRowIDMakesIntKeyExplicit` — `@Table(withoutRowID: true)` + `RawID = Int` → `Draft.id: ID` required, `primaryKeyIsRowID = false`.
- `autoincrementRendersInSchema` — `@Column(autoincrement: true)` → `TableSchema` flag; diagnostic on a UUID key.
- `identifiableNeverWritten` — the expansions of `User`, `UserFile`, `Membership` and `FileUsage` contain `: Loom.Identified {` and nowhere the word `Identifiable`; the expansion of `struct User: Identifiable { … }` is the same text. In `LoomTests`, four copies of a keyed model compile and pass `func f<T: Identifiable>(_: T.Type)`: one that does not mention `Identifiable`, one that states it in the inheritance clause, one that states it in an extension in the same file, one that states it in an extension in another file (§6.10 rule 1).
- `integerKeySpellings` — `primaryKeyIsRowID` is `true` and `Draft.id` is optional for `RawID = Int`, `RawID = Int64`, `var id: Int` and `@Column(primaryKey: true) var code: Int32`; it is `false`, with a required `Draft.id` and a `rowID(of:)` that returns `nil`, for `var id: User.ID`, for `@Column(primaryKey: true) var userID: User.ID`, and for `typealias Serial = Int` used as `RawID` or as the type of `id` (§6.4 rule 6). `UserProfile.Draft(bio:)` without `id` is a `CompileFailTests` case.
- `keyPredicateIsQualified` — `primaryKeyPredicate` is `"user"."id" = ?` for `User`, `"membership"."user_id" = ? AND "membership"."group_id" = ?` for `Membership` and `"v_file_usage"."id" = ?` for `FileUsage`; every by-id statement of §5 contains it verbatim.
- Diagnostics: `rawIDWithoutIDProperty` (`table.rawIDWithoutIDProperty`: `RawID` with no `id`, and with a computed `id`), `idTypeWithRawID` (`table.idTypeWithRawID`: `var id: Int` and `var id: ID?` next to `RawID`; `ID`, `Self.ID` and `<StructName>.ID` are accepted), `rawIDWithPrimaryKeyOnOtherColumn`, `userIDBesidePrimaryKeyColumn`, `withoutRowIDWithoutKey` (`table.withoutRowIDWithoutKey`). Each asserts the message of its row in `01-models-and-macros.md` §6.6.

`CompileFailTests` (`03-query-dsl.md` §11): a column typed `Membership.ID` (not `Bindable`; the expected diagnostics are the two of §6.9 rule 4); a column typed `SomeView.ID` without `references: .none` (target is not a `TableRecord`); `$0.userID == file.id` (the fixture must fail to compile; its message is not asserted, §6.8 rule 2).

`CompositeIDMacroTests` (`LoomMacrosTests`):

- `membershipFullExpansion` — the exact text of §4.4.
- `keyOrderFollowsDeclaration` — swapping the two `@Column(primaryKey: true)` lines swaps `primaryKeyColumns`, `ID` fields, bind and read order, and the DDL.
- `keyColumnsAbsentFromPatchAndUpdateSet`.
- `accessLevelPropagates` — `public struct Membership` → `public struct ID`, `public var id`.
- `threeColumnKey` — `columnCount = 3`, predicate with two `AND`s.
- `keyColumnsNamedLikeBindParameters` — a composite key made of `index`, `stmt` and `result`: `ID.bind` reads `self.index`, `self.stmt` and `self.result`, the computed `id` is `ID(index: self.index, stmt: self.stmt, result: self.result)`, and the type compiles and round-trips in `CompositeIDTests` (`01-models-and-macros.md` §6.8).

`CompositeIDTests` (`LoomTests`, in-memory database):

- `insertFindUpdateDeleteByCompositeID` — round trip through `insert`, `find(Membership.self, id:)`, `update(row)`, `delete(Membership.self, id:)`.
- `idIsHashable` — `Set<Membership.ID>`; `LiveRegistry` key equality.
- `findIDsRowValueIN` — `find(ids:)` with 2 and with 501 ids; SQL text captured with `recordingExecutedSQL` (`12` §3.15) contains `IN (VALUES (?, ?), (?, ?))` and no `IN ((`; results in input order. `deleteIDsRowValueIN` — `delete(Membership.self, ids:)` with 3 ids (one unknown) returns `2` and records the same `VALUES` form without `RETURNING`.

`FindByIDsTests` (`LoomTests`):

- `emptyInputNoStatement`, `deduplicatesAndPreservesOrder`, `missingIDsOmitted`, `chunksAt500` (1 001 ids → three `SELECT` statements with lists of 500, 500 and 1), `paddingRepeatsLastID` (3 ids → list size 4, binder count 4), `relationshipsLoadedOnce` (one `file` batch for all chunks), `deleteIDsReturnsCount`, `runsInsideOneTransaction` (the recorded SQL starts with `BEGIN DEFERRED TRANSACTION` and ends with `COMMIT TRANSACTION`, the texts LoomCore issues, with every chunk and the relationship batches between them and no second pair), `noSavepointInsideCallerTransaction` (recorded inside the body of `read {}` and of `write {}`, the SQL holds no statement that starts with `BEGIN` or with `SAVEPOINT`), `singleChunkWithoutRelationshipsOpensNothing` (`find(User.self, ids:)` with 3 ids records one statement, the `SELECT`), `acceptsSendableCollections` (`find` and `delete` called with `[User.ID]`, `Set<User.ID>`, an `ArraySlice` and a dictionary's `keys` compile and return the same rows; a non-`Sendable` collection type is a `CompileFailTests` case), `deleteIDsSeveralChunksIsAtomic` (a failing second chunk leaves the first chunk's rows in place), `sharesStatementWithRelationshipBatch` (`find(File.self, ids:)` with two ids, then a `UserFile` fetch whose rows reference two files: the recording holds the same `SELECT … FROM "file" WHERE "file"."id" IN (?, ?)` text twice and `statementStatistics` shows one prepare for it, §6.7 rule 6).

`ForeignKeyInferenceTests` (`LoomMacrosTests` + `LoomTests`):

- `userIDInfersForeignKey` — `UserFile.foreignKeys` has two descriptors with `target == User.self` / `File.self`, `nullable == false`.
- `ownKeyIsNotAForeignKey` — `Node` declared with `var id: Node.ID`, and again with `var id: Self.ID` and `var id: ID`: `Node.foreignKeys` holds only the `parent_id` descriptor, `schema.foreignKeys` one entry, and the DDL one `FOREIGN KEY` clause; `children: [Node]` resolves without `@Relation(inverse:)`. All three declarations compile, and in the `Self.ID` one `Columns.id` is `LoomCore.ColumnExpression<Node.ID>` and `Draft.id` is `Node.ID?` (`01-models-and-macros.md` §6.8 rule 6).
- `selfReferenceSpellings` — `parentID` typed `ID?`, `Self.ID?` and `Node.ID?` → the same descriptor (`target == Node.self`, `nullable == true`) and `FOREIGN KEY ("parent_id") REFERENCES "node" ("id")`; all three compile and insert through `Node.Draft(parentID: root.id)`; deleting a node that has children → `.foreignKeyViolation`.
- `sharedKeyIsAForeignKey` — `@Table struct FileMeta { var id: File.ID; … }` → `primaryKeyColumns == ["id"]` and one descriptor with `target == File.self`.
- `sharedIntegerKeyIsExplicit` — `@Table struct UserProfile { var id: User.ID; var bio: String }`: `primaryKeyIsRowID == false`, `UserProfile.rowID(of:)` is `nil`, the `CREATE TABLE` text still declares `"id" INTEGER PRIMARY KEY`, and `insert(UserProfile.Draft(id: user.id, bio: "…"))` stores the row under the user's key (§6.4 rule 6).
- `optionalUserIDIsNullable` — `var ownerID: User.ID?` → `nullable: true`, column `NULL`-able.
- `referencesNoneSuppresses` — no descriptor, no schema FK, no index.
- `referencesTableEmitsSchemaOnly` — schema FK with explicit names; `foreignKeys` unchanged.
- `targetResolvedAtRuntime` — `@Table("accounts") struct User` → DDL references `"accounts"`.
- `keylessTargetThrowsUnsupported` — hand-written `TableRecord` target whose `schema.primaryKey` is empty, with an `ID` typealias → `try createTableSQL()` throws `.unsupported`, and so do `Schema.renderDDL()` and `resolvedTargetColumns()` on the descriptor; loading a to-many relationship whose parent is that record (made `Identified` by hand for the test) does not throw `.unsupported`, because the loader reads the descriptor's own columns and not the target's key (§6.9 rule 3).
- `foreignKeyIndexDefault` — `idx_user_file_user_id`, `idx_user_file_file_id` exist after the statements of `createIndexSQL()` ran (after a fresh install from Phase 2 on); `index: false` removes one; `Membership` has `idx_membership_group_id` and no `idx_membership_user_id`.
- `referencesNoneStillLoadsToOne` — `@Column(references: .none) var fileID: File.ID` with `var file: File?` loads `file`; the same column is not accepted as a to-many inverse (`.unresolvedRelationship`).
- `restrictBlocksParentDelete` — deleting a `User` with files → `.foreignKeyViolation`.
- `rowidKeyAssignedOnInsert` — `User.Draft(name:)` inserted twice yields ids 1 and 2; `insert(row)` with explicit id 10 keeps 10.
- `withoutRowIDUnobservable` — DEBUG warning emitted on first observation (log capture), `rowDidChange` never fires.

`IdentifiedViewTests` (`LoomTests`):

- `findOnView` — `find(FileUsage.self, id: file.id)` returns the aggregated row; `exists` and `require` behave as for tables.
- `duplicateKeyReturnsFirst` — a deliberately wrong view that yields two rows per key: `find` returns one row and logs a fault once (log capture, DEBUG); the fault text holds the view's name and `id`, the key column, and does not hold the text of the key value that was looked up (§6.13 rule 2).
- `viewIsNotWritable` — compile-fail: `db.delete(FileUsage.self, id:)`, `db.update(usage)`.
- `observeViewByID` — a write to `user_file` re-emits `observe(FileUsage.self, id:)`. This case needs observation (`07-observation.md`) and runs with the phase that delivers it; the other three need only `find`, `exists` and `require`.

## 12. Open questions

1. **`ExpressibleByIntegerLiteral` for `Int64`/`Int32` raw values.** Proposed default: `Int` only; others use `ID(7)`. Adding conditional conformances for the other integer types is additive and can land later.
2. **Composite `ID` and `Codable`.** Proposed default: not generated; users extend. Could become automatic when every key type is `Codable`, but the macro cannot see that.
3. **Composite foreign keys.** Proposed default: unsupported in 1.0 (§6.9 rule 4). `ForeignKeyDescriptor.columns` and the row-value `IN` rendering already carry several columns; what is missing is a declaration, for example a type-level `#ForeignKey<Self>(\.userID, \.groupID, references: Membership.self)` in the style of `#Index`.
4. **Padding `IN` lists.** Proposed default: as in §6.7. If profiling shows the duplicate bindings cost more than cache misses save, drop padding and rely on the 256-entry LRU.
5. **Reporting `description` in errors.** `notFound(id:)` carries `"UserFile#<uuid>"` next to `entity: "user_file"`, so the type name and the table name both appear. Proposed default: keep; it is unambiguous in logs.
6. **Detecting duplicate view keys.** §6.13 rule 2 logs in DEBUG when a by-id select returns two rows. A stronger check (`SELECT key, COUNT(*) … GROUP BY key HAVING COUNT(*) > 1` in DEBUG validation) costs a full scan of the view at startup. Proposed default: the cheap check only.
7. **Rowid tracking for non-rowid keys.** A UUID-keyed table is still a rowid table, so SQLite reports a rowid for each change, but Loom cannot map it to a key without reading the row. `07-observation.md` and `08-live-objects.md` therefore fall back to table-level invalidation for such keys. Selecting the hidden `rowid` next to the columns would make the mapping possible; it is on the roadmap (`13-roadmap.md`).

Resolved since the first draft:

- **`Identifiable` in the generated extension.** Not written (§6.10 rule 1); the earlier text wrote it unless the inheritance clause named it, which fails for a conformance stated in an extension.
- **Rowid treatment of a key typed `X.ID`.** Decided by spelling: explicit key (§6.4 rule 6). Requirement 7 and §4.1 disagreed before.
- **Two texts for the by-key `IN` statement.** One renderer and one text (§6.7 rule 6).
- **`ForeignKeySchema` target for `.table(_:column:)` references.** `target: (any TableRecord.Type)?` plus `targetTable: String?`, exactly one set (`09` §3.1).
- **Keys on views.** Supported as declared keys (§6.13).
- **`EntityID` coding.** Written out as single-value coding; the first draft relied on standard-library defaults that do not apply to a generic raw value.
