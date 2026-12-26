# Writing Data

Insert, update, upsert and delete rows with generated statements that return the row they wrote.

## Overview

Every `@Table` model gets two companion types and a set of static statements. A `Draft` is what you insert: the model minus what the database fills in. A `Patch` is a partial update: one ``Field`` per updatable column. The write methods are extensions of ``Database``:

```swift
let user = try await db.insert(User.Draft(name: "Ada"))            // the id is assigned by SQLite
let file = try await db.insert(File.Draft(path: "/tmp/a.txt"))     // the id is a new UUID

let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
let patched = try await db.update(created.id) { $0.size = .set(4096) }

var row = patched
row.count = 3
let stored = try await db.update(row)                              // every updatable column
let saved = try await db.upsert(stored)                            // insert, or update on a key conflict
let wasDeleted = try await db.delete(saved)                        // true
```

The rules that hold for every method on this page:

- **One statement with `RETURNING`.** Each row write executes one statement and decodes the row that statement reports. An insert returns the assigned key and the defaults the database filled in; an update proves that a row matched. The by-key deletes are the exception: they have no row to return, so they run `DELETE … WHERE <key>` without `RETURNING` and read SQLite's change count.
- **Values are bound, statements are cached.** The statements are string constants generated per type (`UserFile.insertSQL`, `UserFile.updateSQL`, …) and run through the statement cache.
- **The method is the conflict policy.** `insert` fails on a conflict, `insertIfAbsent` skips, `upsert` updates. `INSERT OR REPLACE` and `INSERT OR IGNORE` are never generated.
- **Nothing is discardable.** No write method is `@discardableResult`. The returned row is the only place the assigned key, the defaults and the new version appear, so a call that ignores it says so: `_ = try await db.update(…)`. That includes the `Bool` and the count of the `delete` methods.
- **Relationships are not written.** Writes bind columns only. Relationship properties of the argument are ignored, and a row returned from a write has them at `nil` and `[]`; read it with ``Database/find(_:id:)`` for loaded values (<doc:Relationships>).
- **Single writes open no transaction.** Each is one autocommit statement. Group writes with ``Database/write(_:)``.

Writes over a predicate (`db.from(UserFile.self).where { … }.update { … }` and `.delete()`) are bulk statements that return counts; they are described in <doc:QueryingData>.

## Drafts and insert

A draft has one member per column, in declaration order, with these differences from the model:

| Column | In the draft |
|---|---|
| integer key the database assigns (`typealias RawID = Int` with `var id: ID`) | `id: ID?`, default `nil`: SQLite assigns the key |
| `UUID` key declared through `typealias RawID = UUID` | `id: ID`, default a new random UUID |
| `@Column(default: .value(v))` | default `v` |
| `@Column(default: .sql("…"))` | optional, default `nil`: `nil` means "use the database default" |
| property with an initial value (`var count: Int = 0`) | that default |
| `@Column(insert: false)` | absent; the database default fills it |
| `@Column(version: true)` | absent; a new row starts at version `0` |
| relationship and `@Transient` properties | absent |

Every other member is required, optional columns included: a draft has no implicit `= nil`.

```swift
@Table("audit_log")
struct AuditEntry {
  typealias RawID = Int
  var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) var payload: [String: String]
  @Column(update: false) let actor: String
  @Column(version: true) var revision: Int
}

// AuditEntry.Draft(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String)
let entry = try await db.insert(AuditEntry.Draft(payload: ["event": "login"], actor: "ada"))
// entry.id is assigned, entry.createdAt holds the timestamp SQLite stored, entry.revision is 0
```

```sql
INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision")
VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0)
RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision"
```

`insert(_:)` with a draft returns the inserted row. A draft can also be made from a row, `UserFile.Draft(row)`, which copies every member including the key.

A draft of a `UUID`-keyed model carries its key from the moment it is created, so inserting the same draft value twice fails with `uniqueViolation` on the key.

Because `nil` means "use the default" for a column with a `.sql` default, a *nullable* column with such a default cannot be created as NULL: insert the row, then set the column to NULL with a patch. Updates are not affected; they write the value they are given, NULL included.

### Inserting a full row

`insert(_:)` also takes a whole record. It binds every insertable column as given, **including the key**:

```swift
let user = try await db.insert(User(id: User.ID(rawValue: 10), name: "Grace"))   // the key is 10
```

An integer key is bound as its value, never as NULL, so re-inserting a row whose key exists throws `uniqueViolation(table: "user", columns: ["id"])` instead of creating a second row. The version column is stored as `0` whatever the row holds.

### Inserting several rows

`insert(contentsOf:)` inserts an array of drafts atomically and returns the rows in input order:

```swift
let users = try await db.insert(contentsOf: ["Ada", "Grace", "Edsger"].map { User.Draft(name: $0) })
```

- The batch runs in one immediate transaction, or in a savepoint when the calling task is already inside a transaction. Any failure rolls the whole batch back and no row is kept; inside a caller's transaction only the batch is undone, and the caller may catch the error and continue.
- One draft is one execution of the same cached `INSERT`. There is no multi-row `VALUES` statement and no chunking, so there is no limit on the number of drafts beyond memory.
- An empty array returns `[]` without touching the database.

### Inserting unless the row exists

`insertIfAbsent(_:)` returns the inserted row, or `nil` when a uniqueness constraint rejected it:

```swift
let file = File.Draft(path: "/tmp/a.txt")
let first = try await db.insertIfAbsent(file)       // the row
let second = try await db.insertIfAbsent(file)      // nil: the key exists
```

The statement is `INSERT … ON CONFLICT DO NOTHING RETURNING …`. Without a conflict target it applies to every uniqueness constraint of the table (the primary key, `unique: true` columns, `#Unique` indexes) and to nothing else:

- `nil` means "a row with this key or unique value exists". The existing row is not fetched.
- `NOT NULL`, `CHECK` and foreign-key failures throw exactly as they do for `insert`. A mistake in the data is not turned into a silent `nil`, which is why `OR IGNORE` is not used.

## Updating a whole row

``Database/update(_:)`` writes every updatable column of a record back to the row with the same key, and returns the stored row:

```swift
func resize(_ id: UserFile.ID, to size: Int, on db: Database) async throws -> UserFile {
  var row = try await db.require(UserFile.self, id: id)
  row.size = size
  row.count += 1
  return try await db.update(row)
}
```

```sql
UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ?
WHERE "user_file"."id" = ? RETURNING …
```

- Primary-key columns are never in `SET`: a key cannot change through `update`. To change a key, delete and insert.
- Columns declared `@Column(update: false)` are not in `SET`; whatever the argument holds for them is ignored, and the returned row carries the stored value.
- When no row has the key, the call throws ``LoomORMError/notFound(entity:id:)``.
- Without a version column the last write wins. With one, the update is an optimistic lock (below).
- A model in which nothing is updatable (every column is a key column or `update: false`, and there is no version column) has no `UPDATE` to run. For such a model `update(row)` executes a `SELECT` by key instead: it returns the stored row, writes nothing, wakes no observer, and still throws `notFound` for a missing key.

## Patches and Field

A patch updates some columns and leaves the rest alone. `Patch` has one ``Field`` per column that can be updated: no primary-key columns, no `update: false` columns, no version column. A field has two cases:

```swift
var pinnedAt: Field<Date?> = .unset     // leave the column alone
pinnedAt = .set(Date())                 // write a value
pinnedAt = .set(nil)                    // write NULL
```

`.unset` means "do not touch this column" and is the initial state of every field. `.set(value)` writes the value. For an optional column that gives three distinct outcomes, because `.set(nil)` writes NULL.

`Field` deliberately does not accept the `nil` literal. If `patch.pinnedAt = nil` compiled it would have to mean either "clear the column" or "leave it alone", and half of all call sites would silently do the wrong thing. Both intents are spelled out. `isSet` tests a field, `map(_:)` transforms a set value, and `Field` is `Equatable` and `Hashable` when its value is.

### Updating by key with a closure

The usual form builds the patch in a closure and infers the model from the typed id:

```swift
func reset(_ id: UserFile.ID, on db: Database) async throws -> UserFile {
  try await db.update(id) {
    $0.size = .set(4096)
    $0.count = .set(1)
  }
}
```

```sql
UPDATE "user_file" SET "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING …
```

- Only `.set` fields are written, in column declaration order whatever the order of the assignments. The same set of fields therefore always renders the same SQL text, and the statement cache holds one entry per combination in use.
- An empty patch writes nothing and returns the current row (or throws `notFound`).
- The closure runs synchronously **in the caller's isolation**, before any database work. It is neither `@Sendable` nor escaping, so it may read actor-isolated state and capture non-`Sendable` values: `try await db.update(id) { $0.size = .set(self.editedSize) }` works from a `@MainActor` view model. Only the finished patch, a `Sendable` value, crosses to the database. The `isolation:` parameter in the signature is what makes this work; callers never pass it.
- The result and the errors are those of the full-row update: the stored row, or `notFound`.

### The other two forms

A patch is a value and can be built ahead of the call, then applied with `update(_:_:expectedVersion:)`:

```swift
func resize(_ ids: [UserFile.ID], on db: Database) async throws {
  var patch = UserFile.Patch()
  patch.size = .set(4096)
  for id in ids {
    _ = try await db.update(id, patch)
  }
}
```

For a key whose type does not name the model (a bare `Int` or `String` key, a composite key), pass the model type:

```swift
@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Int
  var role: String
}

let key = Membership.ID(userID: User.ID(rawValue: 1), groupID: 7)
let member = try await db.update(Membership.self, id: key) { $0.role = .set("admin") }
```

### Which table an id addresses

The closure form without a type reads the model out of the id's *type*, not out of the property the id came from. That matters for one shape: a table that uses another record's id as its own key.

<!-- doc-check: skip -->
```swift
@Table struct FileNote { var id: File.ID; var text: String }       // FileNote.ID == File.ID

_ = try await db.update(note.id) { $0.path = .set("x") }           // updates "file", returns a File
_ = try await db.update(FileNote.self, id: note.id) { $0.text = .set("x") }   // updates "file_note"
```

The first call is correct Swift: `note.id` is a `File.ID`. The compiler catches the mistake only where the two tables differ, for example when the closure sets a column only `FileNote` has. For a table keyed with another record's id, always name the type. ``Database/find(_:id:)``, `require`, `exists` and `delete` take the type in every form, and the patch-value form takes it from the patch.

## Version columns and optimistic locking

A model with one `Int` column marked `@Column(version: true)` gets optimistic locking. The version is never set from Swift: it is absent from `Draft` and `Patch`, starts at `0`, and only the database increments it.

```swift
@Table("audit_log")
struct AuditEntry {
  typealias RawID = Int
  var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) var payload: [String: String]
  @Column(update: false) let actor: String
  @Column(version: true) var revision: Int
}

let first = try await db.insert(AuditEntry.Draft(payload: [:], actor: "ada"))   // revision 0

var edited = first
edited.payload = ["state": "reviewed"]
let second = try await db.update(edited)                                        // revision 1

do {
  _ = try await db.update(first)        // still carries revision 0
} catch LoomORMError.staleEntity(let entity, let id) {
  // entity == "audit_log", id == "AuditEntry#1": the row exists, its version differs
}
```

```sql
UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1
WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING …
```

A full-row update requires the stored version to equal the row's and increments it. The returned row carries the new version, and only that returned value can be updated again. When the statement matches no row, Loom runs one more statement to tell the two causes apart: ``LoomORMError/staleEntity(entity:id:)`` when a row with the key exists, ``LoomORMError/notFound(entity:id:)`` when none does. Outside a transaction another task can insert or delete the row between the two statements, so the classification is best effort there; inside `write { }` it is exact.

How each write treats the version:

| Write | Version |
|---|---|
| `insert`, the insert branch of `upsert` | stored as `0` |
| `update(row)` | checked against the row's, then incremented |
| patch forms, `expectedVersion` omitted | incremented, **not checked** |
| patch forms, `expectedVersion: n` | checked against `n`, then incremented; a mismatch throws `staleEntity` |
| empty patch | no write and no increment; with `expectedVersion` the check is still made |
| the conflict branch of `upsert` | incremented; the row's own version is neither bound nor checked |
| `delete` | not checked |
| bulk `update` of a query | incremented on every affected row unless the update assigns the column |

A patch does not check by default because its typical caller never read the row ("mark id 7 as read") and has no version to offer. The increment still happens, so a full-row updater holding an older snapshot gets `staleEntity` on its next write: the column counts modifications, not checked modifications. A patch caller that does hold a version passes it:

```swift
@Table("audit_log")
struct AuditEntry {
  typealias RawID = Int
  var id: ID
  var payload: String
  @Column(version: true) var revision: Int
}

let entry = try await db.require(AuditEntry.self, id: AuditEntry.ID(rawValue: 1))
let updated = try await db.update(entry.id, expectedVersion: entry.revision) {
  $0.payload = .set("reviewed")
}
```

Passing `expectedVersion` for a model without a version column throws `LoomORMError.unsupported("user_file has no version column")` before any statement runs.

## Upsert

``Database/upsert(_:)`` inserts a row, or updates the existing row with the same primary key. ``Database/save(_:)`` is the same method under a name that reads better where the caller does not care which of the two happens.

```swift
let user = try await db.upsert(User(id: User.ID(rawValue: 1), name: "Ada Lovelace"))
```

```sql
INSERT INTO "user" ("id", "name") VALUES (?, ?)
ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name"
RETURNING "user"."id", "user"."name"
```

- **Only a primary-key conflict is resolved.** The conflict target is the key. A conflict on another unique column throws `uniqueViolation`.
- The row is changed in place. Nothing is deleted and re-inserted, so no `ON DELETE` action fires on child rows and the rowid stays.
- The key is always bound as given; an integer key is never left for SQLite to assign.
- On conflict, the columns that are both inserted and updatable are overwritten. `update: false` columns keep their stored value.
- A `nil` in a column with a `.sql` default means "use the default" when the row is inserted and NULL when it is updated, so fetching a row and saving it does not replace a stored NULL with the default.
- With a version column the inserted row starts at `0` and an updated row is incremented; the row's own version is not checked.

### upsertUpdatesOnConflict

Some models have nothing to set on a conflict: no column is both in the insert list and updatable, and there is no version column. A link table whose columns are all key columns is the usual case. For such a model the generated statement ends in `ON CONFLICT (…) DO NOTHING`, and the generated constant `upsertUpdatesOnConflict` is `false`; for every other model it ends in `DO UPDATE SET …` and the constant is `true`.

```swift
@Table
struct Favorite {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var fileID: File.ID
}

let updates = (UserFile.upsertUpdatesOnConflict, Favorite.upsertUpdatesOnConflict)   // (true, false)
```

`upsert` reads the constant to decide what a statement that returned no row means. When it is `false`, the conflict branch returns nothing, so `upsert` reads the existing row by key and returns it (a second statement; `notFound` if the row vanished in between). When it is `true`, the statement returns a row on both branches. The observable behaviour is the same either way: `upsert` returns the stored row.

## Deleting

```swift
func remove(_ id: UserFile.ID, and others: [UserFile.ID], on db: Database) async throws {
  let deleted = try await db.delete(UserFile.self, id: id)          // Bool: whether a row was deleted
  let count = try await db.delete(UserFile.self, ids: others)       // Int: the number of rows deleted
  print(deleted, count)
}
```

- ``Database/delete(_:id:)`` returns `true` when a row was deleted. A missing row is `false`, never an error. The result comes from SQLite's change count, which counts the row the statement deleted and not rows removed by triggers or foreign-key actions.
- `delete(_:)` with a record is `delete(T.self, id: row.id)`. No column other than the key is compared, and the version is not checked.
- ``Database/delete(_:ids:)`` removes duplicate keys, deletes in chunks of at most 500 keys, and returns the number of rows deleted. More than one chunk runs in one transaction (a savepoint inside a caller's transaction); a single chunk is one autocommit statement. Empty `ids` returns `0` without touching the database. The collection must be `Sendable`, which arrays, slices and sets of ids are.
- A foreign key with the default `RESTRICT` action makes the delete of a parent with children fail with `foreignKeyViolation`. With `onDelete: .cascade` the children are deleted by SQLite, and the result counts only the rows of the table named.

To delete by predicate, or every row, use a query: `db.from(Attributes.self).where { … }.delete()` (<doc:QueryingData>).

## Reading by key

The write paths come with by-key reads. They accept every model with a primary key, views with a declared key included:

```swift
func load(_ id: UserFile.ID, on db: Database) async throws -> UserFile {
  let found = try await db.find(UserFile.self, id: id)          // UserFile?, relationships loaded
  let present = try await db.exists(UserFile.self, id: id)      // Bool
  precondition(present == (found != nil))
  return try await db.require(UserFile.self, id: id)            // UserFile, or throws notFound
}
```

- ``Database/find(_:id:)`` returns the row with its relationships loaded, or `nil`. For a model with relationships the statements run in one deferred transaction so that they see one snapshot; when the calling task is already in a transaction they run in it, and no savepoint is opened. A model without relationships is one statement.
- ``Database/require(_:id:)`` is `find` that throws `LoomORMError.notFound(entity:id:)` instead of returning `nil`. In the error, `entity` is the table name (`"user_file"`) and `id` is the description of the key (`"UserFile#3B2C…"`).
- ``Database/exists(_:id:)`` is one statement, `SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?`, and decodes nothing.
- ``Database/find(_:ids:)`` fetches several rows by key in input order; see <doc:Identifiers>.

## What a write returns

Inserts, updates and upserts end in `RETURNING` with the model's column list, and the result is decoded like a fetched row. Two properties of `RETURNING` are worth knowing.

**The returned row is the row as the statement wrote it, before any `AFTER` trigger.** On a table without triggers it is the stored row. If the table has an `AFTER INSERT` or `AFTER UPDATE` trigger that changes the row just written, the returned value does not show that change, and when such a trigger deletes the row the method still returns it. Loom does not read the row a second time. A caller who needs what the trigger left reads it with `find` or `require`, inside the same `write { }` when the two must agree.

**A write whose returned row cannot be decoded stays written.** SQLite makes the change before it hands out the row. If decoding that row then throws, the write is not undone:

- Outside a transaction the write is committed, and observers are notified as for any commit.
- Inside `write { }` or `transaction { }` the write rolls back with the scope when the error leaves it. A caller that catches the error inside the scope keeps the write.

This is the one error of a row write that does not mean "nothing was written". The errors are LoomCore's `LoomError.core(.typeMappingFailed)` and `LoomError.core(.nullValue)` and Foundation's `DecodingError` for a JSON-valued column, and they propagate unchanged. The returned row holds every column of the table, not only those the statement wrote, so an update fails this way when *another* column of the row holds a value the model cannot read: a raw value no `enum` case has, written by a newer build or by raw SQL, for example. The same value fails `find` and `fetch` of that row. A caller that needs all or nothing wraps the write in `write { }`. `insert(contentsOf:)` already runs in a transaction, so its batch rolls back.

### Triggers that skip a row

A `BEFORE` trigger that executes `RAISE(IGNORE)` makes SQLite abandon the row's change without an error, and the statement returns no row. Loom never invents a row the database did not report:

| Method | Result when a trigger skipped the row |
|---|---|
| `insert`, `insert(contentsOf:)` | throws `LoomORMError.unsupported`, with a message that names the table; the batch rolls back |
| `insertIfAbsent` | `nil` |
| `upsert`, `save` when `upsertUpdatesOnConflict` is `true` | throws `LoomORMError.unsupported` |
| `upsert`, `save` when it is `false` | the existing row, or `notFound` when there is none |
| `update(row)`, the patch forms | `notFound`, or `staleEntity` when the call carried a version check, although the row exists |
| `delete` | `false`, or a smaller count; the row is still there |

A trigger that uses `RAISE(ABORT, 'reason')` instead fails the statement, and every method throws `constraintViolation(message: "reason")`.

## Transactions around writes

A single write is one autocommit statement: it commits when it finishes, and observers refetch once per statement. To make several writes atomic, and to commit and notify once, group them with ``Database/write(_:)``:

```swift
let attributes = try await db.write { db in
  let user = try await db.insert(User.Draft(name: "Ada"))
  let file = try await db.insert(File.Draft(path: "/tmp/a.txt"))
  let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
  return try await db.insert(Attributes.Draft(userFileID: userFile.id, key: "color", value: "red"))
}
```

`write { }` is an immediate transaction: it takes the write lock at the start, runs the body, commits when the body returns and rolls back when it throws. Nested in another transaction of the same task it is a savepoint. See <doc:DatabaseAndConfiguration> for `read { }` and `write { }`, and LoomCore's article on transactions and services for the transaction model underneath.

What each call opens on its own, when the calling task is not already in a transaction:

| Call | Scope |
|---|---|
| `insert`, `insertIfAbsent`, `update`, the patch forms, `upsert`, `save`, `delete(_:id:)`, `delete(_:)`, `exists` | none: one autocommit statement |
| `update(row)` that found no row on a versioned model | none; the probe that tells stale from missing is a second autocommit statement |
| `upsert` when `upsertUpdatesOnConflict` is `false` and the key exists | none; the read of the existing row is a second autocommit statement |
| `insert(contentsOf:)` | an immediate transaction |
| `delete(_:ids:)` with more than one chunk | an immediate transaction |
| `find`, `require` of a model with relationships | a deferred transaction |

Inside a caller's transaction, the two write scopes become savepoints and the read scope opens nothing.

A constraint failure undoes the failing statement only (SQLite's `ABORT` resolution). Inside `write { }`, earlier work of the block stays in place, and the caller decides whether to catch the error and continue or let it roll the block back:

```swift
let users = try await db.write { db in
  let ada = try await db.insert(User.Draft(name: "Ada"))
  do {
    _ = try await db.insert(User(id: ada.id, name: "duplicate key"))
  } catch LoomORMError.uniqueViolation {
    // the failed insert left nothing behind; the transaction is intact
  }
  return try await db.from(User.self).fetch()
}
```

## Errors

Every write maps SQLite's constraint failures to ``LoomORMError`` cases; every other error propagates unchanged. <doc:ErrorHandling> has the full catalogue.

| Error | When |
|---|---|
| `uniqueViolation(table:columns:)` | a `UNIQUE` or `PRIMARY KEY` conflict, from every insert except `insertIfAbsent`, from updates, and from `upsert` on a non-key unique column |
| `foreignKeyViolation(message:)` | a reference to a missing parent row; the delete of a parent that `RESTRICT` children still reference |
| `notNullViolation(table:column:)` | NULL in a `NOT NULL` column |
| `checkViolation(message:)` | a `CHECK` constraint, from `@Table(checks:)` or a migration |
| `constraintViolation(message:)` | any other constraint failure, such as a `STRICT` datatype mismatch or a trigger's `RAISE(ABORT, …)` |
| `notFound(entity:id:)` | `update`, the patch forms and `require`: no row has the key |
| `staleEntity(entity:id:)` | a version-checked update: the row exists and its version differs |
| `unsupported(_:)` | `expectedVersion` on a model without a version column; an insert or upsert that a trigger skipped |

`LoomError` from LoomCore (`busy`, `readOnly`, `databaseClosed`, cancellation) and Foundation's `EncodingError` and `DecodingError` for JSON-valued columns arrive unchanged. An `EncodingError` is thrown while the value is bound, before the statement runs.

No error text that Loom composes contains a bound column value. Constraint errors name tables and columns; `notFound` and `staleEntity` carry the primary key and nothing else of the row.

Apart from the decoding failure described above, an error from a row write means that nothing was written.
