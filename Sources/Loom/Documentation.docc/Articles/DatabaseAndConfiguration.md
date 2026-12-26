# Database and Configuration

Open a database with safe connection settings, run work in read and write transactions, and know which actor every call runs on.

## Overview

Loom does not wrap LoomCore's ``Database``; it extends it. A database is opened with a ``DatabaseConfiguration``, a value whose every field has a safe default:

```swift
let url = URL.documentsDirectory.appending(path: "app.sqlite")

var configuration = DatabaseConfiguration()
configuration.migrator = Migrator(
  migrations: [],
  schema: Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self]))

let db = try await Database.open(url: url, configuration: configuration)
```

``Database/open(url:configuration:)`` applies the settings, runs the migrator (<doc:SchemaAndMigrations>) and returns a connection that is ready for the ORM. ``Database/openInMemory(configuration:)`` does the same for a private in-memory database.

The `configuration` argument has no default, on purpose. LoomCore declares `open(url:)`, which returns a connection with SQLite's defaults: no WAL, foreign keys off, no migrator. If Loom's method could be called as `open(url:)` too, the compiler would choose between the two by whether the caller is `async`. Pass `DatabaseConfiguration()` for the defaults.

## The configuration

| Field | Default | Meaning |
|---|---|---|
| ``DatabaseConfiguration/journalMode`` | `.wal` | `PRAGMA journal_mode` |
| ``DatabaseConfiguration/synchronous`` | `.normal` | `PRAGMA synchronous` |
| ``DatabaseConfiguration/foreignKeys`` | `true` | `PRAGMA foreign_keys` |
| ``DatabaseConfiguration/busyTimeout`` | 5 seconds | how long a statement waits for another connection's lock |
| ``DatabaseConfiguration/statementCacheCapacity`` | 256 | capacity of the prepared-statement cache |
| ``DatabaseConfiguration/migrator`` | `nil` | the ``Migrator`` run at the end of `open` |
| ``DatabaseConfiguration/pollExternalChanges`` | `nil` | interval for detecting writes by other connections |
| ``DatabaseConfiguration/readOnly`` | `false` | open the file read-only |

Two more settings are applied to every connection and are not configurable: `legacy_alter_table` is turned off, and double-quoted string literals are turned off for both DML and DDL.

### Journal mode and synchronous

WAL lets other connections (another process, a second `Database` on the same file) read while this one writes, and makes `synchronous = NORMAL` safe: a power loss can lose the last transactions but cannot corrupt the file. To use a rollback journal instead, set both fields:

```swift
var configuration = DatabaseConfiguration()
configuration.journalMode = .delete
configuration.synchronous = .full
```

The journal mode is stored in the file, so every connection to one file should ask for the same mode. Switching a file to WAL needs a moment in which no other connection reads or writes it, and switching it away from WAL needs every other connection closed. SQLite reports a writer in the way of such a change without waiting, so `open` retries the statement, with pauses that do not hold ``DatabaseActor``, until `busyTimeout` has passed since the first attempt; then the `busy` error propagates.

When SQLite applies another mode than the one requested, which happens with WAL on some network file systems, `open` throws ``LoomORMError/unsupported(_:)`` with a message such as `journal_mode WAL unavailable; SQLite applied DELETE`. The journal mode is not set for in-memory databases, which always report `memory`.

### Foreign keys

SQLite leaves foreign-key enforcement off per connection for backwards compatibility. Loom generates `REFERENCES` clauses and relies on them being enforced, so the default is on. The migrator turns enforcement off for the pending migrations of a run and restores it when the run ends. With `foreignKeys = false`, the migrator's own foreign-key check still verifies each migration and the seed.

### Busy timeout

While another connection holds a conflicting lock, SQLite retries inside the statement for up to `busyTimeout` before it fails with `SQLiteResultCode.busy`. The duration is rounded up to whole milliseconds.

> Warning: The wait runs while the statement holds the global ``DatabaseActor``, so it stalls every `Database` in the process. An app that shares a file with an extension or a second process, and can tolerate `busy` errors, lowers the timeout.

LoomCore installs its own busy handler, so cancelling the task that waits ends the wait with `CancellationError`. The `COMMIT` of a transaction is the exception: it is not cancellable and can wait for the whole timeout. Set the timeout through the configuration or `setBusyTimeout(milliseconds:)`, never with a raw `PRAGMA busy_timeout`, which replaces that handler.

### Statement cache

LoomCore keeps prepared statements in an LRU cache. Loom's default capacity of 256 is larger than LoomCore's 128, because the ORM holds a handful of static statements per table plus one entry per distinct query shape, relationship batch size and combination of patched columns. The value must be positive; zero or less is a precondition failure at open.

### Migrator

Without a migrator Loom neither creates nor validates tables. Any app that declares `@Table` types sets one. See <doc:SchemaAndMigrations>.

### Polling for external changes

Loom observes its own writes through connection hooks and needs no polling for them. A write made by another process, or by a second `Database` on the same file, is invisible to this connection's observers. With `pollExternalChanges` set, Loom reads `PRAGMA data_version` at that interval once the first observation or live object exists, and treats a changed value as a change to everything: every observer refetches and every live object refreshes. See <doc:ObservingChanges>.

```swift
var configuration = DatabaseConfiguration()
configuration.pollExternalChanges = .seconds(2)
```

### Read-only databases

`readOnly` opens the file with `SQLITE_OPEN_READONLY`. Use it for a database shipped in the app bundle:

```swift
let bundled = Bundle.main.url(forResource: "catalogue", withExtension: "sqlite")!

var configuration = DatabaseConfiguration()
configuration.readOnly = true
configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [File.self]))
let catalogue = try await Database.open(url: bundled, configuration: configuration)
```

On a read-only open:

- The journal mode is left as the file has it, and `synchronous` is not set.
- The migrator does not migrate. In DEBUG builds, with ``Migrator/validateInDebug``, it validates the schema, and a difference throws ``LoomORMError/schemaMismatch(_:)``.
- `open` reads the file once, so a file SQLite cannot read fails in `open` and not at the first query.
- Every statement that writes fails with `SQLiteResultCode.readOnly`, also one that would change no row. `write {}` itself does not fail: a body that only reads begins and commits.

> Important: Ship bundled databases in a rollback-journal mode: run `PRAGMA journal_mode = DELETE` on the file before adding it to the bundle. A WAL-mode file can be opened read-only only when its `-wal` file is next to it, and in a directory the process cannot write to, its `-shm` file as well. Otherwise `open` throws `SQLiteResultCode.cantOpen`.

`readOnly` is ignored for in-memory databases.

### Settings Loom fixes

SQLite's defaults for two behaviours differ between builds, and Apple's build has both in the unsafe position.

- **`legacy_alter_table` is turned off.** `ALTER TABLE … RENAME` then rewrites the foreign keys and triggers that name the table, which is what the SQLite documentation describes as normal. Apple's build defaults to on, under which renaming a parent table leaves the foreign keys of its children pointing at the old name.
- **Double-quoted string literals are turned off.** By default SQLite reads a double-quoted token that matches no column as a text constant. Loom quotes every identifier with double quotes; a misspelt one must be an error. On a connection Loom opened, this statement fails:

```swift
try await db.exec(#"SELECT "nope" FROM "user""#)
// LoomError, SQLITE_ERROR: no such column: "nope" …
```

The message starts with `no such column`; the rest of it differs between SQLite versions. On a connection with SQLite's defaults the statement returns the text `nope` for every row.

Code that needs the lenient behaviour for a statement of its own switches it with LoomCore's `setLegacyAlterTable(_:)` and `setDoubleQuotedStringLiterals(dml:ddl:)` after `open` returns.

### Settings Loom never touches

Loom issues no other pragma. `cache_size`, `temp_store`, `mmap_size`, `page_size`, `auto_vacuum`, `locking_mode`, `secure_delete`, `journal_size_limit`, `wal_autocheckpoint`, `recursive_triggers`, `query_only`, `trusted_schema` and the rest stay at SQLite's values; set them through LoomCore's helpers or `exec` after `open` returns. Loom never issues `ATTACH`, and never enables extended result codes on the connection (they are read per failure). `user_version` belongs to the migrator and must not be set by application code.

## What open does

`open` performs these steps in order, and a failure at any step closes the connection before the error leaves `open`:

1. **Opens the file** with `readOnly` and `statementCacheCapacity`. A URL that is not a file URL is refused by LoomCore.
2. **Refuses a write-protected file.** SQLite opens a file the process may not write to without an error and makes the connection read-only. When that happens and `readOnly` is `false`, `open` throws ``LoomORMError/unsupported(_:)`` with `database file is write-protected; open it with readOnly: true`. Without the check, whether the open succeeded would depend on the journal mode the file happens to have, and a database would silently never migrate and never save.
3. **Sets the busy timeout.** First, because the next steps may need a lock.
4. **Refuses an unmanaged database.** With a migrator, on a file that is not read-only, `open` classifies the database in one read transaction and throws ``LoomORMError/unmanagedDatabase`` when it holds objects and no migration log. Nothing has been written to the file up to here, so a refused file is byte for byte what it was and stays in its own journal mode.
5. **Sets the journal mode**, the first write to the file, and checks that SQLite applied it. A read-only open reads the journal mode instead, which is its first read of the file.
6. **Sets `synchronous`** (not on a read-only open), **`foreign_keys`**, **`legacy_alter_table` off**, and **double-quoted string literals off**.
7. **Stores the configuration**, which ``Database/configuration`` returns from then on.
8. **Runs the migrator**: `migrate` on a writable database, validation only (DEBUG) on a read-only one. A database that is up to date is only read.
9. **In DEBUG builds, with ``Migrator/eraseDatabaseOnSchemaChange``**, erases the database and runs the sequence once more for the errors that flag covers (<doc:SchemaAndMigrations>).

For a file database with the defaults, the statements before the migrator are:

```sql
PRAGMA busy_timeout = 5000;
BEGIN DEFERRED TRANSACTION;       -- with a migrator: the unmanaged check, three SELECTs
COMMIT TRANSACTION;
PRAGMA journal_mode = WAL;        -- the result must read "wal"
PRAGMA synchronous = 1;
PRAGMA foreign_keys = 1;
PRAGMA legacy_alter_table = 0;
-- double-quoted string literals: two sqlite3_db_config calls, no statement
```

`open` does not install change tracking (the update, commit and rollback hooks and the authorizer). That happens with the first observation or live object, so a database that never observes pays nothing for it. Polling does not start at `open` either.

What `open` can throw:

| Condition | Error |
|---|---|
| SQLite cannot open the file | `LoomError`, for example with `sqlite == .cantOpen` |
| the file is write-protected and `readOnly` is `false` | ``LoomORMError/unsupported(_:)`` |
| a writable file in a directory the process cannot write to | `LoomError` with `sqlite == .readOnly`, from the journal-mode statement or the first write |
| objects but no migration log, with a migrator | ``LoomORMError/unmanagedDatabase`` |
| the requested journal mode was not applied | ``LoomORMError/unsupported(_:)`` |
| another connection kept a read or the journal-mode change waiting for longer than `busyTimeout` | `LoomError` with `sqlite == .busy` |
| the migrator fails | the migrator's error, unchanged (<doc:SchemaAndMigrations>, <doc:ErrorHandling>) |

Lock contention during `open` can arrive as a bare `LoomError` or inside ``LoomORMError/migrationFailed(name:underlying:)``, depending on which statement waited. ``LoomORMError/isBusy(_:)`` is `true` for both and is the one test a caller that retries needs.

### In-memory databases

``Database/openInMemory(configuration:)`` runs the same sequence without the journal mode and without the unmanaged check. Each call creates an independent database; nothing else can connect to it. That makes it the natural database for tests:

```swift
var configuration = DatabaseConfiguration()
configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))
let db = try await Database.openInMemory(configuration: configuration)

let ada = try await db.insert(User.Draft(name: "Ada"))
```

A test that needs two connections to one database uses a file in a temporary directory.

### Databases opened without Loom

LoomCore's own `Database.open(url:)` and `openInMemory()` remain available and return a connection Loom did not configure: ``Database/configuration`` is `nil`, foreign keys are off, the journal mode is SQLite's default, `legacy_alter_table` and double-quoted string literals are whatever the SQLite build defaults to, and no migrator ran. Loom's ORM calls work on such a database, since Loom only extends `Database`. Because the mistake is easy to make and silent, DEBUG builds log one warning per database when the first ORM statement runs on such a connection:

```
database opened without DatabaseConfiguration: foreign keys, journal mode and migrations are not managed by Loom
```

## Reading and writing in transactions

Most ORM calls are one statement and need no transaction. Two methods group several calls:

```swift
// One consistent snapshot for several reads.
let (users, files) = try await db.read { db in
  let users = try await db.from(User.self).fetch()
  let files = try await db.from(File.self).fetch()
  return (users, files)
}

// All or nothing.
let userFile = try await db.write { db in
  let user = try await db.insert(User.Draft(name: "Ada"))
  let file = try await db.insert(File.Draft(path: "/notes.txt"))
  return try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1024, count: 1))
}
```

| | Calling task is in no transaction | Calling task is inside a transaction |
|---|---|---|
| ``Database/read(_:)`` | `BEGIN DEFERRED TRANSACTION` … `COMMIT TRANSACTION` | nothing: the body runs in the enclosing transaction |
| ``Database/write(_:)`` | `BEGIN IMMEDIATE TRANSACTION` … `COMMIT TRANSACTION` | `SAVEPOINT` … `RELEASE SAVEPOINT` |

"Inside a transaction" always means that the calling task is inside a transaction scope of this database (``Database/isInTransaction``). A transaction held by another task is something to wait for, never something to join.

### read

At the outermost level the read snapshot starts at the body's first statement, and every later statement of the body sees that snapshot. Nested in any transaction scope (`read`, `write`, `transaction`), the body runs as it is. No savepoint is opened, because the enclosing transaction already provides the snapshot and a read has nothing to roll back.

A body that writes is not rejected, but `read` gives it nothing: no lock taken up front, no savepoint when nested, and in WAL mode the upgrade from reader to writer fails at once with `busy` when another connection committed after the body's first read or holds the write lock. The busy timeout does not apply to that failure. Use `write` for anything that writes.

### write

At the outermost level `BEGIN IMMEDIATE` takes the write lock before the body runs. If another connection holds it, SQLite waits for `busyTimeout`, then `BEGIN` fails with `busy` and the body never ran. In WAL mode that is the only lock wait of a `write`: once `BEGIN` has succeeded, no other connection can make a statement or the commit fail on a lock. In a rollback-journal mode the commit also needs other connections' readers out of the way and can fail with `busy` after the body ran; the transaction is then rolled back, but a body with effects outside the database has to allow for that.

Returning commits; throwing rolls back and rethrows. Nested, `write` opens a savepoint: a throw from the nested body rolls back to it and leaves the enclosing scope's work intact.

```swift
struct Rejected: Error {}

try await db.write { db in
  let user = try await db.insert(User.Draft(name: "Ada"))
  do {
    try await db.write { db in
      _ = try await db.insert(File.Draft(path: "/tmp/draft"))
      throw Rejected()                 // rolls back the file only
    }
  } catch is Rejected {}
  _ = user                             // still inserted when the outer scope commits
}
```

Observers and live objects refresh once per physical commit, not once per savepoint.

### What a body may await

While a transaction body runs, including while it is suspended, every statement from other tasks waits at LoomCore's transaction gate. A body that awaits a network call stalls the whole database. Keep bodies short and await only database work in them. Do not iterate a `ValueObservation` of the same database inside a body.

Cancelling the body's task interrupts the statement it is in; the scope rolls back and throws `CancellationError`.

### Transactions the ORM opens itself

The ORM opens a transaction only where one statement cannot do the job:

| Operation | Scope |
|---|---|
| a fetch or `find` that loads relationships | `read`, around the main select and the relationship batches |
| projections, `fetchCount`, fetches of types without relationships | none |
| `insert`, `update`, `upsert`, `save`, `delete` of one row; bulk `update` and `delete` of a query | none: one statement each |
| `insert(contentsOf:)`, `delete(ids:)` over more than one chunk | `write` |
| the fetch behind an observation, the refresh of live objects | `read` |
| `Migrator.migrate` | exclusive transactions, one per step |

Because nested `read` adds nothing and nested `write` is a savepoint, wrapping several ORM calls in one `write` gives exactly one physical transaction.

## Isolation

``Database`` is isolated to the global actor ``DatabaseActor``, and the members Loom adds inherit that isolation unless listed below. Every entry point that executes SQL is `async`; calling one from another actor hops to `DatabaseActor` and back. Results are `Sendable` values.

| Member | Isolation |
|---|---|
| `find`, `insert`, `update(_:)`, `upsert`, `save`, `delete`, `read`, `write`, raw `fetch(_:as:)` | `DatabaseActor`, `async` |
| `fetch()`, `fetchOne()`, `fetchCount()` of a query; bulk `delete()` and `update(_:to:)` | `DatabaseActor`, `async` |
| `db.from(_:)`, `T.all()`, every clause of a query (`where`, `order`, `select`, `join` …), `statement()` | nonisolated, synchronous: they build values and touch no connection |
| `db.observe(…)` and the repository `observe…` methods | nonisolated, synchronous: they create a cold `ValueObservation`; work starts when it is iterated |
| the closure form `db.update(id) { … }` | the caller's isolation until the patch is built, then `DatabaseActor`; the closure may read the caller's actor state |
| `db.live(…)` | `MainActor`, `async`; the fetch inside hops to `DatabaseActor` |
| `Live`, `Fetch`, `FetchOne` | `MainActor` |
| `Repository` methods | nonisolated, `async`; they forward to the members above (`live` is `MainActor`) |
| `Migrator.migrate`, `validateSchema`, `hasCompletedMigrations`; `MigrationContext`, `AlterTable`; migration bodies and `seed` | `DatabaseActor` |
| `Migration`, `Migrator`, `Schema`, `TableBuilder`, `ColumnCopy`, `DatabaseConfiguration` | nonisolated `Sendable` values; build them anywhere |

There is **one** `DatabaseActor` for every `Database` in the process. Two databases never execute statements at the same time, and a long statement, a busy wait or a long transaction body on one delays all others. Each `Database` is one SQLite connection; there is no reader pool, and reads do not run in parallel. Keep statements short and transaction bodies free of non-database awaits.

Cancellation is LoomCore's: a task cancelled while it waits at the gate, or in the middle of a statement, throws `CancellationError`. Loom never swallows it.

## Statement caching

Every statement an ORM entry point executes runs inside LoomCore's ``Database/cached(_:)``: generated CRUD statements, rendered queries, relationship batches, observation refetches. The SQL the ORM renders is shaped for the cache. The counts given to `limit(_:)` and `offset(_:)` are bound parameters, `fetchOne()` renders a literal `LIMIT 1`, and `IN` lists are chunked to fixed sizes, so the number of distinct statement texts per table is bounded and every page of a query is one cache entry.

Raw statements are not cached. `db.fetch(_:as:)` and LoomCore's `query` and `exec` prepare the statement each time unless the caller opts in:

```swift
let names = try await db.cached {
  try await db.fetch(#"SELECT "name" FROM "user" ORDER BY "name""#, as: String.self)
}
```

Leave statements with a dynamic shape (hand-built `IN` lists, interpolated identifiers) uncached. ``Database/clearStatementCache()`` empties the cache; the migrator calls it once after a run that changed the schema. ``Database/statementStatistics`` reports prepares, cache hits and evictions.

## Closing

``Database/close()`` is LoomCore's. It is synchronous and waits for nothing:

```swift
await db.close()
```

- Every `ValueObservation` on the database ends normally: iterators receive the end of the sequence, not an error. A subscription started after `close()` ends the same way, without a value.
- Every `Live` object is detached. Its value and `isDeleted` keep their last state and never change again.
- Polling stops, and ``Database/configuration`` is `nil` afterwards.
- Any other call after `close()` throws `LoomError` with the code `databaseClosed`.
- A transaction of another task that is suspended when the database is closed loses its work: its next statement throws `databaseClosed`, and what was not committed is gone. Close a database when its work is done, not to stop work.
- Calling `close()` a second time does nothing.
- The files stay. A WAL-mode database still has its `-wal` and `-shm` files beside it after `close()`. Code that deletes, moves or copies a database handles the three files together.

A `Database` that is released without `close()` is cleaned up when its last reference goes. An active observation and every live object hold the database strongly, so that cannot happen while Loom is using it.

## Several databases, connections and processes

**`ATTACH` is not supported.** Generated SQL never qualifies names with a schema, the migrator manages `main` only, and observation ignores changes in other schemas.

**Two `Database` instances on one file** are supported; WAL lets them coexist. Each has its own observation state: a write made through one is invisible to the other's observers unless the other polls (`pollExternalChanges`) or is told with `notifyChanges(tables:)`.

Two instances in one process are two SQLite connections that share one actor. LoomCore's transaction gate belongs to one instance, so a statement of instance B does not wait at the gate for a transaction of instance A; it meets A's lock inside SQLite, in a busy wait that holds the actor. What follows depends on A's transaction body:

- A body that awaits only functions isolated to `DatabaseActor` (the members Loom adds to `Database`, the migration DSL) never gives up the actor between `BEGIN` and `COMMIT`. B runs before or after it and finds the lock free.
- A body that awaits anything else has given the actor up with its lock held: non-database work, a `MainActor` function such as `db.live`, or a nonisolated `async` function, which Swift runs off the caller's actor even when all it does is call the database. `Repository` methods are of that kind. When B then begins a write, its busy wait occupies the actor, A cannot resume to commit, and the wait ends only in `busy` after the whole `busyTimeout`, during which no `Database` in the process executes a statement.

For a process with two instances on one file the rule is therefore stricter than for one: a transaction body awaits only functions that run on `DatabaseActor`. A helper function of your own qualifies when it is declared `@DatabaseActor` or `nonisolated(nonsending)`.

**Other processes** (an app and its extension) are ordinary SQLite connections. WAL and the busy timeout make them coexist; opening is safe when both open the same file at the same moment (<doc:SchemaAndMigrations>); and each side sees the other's writes in its queries at once, but in its observations only with `pollExternalChanges` or `notifyChanges(tables:)`. In a rollback-journal mode readers and a committing writer shut each other out across connections, which is the reason WAL is the default.

## SwiftUI

`EnvironmentValues.loomDatabase` carries the database to the `@Fetch` and `@FetchOne` property wrappers; the view modifier `loomDatabase(_:)` sets it. Both accept `nil`, so a root view can render before the asynchronous `open` has returned; the wrappers stay in their loading state until a database appears.

```swift
import SwiftUI

struct RootView: View {
  @State private var database: Database?

  var body: some View {
    ContentView()
      .loomDatabase(database)
      .task {
        var configuration = DatabaseConfiguration()
        configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))
        database = try? await Database.open(
          url: URL.documentsDirectory.appending(path: "app.sqlite"),
          configuration: configuration)
      }
  }
}

struct ContentView: View {
  var body: some View { Text("…") }
}
```

See <doc:ObservingChanges> for the wrappers.

## Logging

Loom writes its warnings to `os.Logger(subsystem: "Loom", category: "database")`, in DEBUG builds only: schema-validation warnings, the erase of a database, a connection opened without a configuration. Each warning also calls LoomCore's `breakOnWarning()`, so one symbolic breakpoint catches the warnings of both libraries. No text either library composes holds a column value. There is no public trace callback; tests read the executed SQL through LoomCore's `recordingExecutedSQL` (<doc:TestingMigrations>).

## SQLite versions

Loom runs on the SQLite that ships with the operating system. It uses `RETURNING` and `ALTER TABLE … DROP COLUMN` (SQLite 3.35), `STRICT` tables (3.37) and the `->>` operator (3.38), among older features.

The behaviour described in this documentation was measured on two of Apple's builds: SQLite 3.54.0, the system library of macOS 27, and SQLite 3.43.2, the library of the iOS 18.6 simulator runtime. Where the two differ, the documentation says so. Both builds open a connection with `legacy_alter_table` on and double-quoted string literals on, which is why Loom sets both itself. The system libraries of iOS 17.0 and macOS 14.0, the oldest deployment targets, are older than both builds and were not measured; every SQLite feature Loom depends on is 3.38 or older.
