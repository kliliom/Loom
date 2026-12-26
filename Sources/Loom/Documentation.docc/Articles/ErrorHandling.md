# Error Handling

Know which errors Loom throws, which it passes through from LoomCore and Swift, and what each one carries.

## Overview

Errors reach a Loom caller from three sources:

- ``LoomORMError``, for conditions the ORM layer detects or classifies: a missing row, a stale version, a violated constraint, a query without a database, a migration that failed.
- LoomCore's `LoomError`, passed through unchanged: lock contention, an interrupted statement, a closed database, a row whose stored value does not fit the model, raw SQL that does not compile.
- Swift's own `CancellationError`, `EncodingError` and `DecodingError`, passed through unchanged.

Loom wraps a LoomCore error in exactly two situations: a constraint failure raised by a write becomes one of the constraint cases, and anything thrown by a step of the migrator becomes ``LoomORMError/migrationFailed(name:underlying:)``. Everything else arrives as it was thrown.

```swift
do {
  _ = try await db.require(User.self, id: User.ID(rawValue: 7))
} catch LoomORMError.notFound(let entity, let id) {
  print("no \(entity) with key \(id)")
} catch let error as LoomError where error.sqlite == .busy {
  print("the database is locked by another connection")
}
```

Three principles hold throughout:

- **No decision rests on a message.** Conditions that call for different handling are different cases or different result codes. Match cases and codes, never text.
- **An error of a call you made is thrown to that call.** Loom does not turn it into a warning and does not retry it.
- **Error text contains no column values**, with the exceptions listed in <doc:ErrorHandling#What-error-text-contains>.

## LoomORMError

Every case, what its payload holds, and where it comes from:

| Case | Payload | Thrown when |
|---|---|---|
| ``LoomORMError/notFound(entity:id:)`` | table or view name; `String(describing:)` of the key | `require` finds no row; `update` (full-row or patch) matches no row |
| ``LoomORMError/staleEntity(entity:id:)`` | as `notFound` | an update with a version check found the row but not the expected version |
| ``LoomORMError/uniqueViolation(table:columns:)`` | table; the columns of the violated key or index | a write violates a `UNIQUE` or `PRIMARY KEY` constraint |
| ``LoomORMError/foreignKeyViolation(message:)`` | SQLite's text | a write violates a foreign key, `RESTRICT` included; the migrator's foreign-key check fails |
| ``LoomORMError/notNullViolation(table:column:)`` | table; column | a `NULL` reaches a `NOT NULL` column |
| ``LoomORMError/checkViolation(message:)`` | the check's name or expression text | a write violates a `CHECK` constraint |
| ``LoomORMError/constraintViolation(message:)`` | SQLite's text | any other constraint failure |
| ``LoomORMError/unresolvedRelationship(parent:property:)`` | parent table; Swift property name | a to-many property's child type declares no foreign key to the parent |
| ``LoomORMError/ambiguousRelationship(parent:property:candidates:)`` | parent table; property; candidate columns | the child type declares several foreign keys to the parent and the property has no `@Relation(inverse:)` |
| ``LoomORMError/unboundQuery`` | none | a query made with `T.all()` is executed without a database |
| ``LoomORMError/schemaMismatch(_:)`` | the list of ``SchemaDifference`` values | DEBUG schema validation finds the database differs from the declared models |
| ``LoomORMError/migrationFailed(name:underlying:)`` | the step's name; the original error | a step of the migrator throws |
| ``LoomORMError/unknownMigrations(_:)`` | the extra names in the migration log | the database was migrated by a newer build |
| ``LoomORMError/migrationHistoryMismatch(expected:found:)`` | the two names at the first differing position | the migration log and the declared list disagree |
| ``LoomORMError/unmanagedDatabase`` | none | the database has tables but no migration log |
| ``LoomORMError/unsupported(_:)`` | a message naming the request | Loom refuses a request; see <doc:ErrorHandling#Unsupported-requests> |

``LoomORMError`` is `Sendable`, `Equatable`, a `LocalizedError`, and `CustomStringConvertible`:

- ``LoomORMError/errorDescription`` is a sentence such as `user with id User#42 was not found.`
- ``LoomORMError/description``, which is what `String(describing:)` and string interpolation print, is the case name, a colon, and that sentence: `notFound: user with id User#42 was not found.`
- `==` compares payloads; for `migrationFailed` it compares the name and the printed form of the underlying error. That is enough to assert a specific error in a test.

## Missing and stale rows

``LoomORMError/notFound(entity:id:)`` means a by-key operation that requires a row found none.

| Call | When no row has the key |
|---|---|
| `find` | returns `nil` |
| `require` | throws `notFound` |
| `update(row)`, `update(id) { … }` | throws `notFound` |
| `delete` | returns `false` (or a count of `0`) |
| `db.live(T.self, id:)`, `db.observe(T.self, id:)` | `nil` |

``LoomORMError/staleEntity(entity:id:)`` belongs to optimistic locking. A type with a version column (`@Column(version: true)`) checks the version in every full-row update, and the patch forms check it when `expectedVersion` is given. When the key matches a row but the version does not, another writer changed the row first:

```swift
@Table
struct Document {
  typealias RawID = Int
  var id: ID
  var title: String
  @Column(version: true) var revision: Int
}

func rename(_ document: Document, to title: String, in db: Database) async throws -> Document {
  var edited = document
  edited.title = title
  do {
    return try await db.update(edited)
  } catch LoomORMError.staleEntity {
    // Someone else saved first. Read the row again and decide: merge, overwrite, or ask.
    var current = try await db.require(Document.self, id: document.id)
    current.title = title
    return try await db.update(current)
  }
}
```

Both cases carry the table name and the key as text. For a typed id the text is the entity and the raw value, `User#42`; the full description reads `user with id User#42 was not found.`

How the two are told apart: an update that carries a version check and changes no row is followed by a second statement that asks whether the key exists. Inside `write {}` that answer is exact. Outside a transaction another task may insert or delete the row between the two statements, so there the classification is best-effort. An update without a version check that matches nothing is always `notFound`, and no second statement runs.

Passing `expectedVersion` for a type that has no version column throws ``LoomORMError/unsupported(_:)``.

## Constraint violations

When a write fails with SQLite's `SQLITE_CONSTRAINT`, Loom reads the extended result code and throws the matching case. The code selects the case; SQLite's message is used only to fill the payload.

| Extended result code | Case | Payload |
|---|---|---|
| `SQLITE_CONSTRAINT_UNIQUE`, `SQLITE_CONSTRAINT_PRIMARYKEY` | `uniqueViolation(table:columns:)` | the table and the unquoted column names SQLite reported, in index order |
| `SQLITE_CONSTRAINT_FOREIGNKEY` | `foreignKeyViolation(message:)` | `FOREIGN KEY constraint failed` |
| `SQLITE_CONSTRAINT_TRIGGER` with the message `FOREIGN KEY constraint failed` | `foreignKeyViolation(message:)` | the same text |
| `SQLITE_CONSTRAINT_NOTNULL` | `notNullViolation(table:column:)` | the table and the unquoted column name |
| `SQLITE_CONSTRAINT_CHECK` | `checkViolation(message:)` | the check's name, or its expression text |
| any other, or none | `constraintViolation(message:)` | SQLite's message as it is |

```swift
@Table
struct Tag {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var label: String

  #Unique<Tag>(\.ownerID, \.label)
}

func addTag(_ label: String, for owner: User.ID, in db: Database) async throws -> Tag? {
  do {
    return try await db.insert(Tag.Draft(ownerID: owner, label: label))
  } catch LoomORMError.uniqueViolation(_, let columns) where columns == ["owner_id", "label"] {
    return nil  // this owner already has the label
  } catch LoomORMError.foreignKeyViolation {
    return nil  // the owner does not exist
  }
}
```

### What each case holds

**Unique.** `columns` are SQL column names, not key paths, as SQLite lists them. Two situations leave `columns` empty while the case stays `uniqueViolation`: a unique index that has an expression among its columns, for which SQLite names the index and no columns, and a message Loom cannot parse. `table` is then the table the statement wrote. When a trigger wrote another table and the violation happened there, `table` is that other table, the one that actually failed. Names come from SQLite unquoted and unescaped; a table whose name contains a `.` is cut at the first one.

**Foreign key.** SQLite names neither the constraint nor the row, so the payload is its fixed text. The case covers a child row without a parent, a parent change that `NO ACTION` forbids, and `ON DELETE RESTRICT` / `ON UPDATE RESTRICT`. SQLite reports the last two with the trigger code and not the foreign-key code; Loom maps them to this case all the same, which matters because `RESTRICT` is the default delete rule of a foreign key Loom declares. Deleting a `User` that `UserFile` rows still reference is therefore a `foreignKeyViolation`.

**Not null.** With typed writes this is rare: a non-optional Swift property cannot hold `nil`. It comes from raw statements, from a `DEFAULT` expression that evaluates to `NULL`, and from models whose optionality does not match the column. `column` is empty if the message could not be parsed.

**Check.** For a check declared with a name (`CONSTRAINT name CHECK (…)`) the message is the name. Checks declared through `@Table(checks:)` are unnamed, and for those SQLite reports the expression as written, with one exception: when the expression starts with a quoted identifier, the message is that identifier alone. `CHECK ("size" >= 0)` fails with `size`, and so does `CHECK ("size" < 1000)`, whereas `CHECK (length("label") > 0)` fails with `length("label") > 0`. Match `checkViolation` as a case and treat `message` as a hint; it identifies the check only when no two checks of the table start with the same column.

**Everything else.** ``LoomORMError/constraintViolation(message:)`` holds a value of the wrong storage class written to a `STRICT` table (`cannot store TEXT value in INTEGER column t.a`), a `RAISE(ABORT, …)` from a user trigger with the trigger's own text, and the remaining constraint kinds.

### Which calls map

| Call | Constraint failures |
|---|---|
| `insert`, `insert(contentsOf:)`, `insertIfAbsent`, `update`, `upsert`, `save`, `delete` | mapped |
| Bulk `query.update(…)` and `query.delete(…)` | mapped |
| Repository write methods | mapped (they call the above) |
| The `COMMIT` of `write {}` / `transaction {}` | not mapped |
| Raw `exec` / `query` | not mapped; use ``LoomORMError/constraintError(from:table:)`` |
| Steps of the migrator | wrapped whole in `migrationFailed`; the underlying error is not mapped again |

The fourth row concerns deferred foreign keys. Loom declares none, but a migration may add one. A deferred constraint is checked when its transaction commits: inside `write {}` the `COMMIT` fails, the error propagates as a `LoomError` with `sqliteExtended == .constraintForeignKey`, and the transaction is rolled back. Outside a transaction the statement is its own transaction, fails itself, and is mapped like an immediate violation.

For raw statements, apply the same mapping yourself:

```swift
do {
  try await db.exec(raw: #"UPDATE "user" SET "name" = NULL"#)
} catch {
  throw LoomORMError.constraintError(from: error, table: "user") ?? error
}
```

``LoomORMError/constraintError(from:table:)`` returns `nil` for anything that is not a constraint failure.

### Not a constraint error

Text that is not an integer, written into an integer primary key that is the rowid, fails with SQLite's `SQLITE_MISMATCH` and is not mapped: it arrives as a `LoomError` with `sqlite == .mismatch`. Typed writes cannot cause it.

`insertIfAbsent` skips the row on a unique or primary-key conflict and returns `nil`; that is its purpose and not an error. Every other constraint failure of `insertIfAbsent` throws. Loom never generates `OR IGNORE` or `OR REPLACE`, so a constraint failure is never swallowed and never silently deletes a row.

## Relationships and unbound queries

``LoomORMError/unresolvedRelationship(parent:property:)`` and ``LoomORMError/ambiguousRelationship(parent:property:candidates:)`` report a modelling mistake: a to-many property such as `UserFile.attributes` needs exactly one foreign key from the child type back to the parent, or an `@Relation(inverse:)` that picks one. The error is thrown by the first fetch that loads the relationship. In DEBUG builds schema validation at `Database.open` resolves every relationship and throws it there first. See <doc:Relationships>.

``LoomORMError/unboundQuery`` is thrown by `fetch`, `fetchOne`, `fetchCount` and the bulk writes when the query came from `T.all()` and no `on:` argument is given. Unbound queries are legitimate values (view definitions, subqueries, `@Fetch`), which is why this is a thrown error and not a precondition:

```swift
let query = UserFile.all().where { $0.size > 1024 }

do {
  _ = try await query.fetch()  // no database
} catch LoomORMError.unboundQuery {
  _ = try await query.fetch(on: db)
}
```

`observe()` on such a query does not throw; the observation's first `next()` does.

## Unsupported requests

``LoomORMError/unsupported(_:)`` means Loom refuses a request: it is unsafe as written or unavailable in this configuration. The message says which. Its uses:

| Thrown by | When |
|---|---|
| `Database.open` | SQLite did not apply the requested journal mode; the file is write-protected and `readOnly` is `false` |
| Bulk `query.update` / `query.delete` | the query has `GROUP BY`, `HAVING`, `DISTINCT`, `ORDER BY`, `LIMIT` or `OFFSET`; there is no predicate and `allRows: true` was not passed; an update has no assignment, or assigns a primary-key column |
| Patch updates | `expectedVersion` on a type without a version column |
| `insert`, `upsert`, `save` | the statement returned no row because a `BEFORE` trigger skipped it with `RAISE(IGNORE)` |
| `next()` of a ``ValueObservation`` | awaited inside a transaction on the same database |
| `Migrator.migrate` | called inside a transaction; the database is read-only |
| Migration bodies | `addColumn` of a `NOT NULL` column without a literal default, with a default that is not a literal, or (on a `STRICT` table) with a default of the wrong storage class; `dropColumn` of a foreign-key column; a statement that begins `BEGIN`, `COMMIT`, `END` or `ROLLBACK` |
| Schema and view rendering | a foreign key whose target has no primary key; a view definition that binds parameters or holds more than one statement |

An `unsupported` thrown inside a migration body reaches the caller as the `underlying` of `migrationFailed`.

Most of these are programming errors that show up the first time the code runs. Match the case if you must; the messages are for people.

## Errors that pass through unchanged

Loom does not translate the following. A `catch let error as LoomORMError` clause does not see them.

| Error | Meaning |
|---|---|
| `LoomError`, `sqlite == .busy` | another connection held a lock for longer than ``DatabaseConfiguration/busyTimeout`` |
| `LoomError`, `sqlite == .interrupt` | ``Database/interrupt()`` stopped the statement |
| `LoomError`, `core == .databaseClosed` | a call after ``Database/close()`` |
| `LoomError`, `core == .transactionScopeLost` | SQLite rolled the transaction back underneath its scope |
| `LoomError`, `core == .typeMappingFailed` or `.nullValue` | a stored value does not fit the property it is decoded into |
| `LoomError`, `sqlite == .readOnly` | a statement that writes, on a read-only database |
| `LoomError`, `sqlite == .cantOpen`, `.notADatabase` | `Database.open` on a file SQLite cannot read |
| `LoomError`, `sqlite == .constraint` | a deferred foreign key failing at `COMMIT`; a constraint failure of a raw statement |
| Other `LoomError`s | raw SQL that does not compile, a parameter count that does not match, and so on |
| `CancellationError` | the task was cancelled while waiting for the database or in the middle of a statement |
| `EncodingError` | a JSON-valued column holds a value the encoder rejects, such as a non-finite `Double`; thrown before the statement executes |
| `DecodingError` | the stored JSON of a JSON-valued column does not decode as the property's type |

`LoomError.sqlite` always holds SQLite's primary result code, so comparisons such as `error.sqlite == .constraint` work; the finer code is in `sqliteExtended`.

### Lock contention

A busy database can surface in two shapes. A statement or a `BEGIN` that waited too long throws the `LoomError` itself. `Database.open` and the migrator can also report it wrapped, as `migrationFailed` with the busy `LoomError` underneath, depending on which of their statements had to wait. ``LoomORMError/isBusy(_:)`` answers for both, and is `false` for every other error, `CancellationError` included:

```swift
func withBusyRetry<T: Sendable>(attempts: Int = 3, _ operation: () async throws -> T) async throws -> T {
  var attempt = 1
  while true {
    do {
      return try await operation()
    } catch where LoomORMError.isBusy(error) && attempt < attempts {
      attempt += 1
      try await Task.sleep(for: .milliseconds(50 * attempt))
    }
  }
}
```

Loom does not retry an application's call on its own. It retries only work it does on its own behalf: a live-object refresh that meets a busy or interrupted connection (three more attempts, 100 ms apart), the journal-mode statement inside `Database.open` (until the busy timeout has passed), and a polling read for external changes (skipped until the next tick).

### Rows that do not decode

Two kinds of drift between the stored data and the model show up as decoding errors at fetch time:

- **Schema drift.** A column's type or nullability no longer matches the property: `LoomError` with `core == .typeMappingFailed` or `.nullValue`. The message names the column index, the storage class and the Swift type, never the value. DEBUG schema validation at `open` is the defence; it reports such drift as ``LoomORMError/schemaMismatch(_:)`` before any fetch runs.
- **JSON drift.** A JSON-valued column stores text, so changing its Swift type changes no schema and no validation notices. Old rows then throw `DecodingError` when read. Its `codingPath` names the failing key. The remedy is a migration that rewrites the stored JSON, or a decoder that tolerates the old shape.

They are thrown wherever a row is decoded: `fetch`, `find`, `require`, an observation's fetch, a live-object refresh, and the row a write returns.

### A decoding failure after a write

Loom's row writes return the written row, and decoding it is the last step. If that step throws, the statement has already executed. This is the one error of a row write that does not mean "nothing was written":

- Outside a transaction the write is committed, and observers are notified of it.
- Inside `write {}` or `transaction {}` it is rolled back with the transaction when the error leaves the body.

The usual cause is an update of a row that holds, in a column the update did not touch, a value this build cannot read. A caller that needs all-or-nothing behaviour wraps the write in `write {}`.

### Observation and live objects

A ``ValueObservation`` hands its consumer whatever its fetch threw, unchanged, and ends. A closed database is the exception: the sequence ends normally, without an error. A live-object refresh has no caller to throw to; it keeps the last values and, in DEBUG builds, logs a warning. A `live(…)` call that is waiting for that refresh is thrown its error. Details are in <doc:ObservingChanges> and <doc:LiveObjects>.

## Opening and migrating

`Database.open` runs the configured migrator, so its errors and the migrator's are the same set.

| Condition | Thrown |
|---|---|
| A migration fails: its body, its foreign-key check, its `BEGIN` or `COMMIT` | `migrationFailed(name: <the migration's name>, underlying:)` |
| Creating the schema of a fresh database fails, the seed included | `migrationFailed(name: Migrator.baselineName, underlying:)` |
| Creating the views fails | `migrationFailed(name: Migrator.viewsName, underlying:)` |
| DEBUG: after the last pending migration the tables differ from the declared schema | `migrationFailed` with `schemaMismatch` as `underlying` |
| DEBUG: validation at the end of the run finds differences that are not mere warnings | `schemaMismatch` |
| The migration log continues past the declared list | `unknownMigrations` |
| The log and the list differ within the list | `migrationHistoryMismatch(expected:found:)` |
| The file has tables but no migration log | `unmanagedDatabase` |
| The task is cancelled | `CancellationError`, never wrapped |
| Reading the log or the schema fails outside a step | the `LoomError`, not wrapped |

About ``LoomORMError/migrationFailed(name:underlying:)``:

- `underlying` is exactly what the step threw: the body's own error, a `LoomError` from a statement, or ``LoomORMError/foreignKeyViolation(message:)`` from the foreign-key check that follows a migration body and the seed.
- The step's transaction was rolled back and the migration log is unchanged by it. Migrations that the same run committed before the failing step stay committed.
- In the DEBUG schema-mismatch case, `name` says which migration did not commit, not which one is wrong. When the run had already committed earlier migrations, the list of differences starts with a note that names them.

``LoomORMError/unknownMigrations(_:)`` and ``LoomORMError/migrationHistoryMismatch(expected:found:)`` call for different reactions. The first is a downgrade: the user runs an older build on a newer database, and the answer is to update the app. The second means this build's list is wrong: a migration that already shipped was renamed, removed or reordered, or a new one was inserted before it.

``LoomORMError/unmanagedDatabase`` is thrown before Loom writes anything to the file.

```swift
func openStore(at url: URL, configuration: DatabaseConfiguration) async throws -> Database? {
  do {
    return try await Database.open(url: url, configuration: configuration)
  } catch LoomORMError.unknownMigrations {
    // Written by a newer version of the app. Do not touch the file; ask the user to update.
    return nil
  } catch LoomORMError.migrationFailed(let name, let underlying) where !LoomORMError.isBusy(underlying) {
    // A real failure in the step `name`. The database is as it was before that step.
    print("migration step \(name) failed")
    throw underlying
  } catch where LoomORMError.isBusy(error) {
    // Another connection is migrating or writing. Opening again later is reasonable.
    return nil
  }
}
```

See <doc:SchemaAndMigrations> for the migrator itself and for what DEBUG validation compares, and <doc:DatabaseAndConfiguration> for `open`.

## What error text contains

Text that Loom or LoomCore composes names tables, columns, indexes, migrations and types. It does not contain the value of any column. That covers `errorDescription` and `description` of every ``LoomORMError``, `LoomError` messages composed by LoomCore (a decoding failure names the column index and storage class, not the value), SQLite's built-in constraint messages, the lines of a ``LoomORMError/schemaMismatch(_:)``, and every warning Loom logs. Loom never logs statements, bound values or rows, in any build.

`String(describing:)` of a ``LoomORMError`` is such a composed text, not a reflection of its payloads. For `migrationFailed` the embedded text of a `DecodingError` or `EncodingError` is its case and the number of components of its coding path, for example `DecodingError.dataCorrupted (coding path: 2 components)`, because Foundation's own description quotes the offending value and a path component can be a stored dictionary key.

The exceptions, each of them row data or application data that can appear in an error:

- **Primary keys.** `notFound` and `staleEntity` contain the key. For a table with a natural key, such as an email address as primary key, that is user data. An app with natural keys that logs errors should log the case and `entity`, not the text.
- **Rowids in the migrator's foreign-key check.** Its message lists up to ten failing rows as `(table, rowid, parent table)`, for example `foreign key check failed: 1 row; (user_file, 7, user)`.
- **Text that SQLite parses.** Where a bound string is read by SQLite as a small language of its own, SQLite's message can repeat it. An FTS5 query that does not parse and a malformed JSON path both come back in the `LoomError`'s message (`no such column: …`, `bad JSON path: '…'`). An app that binds user input as an FTS5 query or a JSON path should treat that message as user data.
- **Trigger messages.** A trigger whose `RAISE` message is built from row data delivers that text in `constraintViolation(message:)`. Keeping row data out of it is the trigger author's job.
- **Foundation's coding errors themselves.** A `DecodingError` or `EncodingError` that propagates from a JSON-valued column is Foundation's value. Printed with `String(describing:)` it quotes the offending value, and its coding path can hold a dictionary key. Log its `localizedDescription`, or the case and the length of `codingPath`.
- **Errors thrown by your own code.** The `underlying` of `migrationFailed` can be an error a migration body threw. Loom prints its `errorDescription` if it is a `LocalizedError` and `String(describing:)` otherwise, so what that text contains is up to the error's author.

## Handling patterns

**Order `catch` clauses from specific to general.** Pattern clauses for the cases you handle, then `LoomORMError`, then `LoomError`, then the rest:

```swift
func createUser(named name: String, in db: Database) async -> String {
  do {
    let user = try await db.insert(User.Draft(name: name))
    return "created \(user.id)"
  } catch LoomORMError.uniqueViolation(let table, let columns) {
    return "duplicate in \(table): \(columns.joined(separator: ", "))"
  } catch let error as LoomORMError {
    return "refused: \(error)"
  } catch let error as LoomError where error.sqlite == .busy {
    return "busy, try again"
  } catch is CancellationError {
    return "cancelled"
  } catch {
    return "failed: \(error.localizedDescription)"
  }
}
```

**Let a transaction's body throw.** `write {}` and `transaction {}` roll back when their body throws and rethrow the error unchanged, so a constraint violation inside the body arrives outside as the same ``LoomORMError`` case. Catch outside the transaction unless the body can genuinely continue:

```swift
func transfer(_ file: UserFile, to user: User.ID, in db: Database) async throws -> Bool {
  do {
    try await db.write { db in
      _ = try await db.update(UserFile.self, id: file.id) { $0.userID = .set(user) }
      _ = try await db.insert(Attributes.Draft(userFileID: file.id, key: "moved", value: "1"))
    }
    return true
  } catch LoomORMError.foreignKeyViolation {
    return false  // no such user; nothing was written
  } catch LoomORMError.notFound {
    return false  // the file is gone; nothing was written
  }
}
```

**Do not treat cancellation as failure.** `CancellationError` is never wrapped, not by the migrator either. Let it propagate, or catch it before the general clause.

**Assert errors by value in tests.** Because ``LoomORMError`` is `Equatable`, a test can expect an exact error:

```swift
func isMissing(_ id: User.ID, in db: Database) async -> Bool {
  do {
    _ = try await db.require(User.self, id: id)
    return false
  } catch {
    return error as? LoomORMError == .notFound(entity: "user", id: String(describing: id))
  }
}
```

**Stop on warnings while debugging.** Loom's warnings are DEBUG-only and go through LoomCore's `breakOnWarning()`, so one symbolic breakpoint on that function stops on the warnings of both libraries.
