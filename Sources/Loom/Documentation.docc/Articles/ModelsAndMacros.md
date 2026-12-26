# Models and Macros

Declare tables and views as Swift structs, and learn exactly what `@Table`, `@View`, `@Column`, `@Transient`, `#Index` and `#Unique` turn them into.

## Overview

A Loom model is a plain `struct` with an attribute. ``Table(_:formerly:strict:withoutRowID:checks:)`` makes it a table that can be read, inserted, updated, upserted and deleted; ``View(_:)`` makes it a read-only view. The macros read the struct's stored properties and generate everything else: a namespace of typed column expressions for queries, an insert type, a partial-update type, the SQL statements for reads and writes by key, positional row decoding, and the schema the migrator creates tables from. There is no hand-written SQL, no `Codable` conformance and no reflection.

The examples in this documentation use one small set of models:

```swift
import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID                       // primary key, UserFile.ID = EntityID<UserFile, UUID>
  var userID: User.ID              // foreign key to "user"."id"
  var fileID: File.ID              // foreign key to "file"."id"
  var size: Int
  var count: Int
  var total: Int { size * count }  // computed: not a column
  var file: File?                  // to-one relationship through fileID
  var attributes: [Attributes]     // to-many relationship through Attributes.userFileID
}

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}
```

`Loom` re-exports LoomCore, so `import Loom` is enough for the generated code. It does not re-export Foundation: a file whose models use `UUID`, `Date` or `Data` imports it.

For `UserFile` the migrator creates this table on a fresh install:

```sql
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
CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id")
CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id")
```

Everything in that text comes from the struct: the names, the storage classes, `NOT NULL` from the non-optional types, the primary key from `RawID` and `id` (<doc:Identifiers>), the foreign keys and their indexes from the typed ids. `total`, `file` and `attributes` are not in it: a computed property is ignored and a relationship is not a column (<doc:Relationships>).

### Which properties are columns

The macro walks the struct body once and decides from the syntax of each declaration:

| Declaration | Becomes |
| --- | --- |
| Stored `var` or `let` with a written type | A column |
| Stored `var` typed `X?` where a sibling column is typed `X.ID` or `X.ID?` | A to-one relationship |
| Stored `var` typed `[X]`, without `@Column` | A to-many relationship |
| Stored property typed `[X]`, with `@Column` | A column holding a JSON array |
| Stored property with `@Transient` | Neither; a Swift-only property |
| Computed property, `static`, `lazy`, method, initializer, nested type, `typealias` | Ignored |

A property is stored when it has no accessor block or only `willSet`/`didSet` observers; `var name: String { didSet { } }` is a column. A declaration with several bindings gives one column per binding, so `var x: Double, y: Double` is two columns.

Every column and every transient needs an explicit type annotation, because the macro reads types as text and cannot infer them. `var count = 0` is the error `'count' needs an explicit type annotation`. Property wrappers are not supported on columns.

Because a bare `[X]` is a relationship, an array column needs the attribute: `@Column var tags: [String]`. Without it the generated code asks `String` to be a table and does not compile. A dictionary needs no attribute.

### Naming

Without arguments, names are derived from the Swift names:

- The table name is the type's own name in snake_case, singular, never pluralised: `UserFile` is `user_file`, `HTMLSnippet` is `html_snippet`. For a nested model only the last component counts (`Outer.Inner` is `inner`).
- A column name is the property name in snake_case: `userID` is `user_id`, `htmlURL` is `html_url`, `URLString` is `url_string`, `size2x` stays `size2x`.

A word starts where a lower-case letter is followed by an upper-case one, and at the last letter of an upper-case run that is followed by a lower-case letter.

`@Table("audit_log")` and `@Column("other_name")` replace the derived name. Every name, derived or written, must be non-empty, free of NUL bytes and must not start with `sqlite_` or `_loom_` (`invalid SQL name`). All names are double-quoted in generated SQL, so SQL keywords such as `count`, `key` or `group` are fine.

A few names are refused because generated code or generated SQL gives them a meaning:

- A table cannot be named `excluded`, in any letter case, derived or written. Inside `ON CONFLICT … DO UPDATE` SQLite uses that name for the row the insert proposed, and an upsert into a table of that name would silently write nothing. A column or a view may have the name.
- A model cannot be named `ID`, `Live`, `Columns`, `Draft`, `Patch` or `OwningRecord`, and cannot declare a member with one of the first five names, or any member named `Loom` or `LoomCore`.
- A `static` member cannot be named like a generated static member: `schema`, `columns`, `tableName`, `columnNames`, `selectList`, `foreignKeys`, `hasRelationships`, `primaryKeyColumns`, `primaryKeyPredicate`, `primaryKeyIsRowID`, `rowID`, `versionColumn`, `upsertUpdatesOnConflict`, `read`, `loadRelationships`, or any name ending in `SQL` or `Binder`.
- A column that can be updated cannot be named `assignments`.

Each of these is reported as `'x' is reserved for generated members`. Instance properties are otherwise unrestricted: a column may be called `tableName`, `schema`, `index`, `result` or `row`, because generated code reaches stored members through `self.`.

### Column types

A column's type must conform to LoomCore's ``Bindable``. That covers:

| Swift type | Storage in a `STRICT` table |
| --- | --- |
| `Int`, `Int32`, `Int64`, `Bool` | `INTEGER` |
| `Double`, `Float`, `Date` (seconds since 1970) | `REAL` |
| `String`, ``TextDate`` | `TEXT` |
| `Data`, `UUID` (16 raw bytes) | `BLOB` |
| A `RawRepresentable` enum that declares ``Bindable`` | The raw value's storage |
| `[E]` and `[K: V]` of bindable, `Codable` elements | `TEXT` holding JSON |
| A type that declares ``JSONBindable`` | `TEXT` holding JSON |
| ``EntityID`` | The raw value's storage |
| `T?` of any of the above | The same, nullable |

Nullability is the spelling of the type: `T?` or `Optional<T>` is a nullable column, anything else is `NOT NULL`. The macro cannot see through a type alias. With `typealias MaybeDate = Date?`, a property `var deletedAt: MaybeDate` is declared `NOT NULL` although Swift lets it hold `nil`, and inserting `nil` fails with a not-null violation. Write the `?`.

A type that is not ``Bindable`` is reported by the compiler inside the macro expansion, as `type 'T' has no member 'column'`.

### Customising a column

``Column(_:formerly:as:primaryKey:autoincrement:unique:index:default:version:references:onDelete:onUpdate:insert:update:)`` is a marker that `@Table` and `@View` read; on its own it expands to nothing.

| Argument | Meaning | Default |
| --- | --- | --- |
| `_ name` | The SQL column name | snake_case of the property name |
| `formerly:` | Earlier names of the column. Schema validation reports a column that is missing under its current name and present under one of these as a pending rename. Nothing is renamed automatically | `[]` |
| `as:` | A ``ColumnRepresentation`` that stores the value in another SQL shape | none |
| `primaryKey:` | The column is, or is part of, the primary key (<doc:Identifiers>) | `false` |
| `autoincrement:` | `AUTOINCREMENT` on an integer rowid key | `false` |
| `unique:` | An inline `UNIQUE` constraint on the column | `false` |
| `index:` | `true` creates `idx_<table>_<column>`; `false` suppresses the index a foreign-key column would get | `nil`: only foreign keys are indexed |
| `default:` | The column default, `.value(constant)` or `.sql("expression")` | none |
| `version:` | The optimistic-locking counter of the table | `false` |
| `references:` | ``Reference/inferred``, ``Reference/none`` or ``Reference/table(_:column:)`` | `.inferred` |
| `onDelete:`, `onUpdate:` | The foreign key's ``ForeignKeyAction`` | `.restrict`, `.cascade` |
| `insert:` | `false` leaves the column out of every `INSERT` and out of `Draft` | `true` |
| `update:` | `false` leaves the column out of every `UPDATE` and out of `Patch` | `true` |

Two rules of the Swift language apply to every use:

- Labelled arguments appear in declaration order: `as:` before `default:`, `default:` before `insert:`. The compiler reports a wrong order (`argument 'as' must precede argument 'default'`).
- The macro reads arguments as source text and cannot evaluate expressions. Every argument is a literal: a string, a boolean, an array of string literals, a `.case` of the argument's enum, `Type.self`, or a key-path literal. Anything else is the error `macro arguments must be literals`.

A model that uses most of them:

```swift
enum Priority: Int, Bindable {
  case low, high
}

@Table("bookmark")
struct Bookmark {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var title: String
  @Column("html_body") var body: String?
  @Column(unique: true) var slug: String
  @Column(default: .value(Priority.low)) var priority: Priority
  @Column(default: .value(true)) var isPublic: Bool
  @Column(default: .value("import"), insert: false) var origin: String
  @Column var tags: [String] = []
  @Transient var isSelected: Bool = false

  #Index<Self>(\.title)
  #Unique<Bookmark>(\.ownerID, \.title, name: "uq_bookmark_owner_title")
}
```

```sql
CREATE TABLE "bookmark" (
  "id" INTEGER PRIMARY KEY,
  "owner_id" INTEGER NOT NULL,
  "title" TEXT NOT NULL,
  "html_body" TEXT,
  "slug" TEXT NOT NULL UNIQUE,
  "priority" INTEGER NOT NULL DEFAULT 0,
  "is_public" INTEGER NOT NULL DEFAULT TRUE,
  "origin" TEXT NOT NULL DEFAULT 'import',
  "tags" TEXT NOT NULL,
  FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
) STRICT
CREATE INDEX "idx_bookmark_title" ON "bookmark" ("title")
CREATE UNIQUE INDEX "uq_bookmark_owner_title" ON "bookmark" ("owner_id", "title")
```

`owner_id` gets no index of its own here, because the unique index already starts with it.

#### Insert and update flags

`insert: false` removes the column from `Draft` and from the column list of every `INSERT`, so the database fills it from its `DEFAULT`. Such a column must be optional or have a `default:`, a primary-key column cannot carry the flag, and at least one column of the table must stay insertable.

`update: false` removes the column from `Patch` and from the `SET` list of the generated `UPDATE`. Use it for values that are written once, such as a creation stamp or an author. A `let` property is not the same thing: without `update: false` a `let` column is still updatable through a patch, because a row is a value and an update produces a new one.

### Storage representations

`@Column(as:)` separates the Swift type of a property from the SQL shape of its column. The argument is a ``ColumnRepresentation``: a ``Bindable`` wrapper with an `init(_:)` taking the Swift value and a `value` property giving it back. Loom ships four:

| Representation | Swift type | Stored as |
| --- | --- | --- |
| ``TextDate`` | `Date` | `TEXT`, `YYYY-MM-DD HH:MM:SS.SSS` in UTC; reads what `CURRENT_TIMESTAMP` writes |
| ``JSON`` | any `Codable & Sendable` type | `TEXT` holding the value's JSON, keys sorted |
| ``UUIDText`` | `UUID` | `TEXT`, the 36-character form in upper case |
| ``EpochMilliseconds`` | `Date` | `INTEGER`, milliseconds since 1970-01-01 00:00:00 UTC |

A model that uses three of them, and two queries over it:

```swift
@Table("audit_log")
struct AuditEntry {
  typealias RawID = Int
  var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) var payload: [String: String]
  @Column(as: EpochMilliseconds.self) var seenAt: Date
  @Column(update: false) let actor: String
  @Column(version: true) var revision: Int
}

let cutoff = Date(timeIntervalSinceNow: -86_400)
let recent = try await db.from(AuditEntry.self)
  .where { $0.createdAt > TextDate(cutoff) }
  .fetch()                                             // [AuditEntry], createdAt is Date?
let stamps = try await db.from(AuditEntry.self)
  .select(\.createdAt)
  .fetch()                                             // [TextDate?]
```

```sql
CREATE TABLE "audit_log" (
  "id" INTEGER PRIMARY KEY,
  "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP),
  "payload" TEXT NOT NULL,
  "seen_at" INTEGER NOT NULL,
  "actor" TEXT NOT NULL,
  "revision" INTEGER NOT NULL DEFAULT 0
) STRICT
```

The model, its `Draft` and its `Patch` keep the Swift type (`Date`, `[String: String]`). The representation applies to an optional property as well: `createdAt` is stored as `TextDate?`.

**Queries see the stored shape.** The column expression of `createdAt` is a `ColumnExpression<TextDate?>`, so the predicate above compares with a `TextDate` and the projection returns `TextDate?` values. Only the decoding of a whole record converts back to `Date`.

What to know about each representation:

- ``JSON`` stores exactly the value's JSON (`{"k":"v"}`, `7`), not a wrapper object, so LoomCore's JSON functions work on the column. The record's `Equatable` conformance needs the wrapped type to be `Equatable`. A value that cannot be encoded throws `EncodingError` before the statement runs, and stored text that is not valid JSON for the type throws `DecodingError` when the row is read; both reach the caller unchanged.
- ``UUIDText`` reads text in either letter case and writes upper case. A predicate compares text byte for byte, so `$0.token == UUIDText(id)` does not match a row whose text another program wrote in lower case, although reading that row succeeds. Bring such a table to upper case in a migration before querying by the column. The type is `Hashable` and not `Comparable`: `==` and `!=` are available on the column, `<` and `>` are not. Text that is not a UUID string throws LoomCore's `typeMappingFailed`.
- ``EpochMilliseconds`` rounds to the nearest millisecond. A date loses what is finer than that on its way through the column, and the row an insert or update returns carries the rounded date. A date outside the range of `Int64` milliseconds is clamped. Equality and order are those of the stored integer.
- ``TextDate`` binds `YYYY-MM-DD HH:MM:SS.SSS`, and a predicate compares that text with the stored text. SQLite's `CURRENT_TIMESTAMP` stores `YYYY-MM-DD HH:MM:SS`, without a fraction; both forms read back as a `Date`.

A representation of your own is a small ``Bindable``:

```swift
/// Stores a `URL` as its absolute string.
struct URLText: ColumnRepresentation, Hashable {
  var value: URL
  init(_ value: URL) { self.value = value }

  static var defaultSQLStorageType: String { "TEXT" }

  @DatabaseActor
  static func bind(to stmt: borrowing StatementHandle, value: URLText, at index: Int32) throws {
    try String.bind(to: stmt, value: value.value.absoluteString, at: index)
  }

  @DatabaseActor
  static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> URLText {
    guard let url = URL(string: try String.column(of: stmt, at: index)) else {
      throw LoomError.core(.typeMappingFailed, message: "Column at index \(index) does not hold a URL.")
    }
    return URLText(url)
  }

  func asSQLLiteral() throws -> String { try value.absoluteString.asSQLLiteral() }
}

@Table
struct Link {
  typealias RawID = Int
  var id: ID
  @Column(as: URLText.self) var target: URL
}
```

### Defaults

There are two kinds of default, and they answer different questions.

**An initial value** on the property (`var count: Int = 0`) is a Swift-side default. It becomes the default argument of the matching parameter of the generated memberwise initializer and of `Draft.init`. It never reaches the database: no `DEFAULT` clause is rendered for it.

**`@Column(default:)`** is the database default. It renders a `DEFAULT` clause in the `CREATE TABLE` statement and also gives the `Draft` parameter a default:

| Form | `CREATE TABLE` | `Draft` parameter | `INSERT` |
| --- | --- | --- | --- |
| `default: .value(v)` | `DEFAULT <literal of v>` | `= v` | binds the draft's value |
| `default: .sql("expr")` | `DEFAULT (expr)` | optional, `= nil` | `COALESCE(?, expr)`: `nil` means "use the default" |

The payload of ``ColumnDefault/value(_:)`` is a literal (`0`, `-1`, `1.5`, `true`, `"new"`) or a reference to a constant written with its type: an enum case or a `static let` (`Priority.low`, `Limits.quota`). An implicit member (`.value(.low)`) does not compile, and a call, an interpolated string, an operator expression or `nil` is the error `'.value' takes a literal or a reference to a constant; use '.sql' for an expression`. A value that needs a call, such as a `Date` or `Data`, is declared as a `static let` and referenced.

The literal is the text of LoomCore's `asSQLLiteral()` for the value in its stored form:

| Property and default | `DEFAULT` text |
| --- | --- |
| `Int`, `.value(0)` | `0` |
| `Bool`, `.value(true)` | `TRUE` |
| `Double`, `.value(1)` | `1.0` |
| `String`, `.value("it's")` | `'it''s'` |
| A `String`-backed enum, `.value(Status.draft)` | `'draft'` |
| `Date`, a constant holding the epoch | `0.0` |
| The same constant with `as: TextDate.self` | `'1970-01-01 00:00:00.000'` |
| The same constant with `as: EpochMilliseconds.self` | `0` |
| `UUID`, a constant | `X'…'`, the 16 bytes as a blob literal |
| `[String]`, a constant holding `[]` | `'[]'` |

The value must be the same on every launch, because the text is part of the `CREATE TABLE` statement and schema validation compares it with what the database stores. A constant whose value changes between runs shows up as a schema mismatch. The literal is computed when the model's `schema` is first read.

The argument of ``ColumnDefault/sql(_:)`` is trusted SQL from your source, written as a string literal without interpolation. It is never bound as a value. With a `.sql` default the `Draft` parameter becomes optional even when the column is not:

```swift
@Table
struct Note {
  typealias RawID = Int
  var id: ID
  var text: String
  @Column(default: .value(0)) var stars: Int
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date
}

let note = try await db.insert(Note.Draft(text: "hello"))
// note.stars == 0; note.createdAt was filled by CURRENT_TIMESTAMP and read back from RETURNING
```

```sql
CREATE TABLE "note" (
  "id" INTEGER PRIMARY KEY,
  "text" TEXT NOT NULL,
  "stars" INTEGER NOT NULL DEFAULT 0,
  "created_at" TEXT NOT NULL DEFAULT (CURRENT_TIMESTAMP)
) STRICT

INSERT INTO "note" ("id", "text", "stars", "created_at") VALUES (?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))
RETURNING "note"."id", "note"."text", "note"."stars", "note"."created_at"
```

A property may have both defaults. `@Column(default: .value(0)) var count: Int = 5` gives the memberwise initializer the default `5`, and `Draft` and the database the default `0`.

One asymmetry between the two generated initializers is deliberate. The memberwise initializer gives an optional `var` without an initial value the default `nil`, as Swift's own memberwise initializer does. `Draft.init` does not: a draft describes a row to create, so an optional column the model gives no default is a required parameter. Write `var note: String? = nil` to default it in both.

### Version columns

`@Column(version: true)` on one `Int` column turns on optimistic locking for the table. The column is declared `INTEGER NOT NULL DEFAULT 0`, is absent from `Draft` and `Patch`, starts at `0` on insert, and is checked and incremented by every update of a whole row:

```sql
UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "seen_at" = ?, "revision" = "audit_log"."revision" + 1
WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ?
RETURNING …
```

An update whose row carries an outdated version matches no row and throws ``LoomORMError/staleEntity(entity:id:)``. <doc:WritingData> describes the write paths in full. A table has at most one version column, and it must be typed `Int` (`version column must be a single Int`).

### Transient properties

``Transient()`` keeps a stored property out of the table. It is not in `Columns`, `Draft`, `Patch`, the schema or any statement. Decoding does not pass it, so a fetched row always carries the property's default: a transient needs an initial value or an optional type (`@Transient property 'x' needs a default value`).

Transients take part in the synthesised `==`. Two rows that differ only in a transient are not equal.

### Table options

``Table(_:formerly:strict:withoutRowID:checks:)`` takes five arguments, all optional:

- `name`: the table name, replacing the derived one.
- `formerly:` earlier names of the table, as in `@Table("audit_log", formerly: ["audit"])`. Schema validation reports a table that is missing under its current name and exists under one of these as a pending rename. Nothing else reads them and no table is ever renamed automatically; the rename is a migration (<doc:SchemaAndMigrations>).
- `strict:` whether the table is `STRICT`. The default is `true`: SQLite then enforces the declared storage class of every column. With `false` the declared types are affinities only.
- `withoutRowID:` emits `WITHOUT ROWID`. The default is `false`. Such a table needs a primary key, SQLite never assigns its key, and its changes cannot be observed, because SQLite's update hook does not fire for it (<doc:ObservingChanges>).
- `checks:` `CHECK` constraint bodies, trusted SQL written as string literals, each rendered as `CHECK (<text>)` in order.

### Indexes

A single-column index or uniqueness constraint is an argument of `@Column`. Indexes over several columns, and named indexes, are declared in the struct body with ``Index(_:name:)`` and ``Unique(_:name:)``:

```swift
@Table(checks: [#"length("label") > 0"#])
struct Tag {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var label: String
  var createdAt: Date

  #Unique<Tag>(\.ownerID, \.label)
  #Index<Tag>(\.createdAt)
}
```

```sql
CREATE TABLE "tag" (
  "id" INTEGER PRIMARY KEY,
  "owner_id" INTEGER NOT NULL,
  "label" TEXT NOT NULL,
  "created_at" REAL NOT NULL,
  FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
  CHECK (length("label") > 0)
) STRICT
CREATE UNIQUE INDEX "uq_tag_owner_id_label" ON "tag" ("owner_id", "label")
CREATE INDEX "idx_tag_created_at" ON "tag" ("created_at")
```

- The generic argument is the enclosing type, by name or as `Self`. Each argument is a one-component key path to a column property; a relationship, a transient or a computed property is the error `'x' is not a column of 'Tag'`.
- Default names are `idx_<table>_<col1>_<col2>` and `uq_<table>_<col1>_<col2>`; `name:` replaces them.
- `#Unique` creates a unique index, not a table-level `UNIQUE (…)` constraint, so a migration can add or drop it without rebuilding the table. `@Column(unique: true)` is the column's inline `UNIQUE`.
- Indexes are created in source order of the struct body, a `@Column(index: true)` at the position of its property.
- Every foreign-key column gets an index `idx_<table>_<column>` unless `index: false` is written or another index already starts with the column: the primary key, a unique column, or a declared index. In `Tag`, `owner_id` has none because the unique index covers it. These derived indexes are created after the declared ones.
- Two declarations with the same columns and uniqueness, or the same name, are the error `duplicate index`.

Indexes are declarations in the body, not arguments of `@Table`, because an attribute on the type cannot refer to the type's own members.

What a model cannot declare is created elsewhere. A partial or expression index and a trigger are created in the migrator's seed and in a migration; a table-level `UNIQUE (…)` constraint and a composite foreign key exist only on tables that a migration builds (<doc:SchemaAndMigrations>).

### What the macros generate

For a `@Table` struct the expansion adds these members:

| Member | Purpose |
| --- | --- |
| `typealias ID`, or a nested `struct ID` for a composite key | The key type (<doc:Identifiers>) |
| `typealias Live` | `Live<Self>`, for a model with a key (<doc:LiveObjects>) |
| `init(…)` | The memberwise initializer |
| `struct Columns` | One `ColumnExpression` per column, the `$0` of query closures (<doc:QueryingData>) |
| `struct Draft` | The insert type (<doc:WritingData>) |
| `struct Patch` | The partial-update type: one ``Field`` per updatable column |

and these conformances, each in its own extension:

| Conformance | When | Adds |
| --- | --- | --- |
| ``Record`` | always | `tableName`, `columnNames`, `columns`, `selectList`, `read(from:startingAt:)`, and the relationship loader when the type has relationships |
| ``TableRecord`` | `@Table` | `schema`, `foreignKeys`, `insertSQL`, `insertIfAbsentSQL`, the insert binders |
| ``ViewRecord`` | `@View` | nothing; the struct's own `definition` is the requirement |
| ``Identified`` | a key is declared | `primaryKeyColumns`, `primaryKeyPredicate`, `primaryKeyIsRowID`, `selectByIDSQL`, `existsByIDSQL` |
| ``IdentifiedTableRecord`` | `@Table` with a key | `versionColumn`, `deleteByIDSQL`, `updateSQL`, `updateBinder`, `upsertSQL` |
| `Equatable` | unless the type states it itself | nothing; the compiler synthesises `==` |

#### The memberwise initializer

The generated `init` has one parameter per column, relationship and transient, in declaration order, labelled with the property name. A parameter has a default when the property has an initial value, when it is an optional `var`, or when it is a relationship (`nil` or `[]`):

```swift
let file = File(id: File.ID(), path: "/tmp/report.pdf")
let userFile = UserFile(id: UserFile.ID(), userID: 1, fileID: file.id, size: 10, count: 2)
// userFile.file == nil, userFile.attributes == []
```

Three consequences:

- An initial value is copied into default arguments, so it must be valid as one. For a `public` model that means literals and `public` declarations only.
- A `let` with an initial value is an error (`'kind' is a 'let' with an initial value; make it a 'var' or remove the value`), because no initializer could assign it. A constant that is not stored is a `static let` or a computed property.
- Row decoding and `Draft` depend on this initializer, so it is always generated. Declaring an initializer with the same labels and parameter types is an error; any other initializer is allowed and delegates with `self.init(…)`.

#### Columns, Draft and Patch

`Columns` holds one `ColumnExpression` per column, typed with the column's stored type, and nothing for relationships or transients. That is why `select(\.file)` and `where { $0.file … }` do not compile.

`Draft` holds every insertable column. The key's shape depends on the kind of key: optional and defaulting to `nil` for an integer key that SQLite assigns, defaulting to a fresh UUID for a `RawID = UUID` key, required otherwise (<doc:Identifiers>). `Draft(row)` copies an existing row.

`Patch` holds one ``Field`` per column that can be updated: not the key, not a version column, not an `update: false` column.

```swift
let draft = UserFile.Draft(userID: 1, fileID: File.ID(), size: 10, count: 2)   // id defaults to a fresh UUID
var patch = UserFile.Patch()
patch.size = .set(4096)                                                        // every other field stays .unset
```

#### Static SQL

The statements for reads and writes by key are string constants, rendered once at compile time and executed through LoomCore's statement cache. For `UserFile`:

| Constant | SQL |
| --- | --- |
| `selectList` | `"user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"` |
| `selectByIDSQL` | `SELECT <selectList> FROM "user_file" WHERE "user_file"."id" = ?` |
| `existsByIDSQL` | `SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?` |
| `insertSQL` | `INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING <selectList>` |
| `insertIfAbsentSQL` | The same with `ON CONFLICT DO NOTHING` before `RETURNING` |
| `updateSQL` | `UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING <selectList>` |
| `upsertSQL` | `INSERT … VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", … RETURNING <selectList>` |
| `deleteByIDSQL` | `DELETE FROM "user_file" WHERE "user_file"."id" = ? RETURNING 1` |

The rules behind these texts:

- Every value is bound; every identifier is double-quoted.
- Columns are listed explicitly, in declaration order. There is no `SELECT *`: a column added to the database but not to the model is not read, and a column missing from the database is an error when the statement is prepared, never misaligned data.
- Rows are decoded by position with ``Bindable``, in the order of `columnNames`. `RETURNING` lists the same columns, so a write returns a row decoded the same way.
- A column a statement reads is qualified with its table (`"user_file"."id"`); a column named as a target (the `INSERT` column list, the left side of `SET`, the conflict target) is bare. A qualified name can never be taken for a string literal, so a missing or renamed key column fails at prepare on any connection.
- `OR REPLACE` and `OR IGNORE` are never generated.

A table whose columns are all key columns has nothing to update. Its `Patch` has no fields, `update(row)` reads the stored row and writes nothing, and its upsert ends in `ON CONFLICT … DO NOTHING`.

#### Equatable, and nothing more

Every model is `Equatable`, because observation compares a refetched value with the previous one. The compiler synthesises `==` over all stored properties: columns, relationships and transients. Two fetches of the same row, one with relationships loaded and one without, are therefore not equal. A model that declares its own `==` keeps it.

The macros add no other conformance:

- `Hashable` is the author's choice. Write `struct UserFile: Hashable` and every stored property type must be `Hashable`. Loom itself never hashes a record; it keys on ids.
- `Identifiable` is never written by the macro. ``Identified`` refines it, so every model with a key is `Identifiable`, and a model may also state the conformance itself.
- `Sendable` is implicit: every ``Bindable`` is `Sendable`, and so are records.
- `Codable` is never added. A model may declare it; ``EntityID`` codes as its bare raw value.

#### Access control and nesting

The access level of the struct (`public`, `package`, internal) is copied to every generated member. `private` and `fileprivate` structs at file scope work; their generated members carry no modifier.

A model may be nested in another type, with three limits:

- Not in a generic type, and not in a function body. The compiler refuses the second before the macro runs (`local type cannot have attached extension macro`); test fixtures are declared at file scope or nested in a type.
- A nested model is `fileprivate` at the narrowest, not `private`.
- Inside a nested model, a type declared in the enclosing type is written with its full name (`var tagID: Outer.Tag.ID`, `var children: [Outer.Inner]`), because the generated extensions are written at file scope. `ID` and `Self` need no prefix.

### Views

``View(_:)`` takes the view's name, which is required, and the struct declares the view's `SELECT` as `static let definition`:

```swift
@View("v_file_usage")
struct FileUsage {
  var id: File.ID          // one row per file: the view groups by it
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
}

let heavy = try await db.from(FileUsage.self).where { $0.totalSize > 1_000_000 }.fetch()
```

The migrator creates the view from the definition (`CREATE VIEW "v_file_usage" AS SELECT …`), and the struct reads it like a table.

A ``ViewDefinition`` has two forms:

- ``ViewDefinition/sql(_:)`` is the text of one `SELECT` statement, trusted SQL from your source. A terminating `;` and trailing whitespace are ignored; anything after the `;` other than whitespace and comments is refused.
- ``ViewDefinition/query(_:)`` takes an unbound query, built with `all()` in place of `db.from`. Its statement must bind no value: a predicate that compares columns with each other is fine, a predicate with a Swift value, `limit` or `offset` is not, because a view cannot hold parameters. The migrator refuses such a definition with ``LoomORMError/unsupported(_:)``.

```swift
@View("v_file_paths")
struct FilePath {
  var id: UserFile.ID
  var path: String
  var size: Int
  static let definition: ViewDefinition = .query(
    UserFile.all()
      .join(File.self) { $0.fileID == $1.id }
      .select { ($0.id, $1.path, $0.size) })
}
```

The view's columns must come out of the `SELECT` under the names the struct expects, which are the snake_case names of the properties or their `@Column("…")` names. The struct reads them by position, in declaration order, through an explicit column list; schema validation compares the names in DEBUG builds.

Views differ from tables in four ways:

- **Read-only.** A view gets `Columns`, the memberwise initializer and the ``Record`` and ``ViewRecord`` conformances. It has no `Draft`, no `Patch`, no schema and no write statements, and every write call rejects it at compile time.
- **No relationships.** A property that a table would treat as a relationship is the error `relation.onView` on a view. A view may have a column typed `File.ID`; fetch the `File` yourself.
- **Keys are declared, not enforced.** A view that declares a key, in any of the forms a table can, is ``Identified`` and can be used with ``Database/find(_:id:)``, observation by id and live objects. SQLite does not enforce the key; it is your promise that the `SELECT` yields at most one row per key value (<doc:Identifiers>).
- **Table-only arguments are ignored.** `autoincrement`, `unique`, `index`, `default`, `version`, `references`, `onDelete`, `onUpdate`, `insert` and `update` on a view column produce the warning `argument ignored on a view column`. `#Index` and `#Unique` in a view are the error `views have no indexes`.

`@View("…")` in a file that also imports SwiftUI resolves to Loom's macro; SwiftUI's `View` is a protocol and does not take part in attribute lookup.

### Diagnostics

The macros report unsupported shapes at compile time instead of ignoring them. The ones a model author meets most often:

| Message | Cause and fix |
| --- | --- |
| `@Table can only be applied to a struct` | Models are structs. For reference semantics see <doc:LiveObjects> |
| `'x' needs an explicit type annotation` | Write the type: `var count: Int = 0` |
| `property wrappers are not supported on columns; use @Column(as:)` | Convert the wrapper to a ``ColumnRepresentation`` |
| `@Transient property 'x' needs a default value` | Give it an initial value or make it optional |
| `'x' is a 'let' with an initial value; make it a 'var' or remove the value` | See the memberwise initializer above |
| `declare 'typealias RawID' inside the struct` | `var id: ID` needs `typealias RawID` in the struct body, not in an extension |
| `'x' is reserved for generated members` | Rename the member; see Naming above |
| `'init(id:name:)' is generated by @Table; remove this initializer or give it other parameters` | The struct declares the memberwise initializer itself |
| `'X' declares no columns` | A model needs one column or more |
| `'#if' inside a model is not supported; put the condition around the whole type` | Conditional compilation among the members |
| `macro arguments must be literals` | An attribute argument is a variable or an expression |
| `column 'x' is excluded from inserts but has no default; make it optional or add default:` | `insert: false` on a required column |
| `a table cannot be named 'excluded'; …` | Rename the type or pass another name to `@Table` |
| `@View requires 'static let definition: ViewDefinition'` | Add the definition |

Diagnostics about keys are listed in <doc:Identifiers> and those about relationships in <doc:Relationships>.

Some mistakes are outside what a macro can see, because it reads one declaration as text. The compiler reports them, usually inside the expansion:

- A column type that is not ``Bindable``: `type 'T' has no member 'column'`.
- A foreign key to something that is not a table: `cannot convert value of type 'X.Type' to expected argument type 'any TableRecord.Type'`. Add `references: .none`.
- A type named `Loom` or `LoomCore` anywhere in the module hides the library of that name, and every expansion in the module fails.
- A type nested in a model and named like a standard type the expansion uses, such as `String` or `Bool`, hides that type inside the generated code. Rename it or declare it outside the model.
- A `Draft` built without a required column, or with arguments in another order than the properties, is an ordinary missing-argument error.

What neither the macro nor the compiler can check, the DEBUG schema validation does when the database is opened: that the tables in the database match the models (<doc:SchemaAndMigrations>).

## Topics

### Macros

- ``Table(_:formerly:strict:withoutRowID:checks:)``
- ``View(_:)``
- ``Column(_:formerly:as:primaryKey:autoincrement:unique:index:default:version:references:onDelete:onUpdate:insert:update:)``
- ``Transient()``
- ``Index(_:name:)``
- ``Unique(_:name:)``

### Column arguments

- ``ColumnDefault``
- ``Reference``
- ``ForeignKeyAction``

### Representations

- ``ColumnRepresentation``
- ``JSON``
- ``UUIDText``
- ``EpochMilliseconds``

### Protocols

- ``Record``
- ``TableRecord``
- ``ViewRecord``
- ``RowDecodable``
- ``ColumnNamespace``

### Views

- ``ViewDefinition``
