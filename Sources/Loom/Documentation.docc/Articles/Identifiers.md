# Identifiers

Address rows by typed primary keys: `EntityID`, integer keys assigned by SQLite, explicit and composite keys, and the foreign keys Loom infers from them.

## Overview

A model declares its primary key in the struct, and the key's type is the model's `ID`. The recommended form is two lines:

```swift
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
```

`typealias RawID` names the stored type of the key, and `var id: ID` is the key column. From the pair the macro generates `typealias ID = EntityID<User, Int>`. ``EntityID`` is a wrapper around the raw value that is tagged with the model it belongs to, so `User.ID` and `File.ID` are different types and cannot be confused, in Swift or in a query:

```swift
let user = try await db.insert(User.Draft(name: "Ada"))
let file = try await db.insert(File.Draft(path: "/tmp/report.pdf"))

let files = try await db.from(UserFile.self).where { $0.userID == user.id }.fetch()
// .where { $0.userID == file.id } does not compile: File.ID is not User.ID
```

The wrapper costs nothing in the database. A typed id is stored exactly as its raw value: `User.ID` is an `INTEGER`, `File.ID` a 16-byte `BLOB`, an id over `String` is `TEXT`.

A model with a key conforms to ``Identified``, and through it to `Identifiable`, which is what ``Database/find(_:id:)``, updates and deletes by key, observation by id and live objects require.

### Constructing and comparing identifiers

```swift
let a = User.ID(rawValue: 7)          // from a raw value; never fails
let b: User.ID = 7                    // integer literal, for ids whose raw value is Int
let c = File.ID()                     // a fresh random UUID
let d = File.ID(UUID())               // from an existing UUID

print(a)                              // User#7
print(a == b, a < 42)                 // true true
let lookup: [User.ID: String] = [a: "Ada"]
```

- `init(rawValue:)` and the unlabelled `init(_:)` wrap a raw value. An id whose raw value is `Int` can also be written as an integer literal, which is convenient in tests and fixtures. Other integer keys cannot: for an `Int64` or `Int32` key write `ID(rawValue: 7)`. The unlabelled `ID(7)` does not compile there, because Swift reads a literal in that position as a literal of the id type.
- `init()` exists for `UUID` keys and creates a fresh identifier.
- `rawValue` gives the wrapped value back.
- ``EntityID`` is `Hashable` and `Sendable`, so it works as a dictionary key, in a `Set` and across actors. It is `Comparable` when the raw value is, and orders by raw value.
- `description` is the model's type name, `#`, and the raw value: `User#7`, `File#E621E1F8-C36C-495A-93FC-0C247A3E6E5F`. This is the text ``LoomORMError/notFound(entity:id:)`` and ``LoomORMError/staleEntity(entity:id:)`` carry.
- An id codes as its bare raw value. `JSONEncoder` writes `7` for a `User.ID` and `"E621E1F8-…"` for a `File.ID`, never `{"rawValue": 7}`, so a `Codable` type or a ``JSON`` column that holds ids stores plain values. A dictionary keyed by an id over `Int` or `String` encodes as a JSON object (`{"7":"Ada"}`); one keyed by a `UUID` id encodes as `[UUID: T]` does, as a flat array of alternating keys and values.

In a query closure a key column is a `ColumnExpression` of the id type, and LoomCore's comparison operators require both sides to have the same value type:

```swift
@Table
struct Document {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID?
  var title: String
}

let userID: User.ID = 1
let maybeOwner: User.ID? = nil

let mine = try await db.from(UserFile.self).where { $0.userID == userID }.fetch()
let some = try await db.from(UserFile.self).where { $0.userID.in(array: [userID, 2, 3]) }.fetch()
let owned = try await db.from(Document.self).where { $0.ownerID != nil }.fetch()      // IS NOT NULL
let exact = try await db.from(Document.self).where { $0.ownerID.is(maybeOwner) }.fetch()
```

The predicate of the first query renders as `("user_file"."user_id" = ?)` and binds the raw integer. On an optional key column, `== nil` renders `IS NULL`. Comparing with an optional *variable* through `==` keeps SQL's `=` semantics and matches nothing when the variable is `nil`; `is(_:)` is the null-safe form. <doc:QueryingData> covers the operators.

There is no accessor for the raw value of a column. Comparing ids of different models is a deliberate hurdle: convert the value in Swift first, `User.ID(rawValue: other.id.rawValue)`, which only compiles when the raw types match.

### Ways to declare a key

| Declaration | `ID` | Key assigned by | `Draft` key |
| --- | --- | --- | --- |
| `typealias RawID = Int` (or `Int32`, `Int64`) with `var id: ID` | `EntityID<Self, Int>` | SQLite, when the draft's id is `nil` | `id: ID? = nil` |
| `typealias RawID = UUID` with `var id: ID` | `EntityID<Self, UUID>` | the draft, which defaults to a fresh UUID | `id: ID = ID(UUID())` |
| `typealias RawID = String` (or another type) with `var id: ID` | `EntityID<Self, String>` | the caller | `id: ID`, required |
| `var id: Int` (or `Int32`, `Int64`), no `RawID` | `Int` | SQLite, when the draft's id is `nil` | `id: Int? = nil` |
| `var id: T` for any other `T`, no `RawID` | `T` | the caller | `id: T`, required |
| One `@Column(primaryKey: true)` on a property not named `id` | the property's type | as for `var id: T` | the property, as above |
| Two or more `@Column(primaryKey: true)` | a generated `struct ID` | the caller | every key column, required |
| No key | none | n/a | no key field |

The raw type of a `RawID` key must be ``Bindable`` and `Hashable`. A key declared without `RawID` must be an ``EntityIdentifier``: `Int`, `Int32`, `Int64`, `String`, `UUID`, another model's ``EntityID``, or a type of your own that is ``Bindable`` and `Hashable` and declares the conformance.

The `RawID` form is the one to prefer. A bare `var id: Int` works and is convenient when adopting an existing schema, but the `Int` id of one model can then be passed where another model's is expected.

Rules that apply to the `RawID` form:

- `typealias RawID` is written in the struct body. In an extension the macro cannot see it.
- The key property is named `id` and typed `ID`, `Self.ID` or `<Model>.ID`. Its column is named `id` unless `@Column("…")` renames it.
- `@Column(primaryKey: true)` is not needed on `id`, and is an error on any other property.

### Integer keys and the rowid

A single key that the macro can see is an integer becomes `INTEGER PRIMARY KEY`, which SQLite treats as an alias of the table's rowid:

```sql
CREATE TABLE "user" (
  "id" INTEGER PRIMARY KEY,
  "name" TEXT NOT NULL
) STRICT
```

The draft's `id` is optional and defaults to `nil`. Inserting `nil` binds `NULL`, SQLite assigns the next rowid, and the generated `INSERT … RETURNING` returns the row with the key filled in. A draft with an id, or an existing row passed to `insert`, binds that value:

```swift
let ada = try await db.insert(User.Draft(name: "Ada"))            // ada.id == 1 in an empty table
let bob = try await db.insert(User.Draft(id: 10, name: "Bob"))    // bob.id == 10
let cy = try await db.insert(User.Draft(name: "Cy"))              // cy.id == 11
```

The key comes from `RETURNING`, never from `last_insert_rowid`, so it belongs to this statement even when other tasks insert at the same time.

For such a model ``Identified/primaryKeyIsRowID`` is `true`. Observation by id and live objects use it to tell which row a change touched, where the other key forms can only tell which table (<doc:ObservingChanges>, <doc:LiveObjects>).

**What "the macro can see" means.** A macro reads the declaration as text. It recognises an integer key in exactly two spellings: `typealias RawID` written `Int`, `Int32` or `Int64`, and a key property whose own type is written `Int`, `Int32` or `Int64`. A key typed with another model's id (`var id: User.ID`), through a type alias (`typealias Serial = Int`), or with a type of your own is treated like any explicit key: the draft's key is required, Loom binds it on every insert, and `primaryKeyIsRowID` is `false`. The table itself is unaffected: its column is still `INTEGER PRIMARY KEY` when the stored type is an integer.

More rules for integer keys:

- **`AUTOINCREMENT`** is opt-in: `@Column(autoincrement: true) var id: ID` renders `"id" INTEGER PRIMARY KEY AUTOINCREMENT`. Without it SQLite may reuse the rowid of a deleted row; with it every insert also writes to `sqlite_sequence`. Use it when ids are stored outside the database and must never be reused. On anything but an integer rowid key the argument is the error `AUTOINCREMENT requires an Int primary key`.
- **`Int32` keys** are allowed for existing schemas. SQLite's rowids are 64-bit, and a rowid outside the `Int32` range fails to decode with LoomCore's `typeMappingFailed`. Prefer `Int`.
- **`WITHOUT ROWID` tables** have no rowid to alias. With `@Table(withoutRowID: true)` every key is explicit: the draft's id is required, SQLite assigns nothing, and `primaryKeyIsRowID` is `false`. A `WITHOUT ROWID` table without a key is an error.

### UUID keys and other explicit keys

Any key that is not a visible integer is explicit: the draft carries it and Loom binds it.

```sql
CREATE TABLE "file" (
  "id" BLOB NOT NULL,
  "path" TEXT NOT NULL,
  PRIMARY KEY ("id")
) STRICT
```

One explicit key has a default. With `typealias RawID = UUID` (or `Foundation.UUID`), the draft's id defaults to a fresh UUID, so `File.Draft(path:)` is a complete draft and the returned row carries the generated id. Pass `id:` to choose it yourself:

```swift
let generated = try await db.insert(File.Draft(path: "/a"))
let chosen = try await db.insert(File.Draft(id: File.ID(), path: "/b"))
```

A UUID key spelled any other way has no default and is a required draft parameter: `RawID` given through a type alias, a bare `var id: UUID`, and `@Column(primaryKey: true) var token: UUID`. A `String` key is always required.

A table such as this one keeps settings under a natural key:

```swift
@Table
struct Setting {
  var id: String
  var value: String
}

let theme = try await db.insert(Setting.Draft(id: "theme", value: "dark"))
let stored = try await db.find(Setting.self, id: "theme")
```

A natural key is user data. It appears in the text of ``LoomORMError/notFound(entity:id:)`` and ``LoomORMError/staleEntity(entity:id:)``, which name the row they could not find; no other column value appears in an error Loom composes.

### A key that is not named id

`@Column(primaryKey: true)` on a single property makes that property the key. The macro adds a computed `id` that returns it, so the model is still `Identifiable`:

```swift
@Table
struct Coupon {
  @Column(primaryKey: true) var code: String
  var discount: Int
}

let coupon = try await db.insert(Coupon.Draft(code: "SPRING", discount: 10))
let same = try await db.find(Coupon.self, id: coupon.id)      // coupon.id == coupon.code
```

Here `Coupon.ID` is `String`. A model that uses this form cannot also declare a property named `id` (`'id' is reserved for the primary key`).

### Composite keys

Two or more `@Column(primaryKey: true)` properties form a composite key, in declaration order:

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

let key = Membership.ID(userID: 1, groupID: 2)
let membership = try await db.find(Membership.self, id: key)
let removed = try await db.delete(Membership.self, id: key)
```

The macro generates a nested `struct ID` with one property per key column and a memberwise initializer labelled with the property names, and a computed `var id: ID` on the model. `Membership.ID` is `Hashable` and `Sendable`. It is not ``Bindable``, because it occupies two columns, and not `Codable` unless you declare it (`extension Membership.ID: Codable {}`).

```sql
CREATE TABLE "membership" (
  "user_id" INTEGER NOT NULL,
  "group_id" INTEGER NOT NULL,
  "role" TEXT NOT NULL,
  PRIMARY KEY ("user_id", "group_id"),
  FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
  FOREIGN KEY ("group_id") REFERENCES "group" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
) STRICT
CREATE INDEX "idx_membership_group_id" ON "membership" ("group_id")

-- find(Membership.self, id:)
SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership"
WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?
```

What follows from a composite key:

- The order of the `@Column(primaryKey: true)` properties is the order of the `ID`'s properties, of binding and reading, and of `PRIMARY KEY (…)`.
- `id` is computed and is not a column. Queries address the key columns one by one (`$0.userID`); there is no `$0.id`.
- Every key column is a required draft parameter. Nothing is assigned by SQLite.
- Key columns are never in `Patch` and never in the `SET` list of an update. Changing a key is a delete and an insert.
- A key column typed with another model's id is a foreign key as well, as both columns are here. Only `group_id` gets a derived index: the primary key's own index starts with `user_id` and already serves lookups by it.
- A link table whose columns are all key columns has nothing to update. Its `Patch` has no fields, `update(row)` reads the stored row and writes nothing, and `upsert` inserts or leaves the existing row alone.

### Tables without a key

A struct with no key declaration is a ``TableRecord`` that is not ``Identified``. It can be inserted and queried; `find`, `update(row)`, `delete(_:id:)`, observation by id and live objects are unavailable at compile time. Such a model is not `Identifiable`, so a SwiftUI list of its rows needs an explicit `id:` key path, and it cannot declare a to-many relationship.

```swift
@Table
struct LogLine {
  var message: String
  var at: Double
}

let line = try await db.insert(LogLine.Draft(message: "started", at: 0))
let lines = try await db.from(LogLine.self).order(\.at).fetch()
```

### What is bound and what comes from RETURNING

Every generated insert, update and upsert ends in `RETURNING` with the model's full column list, and the row a write returns is decoded from it. So the returned value shows what the database stored, including everything the database filled in:

| Value | Bound by Loom | Read back from `RETURNING` |
| --- | --- | --- |
| Integer rowid key, draft id `nil` | `NULL` | the rowid SQLite assigned |
| Integer rowid key, draft id given | the id | the same id |
| `RawID = UUID` key | the draft's id, by default a fresh UUID made in Swift | the same id |
| Any other key | the draft's id | the same id |
| Column with `default: .sql(…)`, draft value `nil` | `NULL`, inside `COALESCE(?, …)` | the value of the SQL expression |
| Column with `insert: false` | nothing; the column is not in the statement | the column's `DEFAULT` |
| Version column | nothing; the insert writes the literal `0` | `0`, and the new version after an update |

A fresh UUID is generated in Swift, when the draft is created, not by SQLite. The row is returned as the statement wrote it, before any `AFTER` trigger runs. <doc:WritingData> describes the write paths.

### Reading by id

```swift
let id: UserFile.ID = UserFile.ID()

let found = try await db.find(UserFile.self, id: id)             // UserFile?
let required = try await db.require(UserFile.self, id: id)       // throws .notFound when absent
let present = try await db.exists(UserFile.self, id: id)         // Bool
let several = try await db.find(UserFile.self, ids: [id, UserFile.ID()])
```

- ``Database/find(_:id:)`` executes the model's `selectByIDSQL` and loads relationships (<doc:Relationships>).
- ``Database/require(_:id:)`` is `find` that throws ``LoomORMError/notFound(entity:id:)`` instead of returning `nil`. The error's text is `user with id User#999 was not found.`: the table name and the id's description.
- ``Database/exists(_:id:)`` is one statement, `SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?`, and decodes nothing.
- ``Database/find(_:ids:)`` fetches a batch.

`find(_:ids:)` and ``Database/delete(_:ids:)`` follow the same rules:

- Results of `find` are in the order of the ids given, at the first occurrence of each. Duplicate ids yield one row, and ids without a row are left out. `delete` returns the number of rows deleted.
- An empty collection returns `[]` or `0` without touching the database.
- Ids are bound in `IN` lists of at most 500. More ids run as several statements inside one transaction, so `find` reads one snapshot and a failing `delete` chunk undoes the earlier ones.
- Each list is padded to the next of the sizes 1, 2, 4, 8, 16, 32, 64, 128, 256 and 500 by repeating its last id. A table therefore has at most ten statement texts of this kind in the statement cache, not one per count.
- The collection crosses to the database's actor and must be `Sendable`. Arrays, sets, slices and a dictionary's `keys` of ids all are.

A single-column key renders a plain `IN` list; a composite key renders a row value compared with a `VALUES` list:

```sql
-- find(User.self, ids:) with three ids: padded to four
SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (?, ?, ?, ?)

-- find(Membership.self, ids:) with two ids
SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership"
WHERE ("membership"."user_id", "membership"."group_id") IN (VALUES (?, ?), (?, ?))

-- delete(Membership.self, ids:) with three ids: padded to four
DELETE FROM "membership"
WHERE ("membership"."user_id", "membership"."group_id") IN (VALUES (?, ?), (?, ?), (?, ?), (?, ?)) RETURNING 1
```

In every statement by key the key columns are qualified with the table name. A key column that is missing from the database, or renamed, is then an error when the statement is prepared, on any connection.

### Foreign keys from typed ids

A column whose written type is another model's id, `X.ID` or `X.ID?`, is a foreign key to `X`. Nothing else has to be declared:

```swift
@Table
struct Attachment {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID          // FOREIGN KEY ("file_id") REFERENCES "file" ("id"), NOT NULL
  var ownerID: User.ID?        // FOREIGN KEY ("owner_id") REFERENCES "user" ("id"), nullable
}
```

- The target's table name and key column are read from the target type when the `CREATE TABLE` statement is rendered, so `@Table("accounts") struct User` is referenced as `"accounts"`.
- The actions default to `ON DELETE RESTRICT ON UPDATE CASCADE`. `@Column(onDelete:)` and `@Column(onUpdate:)` take a ``ForeignKeyAction``: `.noAction`, `.restrict`, `.setNull`, `.setDefault` or `.cascade`.
- Every foreign-key column gets an index `idx_<table>_<column>`, unless `@Column(index: false)` is written or another index already starts with the column (the primary key, a unique column, a declared index).
- Loom opens databases with `foreign_keys` on, so the constraints are enforced. Deleting a `User` that is still referenced by a `RESTRICT` key throws ``LoomORMError/foreignKeyViolation(message:)``, and so does inserting a row whose key references no row (<doc:ErrorHandling>).
- The inferred foreign keys are also what relationship loading uses: a sibling property `var file: File?` is loaded through `fileID`, and `File` may declare `var attachments: [Attachment]` (<doc:Relationships>). They are listed in the model's static `foreignKeys`, as ``ForeignKeyDescriptor`` values.

`@Column(references:)` overrides the inference:

```swift
@Table
struct ImportedRow {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var fileID: File.ID
  @Column(references: .table("legacy_user", column: "pk")) var legacyID: Int?
  @Column(index: false, onDelete: .setNull, onUpdate: .noAction) var ownerID: User.ID?
}
```

```sql
CREATE TABLE "imported_row" (
  "id" INTEGER PRIMARY KEY,
  "file_id" BLOB NOT NULL,
  "legacy_id" INTEGER,
  "owner_id" INTEGER,
  FOREIGN KEY ("legacy_id") REFERENCES "legacy_user" ("pk") ON DELETE RESTRICT ON UPDATE CASCADE,
  FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE SET NULL ON UPDATE NO ACTION
) STRICT
CREATE INDEX "idx_imported_row_legacy_id" ON "imported_row" ("legacy_id")
```

- ``Reference/none`` makes the column a plain value of type `File.ID`: no constraint, no index, no descriptor. Use it for soft references, for ids of rows in another database, and for ids of views. A sibling `var file: File?` is still loaded through it; the column cannot serve as the inverse of a to-many relationship.
- ``Reference/table(_:column:)`` references a table that is not a Loom model, or a column that is not a key. It adds the constraint and its index and never takes part in relationships. The property's type need not be an id.

Limits of the inference:

- **The target must be a table.** A column typed with the id of a view that has its own ``EntityID`` key, or of a hand-written record, does not compile (`cannot convert value of type 'X.Type' to expected argument type 'any TableRecord.Type'`). Add `references: .none`.
- **No composite targets.** A column cannot be typed with a composite `ID`, which is not ``Bindable``; the compiler reports `type 'Membership.ID' has no member 'column'`. Store the parts as separate columns (`userID: User.ID`, `groupID: Group.ID`); each is a foreign key to its own table. A constraint over the pair is written in a migration (<doc:SchemaAndMigrations>).
- **Spelling matters.** The macro matches the written type. An alias for `User.ID` is not recognised as a foreign key.

### Self-references

The key property of a table is never a foreign key, however its type is spelled. Any *other* column typed with the table's own id is a foreign key to the same table:

```swift
@Table
struct Node {
  typealias RawID = Int
  var id: ID
  var parentID: ID?          // also accepted: Self.ID?, Node.ID?
  var name: String
  var children: [Node]       // loaded through parentID
}

let root = try await db.insert(Node.Draft(parentID: nil, name: "root"))
let leaf = try await db.insert(Node.Draft(parentID: root.id, name: "leaf"))
```

```sql
CREATE TABLE "node" (
  "id" INTEGER PRIMARY KEY,
  "parent_id" INTEGER,
  "name" TEXT NOT NULL,
  FOREIGN KEY ("parent_id") REFERENCES "node" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
) STRICT
CREATE INDEX "idx_node_parent_id" ON "node" ("parent_id")
```

A struct cannot store a value of its own type, so `var parent: Node?` is refused. Keep the id column and fetch the parent with `db.find(Node.self, id:)` (<doc:Relationships>).

### Sharing another table's key

A key may be typed with another model's id. The column is then the primary key and a foreign key at once, which models a one-to-one extension of the other table:

```swift
@Table
struct FileNote {
  var id: File.ID            // primary key, and foreign key to "file"."id"
  var text: String
}

let file = try await db.insert(File.Draft(path: "/tmp/report.pdf"))
let note = try await db.insert(FileNote.Draft(id: file.id, text: "draft"))
let edited = try await db.update(FileNote.self, id: note.id) { $0.text = .set("final") }
```

Two things follow:

- `FileNote.ID` *is* `File.ID`. A call that infers the model from the id's type addresses `File`, so every call by key on such a table names the model: `db.find(FileNote.self, id:)`, `db.update(FileNote.self, id:) { … }`, `db.delete(FileNote.self, id:)`.
- The key is explicit even when the other model's key is an integer: the draft's id is required and `primaryKeyIsRowID` is `false`.

### Keys on views

A ``View(_:)`` struct may declare a key in any of the forms above and becomes ``Identified``:

```swift
@View("v_file_usage")
struct FileUsage {
  var id: File.ID          // one row per file: the view groups by it
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
}

let usage = try await db.find(FileUsage.self, id: File.ID())
```

```sql
SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" = ?
```

`find`, `require`, `exists`, `find(_:ids:)`, observation by id and live objects then work for the view. The differences from a table's key:

- **The key is a promise.** SQLite cannot enforce uniqueness of a view's columns. You guarantee that the `SELECT` yields at most one row per key value, for example with a `GROUP BY` on the key. If a lookup by id finds several rows, `find` returns the first one SQLite produced and, in DEBUG builds, logs a warning once per view type that names the view and its key columns, never the key value. `find(_:ids:)` keeps the first row per key.
- **Never a rowid.** `primaryKeyIsRowID` is `false` whatever the key's type. Observation and live objects of a view react to any change of the tables the view reads.
- **Never written through, never a foreign-key target.** A view has no `Draft` and no write statements. When the view's key reuses a table's id type, as `FileUsage` does, other tables' `File.ID` columns reference `File`, and the same value addresses the view's row.
- **A `NULL` key fails decoding** with LoomCore's `nullValue`, like any non-optional column. A view over an outer join must not take its key from the optional side.

### Identifiable and SwiftUI

``Identified`` refines `Identifiable`, so every model with a key can be used in `ForEach` and `List` without an `id:` argument. The macro never writes the `Identifiable` conformance itself, which keeps a model free to state it as well, in its inheritance clause or in an extension.

For a single stored key, `id` is the stored property. For a composite key and for a key property that is not named `id`, `id` is the generated computed property.

### Ids inside JSON

Inside a ``JSON`` column or any `Codable` payload an id is a bare value: `{"owner": 42}`, `{"file": "E621E1F8-…"}`. When querying such a payload with LoomCore's JSON functions, mind the stored shape. An `Int` id binds as an integer and compares with a JSON number as expected. A `UUID` id binds as a 16-byte blob while the JSON holds its text form, so the two never match; extract the node as a `String` and compare with `id.rawValue.uuidString`.

### Errors and diagnostics

At run time:

| Situation | Error |
| --- | --- |
| `require` finds no row | ``LoomORMError/notFound(entity:id:)`` with the table name and the id's description |
| Inserting a key that exists | ``LoomORMError/uniqueViolation(table:columns:)``, for example `user(id)` |
| A foreign-key constraint fails, including a `RESTRICT` on delete | ``LoomORMError/foreignKeyViolation(message:)`` |
| A rowid outside `Int32` read into an `Int32` key | LoomCore's `typeMappingFailed` |
| A `NULL` read into a non-optional id | LoomCore's `nullValue` |

At compile time, from the macros:

| Message | Cause |
| --- | --- |
| `declare 'typealias RawID' inside the struct` | `var id: ID` without `RawID` in the struct body |
| `'RawID' declares the key type, but 'X' has no stored 'id'; add 'var id: ID'` | `RawID` without the key property |
| `'id' must be typed 'ID' when 'RawID' is declared` | `var id: Int` or `var id: ID?` next to `RawID` |
| `'RawID' already declares the primary key` | `@Column(primaryKey: true)` on another property next to `RawID` |
| `'id' is reserved for the primary key` | A stored `id` next to a differently named `@Column(primaryKey: true)` |
| `AUTOINCREMENT requires an Int primary key` | `autoincrement: true` on a key the macro cannot see as an integer |
| `a WITHOUT ROWID table needs a primary key; …` | `@Table(withoutRowID: true)` without a key |
| `primary-key column 'x' cannot be 'insert: false'` | `insert: false` on a key column |

## Topics

### Identifier types

- ``EntityID``
- ``EntityIdentifier``
- ``Identified``

### Reading by id

- ``Database/find(_:id:)``
- ``Database/require(_:id:)``
- ``Database/exists(_:id:)``
- ``Database/find(_:ids:)``
- ``Database/delete(_:ids:)``

### Foreign keys

- ``ForeignKeyDescriptor``
- ``Reference``
- ``ForeignKeyAction``
