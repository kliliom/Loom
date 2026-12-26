# Observing Changes

Turn any fetch into an asynchronous sequence that delivers a fresh result after every commit that touched the data it read.

## Overview

``ValueObservation`` is an `AsyncSequence` of fetch results. Its first element is the current result of the fetch. After that, each commit that changed a table the fetch read runs the fetch again, and the new result is delivered unless it equals the previous one.

```swift
let observation = db.from(UserFile.self)
  .where { $0.size > 1024 }
  .order(\.size, .desc)
  .observe()

for try await files in observation {
  print("\(files.count) large files")
}
```

Loom finds out by itself which tables a fetch depends on: while the fetch runs, SQLite reports every table and column its statements read, and that set, the *region*, is what later commits are compared with. Joins, aggregates, views, relationship loads and raw SQL are all covered, because the region is taken from the statements that ran and not from the query's declaration.

Observation sees every write made through the same ``Database``: Loom's write methods, raw `exec` and `query` calls, rows changed by triggers and by foreign-key actions, inside a transaction or not. It does not see writes of other connections or processes on its own; <doc:ObservingChanges#Changes-Loom-cannot-see> describes what to do about those.

The same machinery drives live objects (<doc:LiveObjects>) and the SwiftUI property wrappers ``Fetch`` and ``FetchOne`` described below.

## Creating an observation

There are three entry points. All of them return a ``ValueObservation`` and do nothing else: an observation is a value, and nothing is registered until it is iterated.

### A query

`observe(on:)` is available on every query: plain, projected, joined or aggregated.

```swift
// Bound query: observes on the database it was created from.
let users = db.from(User.self).order(\.name).observe()

// Unbound query: name the database when observing.
let large = UserFile.all().where { $0.size > 1024 }.observe(on: db)
```

An unbound query observed without a database does not fail at the call. The observation's first `next()` throws ``LoomORMError/unboundQuery``.

### Any fetch

`Database.observe(_:)` takes a closure and observes whatever it reads: several queries, `find`, counts, raw SQL.

```swift
let totals = db.observe { db in
  let users = try await db.from(User.self).fetchCount()
  let files = try await db.from(UserFile.self).fetchCount()
  return [users, files]
}

for try await counts in totals {
  print("users: \(counts[0]), files: \(counts[1])")
}
```

The closure runs on `DatabaseActor` inside a deferred transaction, so everything it reads belongs to one consistent state of the database. Two rules apply to it:

- It must only read. A fetch that writes commits a change to its own region and runs again without end.
- It should await nothing but database work. The fetch holds the database for the length of its transaction, and every other user of the database waits for it.

### One row by key

``Database/observe(_:id:)`` observes one row of an identified record, with its relationships loaded, and delivers `nil` while no row has the key.

```swift
let ada = try await db.insert(User.Draft(name: "ada"))

for try await user in db.observe(User.self, id: ada.id) {
  if let user {
    print(user.name)
  } else {
    print("deleted")
  }
}
```

The sequence does not end when the row is deleted. It delivers `nil`, and delivers a row again if one with the same key is inserted later.

A repository offers the same three forms for its entity (`observeAll()`, `observe(_:)` with a query, `observe(_:)` with an id); see <doc:Repositories>.

## What a subscription delivers

Each call of `makeAsyncIterator()`, and therefore each `for try await` loop, is an independent subscription with its own fetches. The initial fetch starts when the iterator is created; it does not wait for the first `next()`.

- **The first element is the current result.** It is always delivered, without waiting for a change.
- **One refetch per commit, at most.** Nothing happens until the outermost transaction commits. A `write {}` body with many statements produces one refetch per affected observer, not one per statement. A write outside any transaction is its own commit.
- **Bursts are coalesced.** At most one fetch is in flight per subscription. A commit that lands while a fetch is running marks the subscription, and exactly one further fetch runs when the current one has finished, however many commits arrived meanwhile. The pending work does not grow with the commit rate.
- **A refetch reads the current state**, which may already include later commits. A consumer sees a sequence of states in commit order, each no older than the one before, but not necessarily every intermediate state.
- **Slow consumers see the latest value only.** The sequence buffers one element. A consumer that is slower than the commit rate skips intermediate values when it resumes; the database never waits for a consumer.
- **No order between subscriptions.** Two observations affected by the same commit may deliver in either order, and so may an observation and a live object.

### Equal values are not delivered twice

When the observed value is `Equatable`, a refetch whose result equals the last delivered one is dropped. Records are `Equatable`, so `[UserFile]`, `UserFile?`, and arrays of `Equatable` projections all deduplicate. An iterator of a deduplicating observation never returns two consecutive equal values, also when the consumer is slow and values changed and changed back in between.

The compiler picks the behaviour from the value type:

| Observation | Value | Refetch with an equal result |
|---|---|---|
| `query.observe()`, rows `Equatable` | `[Row]` | dropped |
| `query.observe()`, rows not `Equatable` (tuples) | `[Row]` | delivered |
| `db.observe { }`, value `Equatable` | `V` | dropped |
| `db.observe { }`, value not `Equatable` | `V` | delivered |
| `db.observe(_:id:)` | `T?` | dropped |

Two modifiers change the default:

```swift
// Deliver every refetch, equal or not.
let everyCommit = db.from(User.self).observe().includingDuplicates()

// Deduplicate a value that is not Equatable, such as an array of tuples.
let sizes = db.from(UserFile.self)
  .select(\.size, \.count)
  .observe()
  .removingDuplicates { $0.elementsEqual($1, by: ==) }
```

Deduplication compares results; it does not prevent the fetch. A commit that touches the region always costs one refetch.

## Regions and precision

The region of a subscription is the set of tables its most recent fetch read. It is recorded anew by every fetch and replaced as a whole, so a fetch whose statements depend on the data (a relationship that is loaded only when a row has a foreign key, for instance) always has the region of what it actually ran.

For the running example:

| Fetch | Region |
|---|---|
| `db.from(UserFile.self).select(\.size, \.count).fetch()` | `user_file` |
| `db.find(UserFile.self, id:)` | `user_file`, `file`, `attributes` (the row and its relationships) |
| `db.from(UserFile.self).fetchCount()` | `user_file` |
| `db.from(CustomerEvent.self).fetch()` | `v_custom_data` and its base table `attributes` |

**Matching is by table.** An observer whose region names `user_file` refetches after any committed change to `user_file`, including changes to rows its `where` clause excludes and to columns it did not select. A change to a table outside the region runs no fetch at all. Column names are recorded in the region but are not used for matching.

**Views** are observed through their base tables: the region of a fetch that reads a view contains the view's name and every table the view reads. No row change is ever reported under the view's own name; the name is there so that ``Database/notifyChanges(tables:)`` can address the view.

**Table names** are matched the way SQLite matches them, without regard to the case of ASCII letters. A raw statement that spells a table differently from the schema reaches the same observers.

### Row precision for by-key observation

``Database/observe(_:id:)`` narrows the match to one row when both of these hold:

- The key is the table's rowid: a single primary key whose type is written `Int`, `Int32` or `Int64` in the model (see <doc:Identifiers>).
- None of the type's relationship loads reads the type's own table.

Then an insert, update or delete of the row with that key triggers a refetch, and changes to other rows of the table do not. The tables of the type's relationships stay table-level: `db.observe(User.self, id:)` on a `User` with a to-many relationship refetches when any row of the child table changes.

Row precision does not apply, and the observer refetches on any change to the table, for:

- every other key: `UUID`, text, composite keys, and integer keys the macro cannot recognise as such. `db.observe(UserFile.self, id:)` refetches one row whenever `user_file`, `file` or `attributes` changes, and delivers nothing when the row is equal.
- a type with a relationship back to its own table, such as `Node.children: [Node]`. A change to a child row changes the parent's value without touching the parent's row, so the filter would miss it.
- identified views.
- a transaction that changed more than 1 000 rows of the table. Loom keeps at most 1 000 changed rowids per table and transaction and then treats the whole table as changed.

One case escapes a row-precise observer: a row removed by a `REPLACE` conflict (`INSERT OR REPLACE`, `REPLACE INTO`, `UPDATE OR REPLACE`, or a constraint declared `ON CONFLICT REPLACE`). SQLite reports the replacing row and not the removed one. Table-level observers refetch; the row-precise observer of the removed row does not. Loom's own writes never generate `REPLACE`; after raw statements of this kind call ``Database/notifyChanges(tables:)``.

## Change tracking and its cost

A database on which nothing was ever observed has no hooks installed and pays nothing. The first subscription or the first live object of a ``Database`` installs *change tracking*: SQLite's update, commit and rollback hooks and an authorizer on the connection. ``Database/isChangeTrackingInstalled`` reports it. Tracking then stays installed until ``Database/close()``, also after the last observer has gone.

While it is installed:

- Every changed row costs one callback, which records the table and the rowid. Memory per transaction is bounded by the number of tables changed, not the number of rows (the 1 000-rowid limit above).
- **SQLite's truncate optimisation is off.** `DELETE FROM t` without a `WHERE` clause, which SQLite otherwise executes by dropping the table's pages, deletes row by row so that every row is reported. That takes time in proportion to the number of rows. `db.from(T.self).delete(allRows: true)` and raw deletes are both affected.
- Each observed fetch is recorded through the authorizer. A cached statement keeps the region it was prepared with, so a repeated fetch does not pay for it again.

The underlying mechanism belongs to LoomCore: a database service opts in to change tracking and receives a callback per changed row and per physical commit and rollback, and a read region can be recorded around any block of statements. Loom's observation is one such service; an application can register its own next to it. LoomCore's article "Change Hooks and Read Regions" documents it.

## Transactions and rollbacks

- **Nothing is delivered before the commit.** Changes made inside `write {}` or `transaction {}` are buffered and take effect for observers when the outermost transaction commits.
- **A rollback delivers nothing** and runs no fetch. This holds for a transaction whose body throws, for a failed statement outside a transaction, and for an interrupted transaction.
- **A nested transaction that rolls back discards its own changes only.** The enclosing transaction's changes are still delivered when it commits.
- **A fetch never sees uncommitted data.** It runs in its own deferred transaction and starts after the committing transaction has ended.
- **A statement that fails in the middle of a transaction** (a constraint violation in a multi-row update, for instance) may have reported rows before SQLite undid them. If the transaction then commits, affected observers refetch once; a deduplicating observer delivers nothing, since the data is unchanged. Changes are never missed this way; an unnecessary fetch is the worst case. The same holds for a commit that fails after SQLite has already announced it, and for raw `SAVEPOINT` statements issued through `exec`, which Loom does not follow.

### Do not await an observation inside a transaction

Inside `read {}`, `write {}` or `transaction {}` of the same database, `next()` throws ``LoomORMError/unsupported(_:)`` and the subscription ends. It cannot work there: the fetch that would produce the value waits for the transaction to end, and the transaction would wait for the value.

```swift
try await db.write { db in
  _ = try await db.insert(User.Draft(name: "ada"))
  // Not here: `for try await users in db.from(User.self).observe() { … }`
  // Code inside a transaction that needs the current rows fetches them:
  let users = try await db.from(User.self).fetch()
  print(users.count)
}
```

The rule covers every task that belongs to the transaction: child tasks (`async let`, task groups), and also an unstructured `Task { }` created inside the body for as long as the transaction is open, because such a task inherits the transaction's task-local state. Start the consuming task outside the transaction, or use `Task.detached`. An iterator that was merely created inside a transaction and is first awaited after it works normally, and so does an observation of a different database.

## Ending an observation

| Event | Effect on the sequence |
|---|---|
| The consuming task is cancelled | `next()` returns `nil`; no error |
| The iterator is released (the loop was left) | the subscription is removed; no further fetches run for it |
| ``Database/close()`` | every active sequence ends normally: `next()` returns `nil` |
| Subscribing to a database that is already closed | the sequence ends at once, without a value and without an error |
| The fetch throws | `next()` throws that error, unchanged; the sequence is over |

```swift
let observation = db.from(User.self).observe()
let task = Task {
  for try await users in observation {
    print(users.map(\.name))
  }
  // Reached after cancellation and after db.close().
}

// Later:
task.cancel()
```

A subscription that has ended leaves nothing registered, whichever of cancellation and registration happens first. A registered observer keeps its database alive: a ``Database`` that is referenced only by a running observation stays open until the observation ends or `close()` is called.

Closing is the one place where observation differs from the rest of Loom: every other call on a closed database throws `LoomError.core(.databaseClosed)`, while an observation just ends. A consumer cannot tell whether `close()` ran shortly before or shortly after it subscribed, so both look the same.

### Errors

An observation does not retry and does not log. Whatever the fetch throws ends the sequence and reaches the consumer as it is:

| Situation | `next()` |
|---|---|
| An unbound query observed without `on:` | throws ``LoomORMError/unboundQuery`` on the first call |
| Awaited inside a transaction on the same database | throws ``LoomORMError/unsupported(_:)`` |
| A statement of the fetch fails; a row cannot be decoded | throws the `LoomError`, or the `DecodingError` of a JSON column |
| The fetch's statement was hit by ``Database/interrupt()``, or waited longer than the busy timeout for another connection | throws the `LoomError` (`sqlite == .interrupt`, `.busy`) |
| An observed table was dropped | throws SQLite's `no such table` error at the next refetch |
| The database was closed, or the task cancelled | returns `nil` |

After an error every later `next()` returns `nil`. To continue, subscribe again; ``LoomORMError/isBusy(_:)`` tells whether the failure was lock contention and a new subscription is worth trying. See <doc:ErrorHandling>.

## Changes Loom cannot see

Change tracking relies on SQLite's update hook, which is per connection and reports rowid tables only.

| Change | Detected |
|---|---|
| Loom writes and raw SQL through the same ``Database``, in or outside a transaction | yes |
| Rows changed by triggers and by foreign-key actions (`ON DELETE CASCADE`, `SET NULL`) | yes |
| `DELETE` without `WHERE` | yes (row by row, see above) |
| Writes to an FTS5 or rtree table | yes, at table level |
| A row removed by a `REPLACE` conflict | at table level only |
| Writes to a `WITHOUT ROWID` table | no |
| Writes to a virtual table that keeps its data outside shadow tables | no |
| Another connection or another process | no, unless polling is on |
| Schema changes (`ALTER`, `DROP`) | no |

### Virtual tables and FTS5

SQLite reports a read of a virtual table under the virtual table's name and a write to it under the names of its *shadow tables*: a `MATCH` query on an FTS5 table `note_fts` reads `note_fts`, while an insert into it changes rows of `note_fts_content`, `note_fts_docsize` and `note_fts_data`. Loom bridges the two. When a region names a virtual table, the table's shadow tables are added to the region, so a committed write to the virtual table reaches the observers that read it. This works for every module that stores its data in shadow tables, FTS5 and rtree among them, and it is table-level only.

An external-content FTS5 table is observed through its index: the fetch refetches when the index is written, which is what the triggers on the content table do. A change to the content table that no trigger forwards to the index reaches only the fetches that read the content table themselves.

Only tables of the main schema are tracked. Changes to temporary tables and to tables of attached databases are ignored.

### WITHOUT ROWID tables

SQLite's update hook does not fire for a `WITHOUT ROWID` table, so an observer of such a table is not told about writes to it, whatever its key. Observing one is allowed. In DEBUG builds Loom logs one warning per table and database the first time a fetch reads a table that the configured schema declares `WITHOUT ROWID`:

```
observing "setting", a WITHOUT ROWID table: changes are not detected; call notifyChanges(tables:)
```

Call ``Database/notifyChanges(tables:)`` after writing to such a table.

### notifyChanges

``Database/notifyChanges(tables:)`` behaves like a committed transaction that changed every row of the named tables: each observer whose region contains one of them refetches, row-precise observers included, and live objects of those tables are refreshed.

```swift
// After a write Loom was not told about:
await db.notifyChanges(tables: ["setting"])

// The same with record types; uses their table or view names.
await db.notifyChanges(in: UserFile.self, Attributes.self)
```

- Names are matched without regard to ASCII case.
- A view's observers are reached through the view's name or through any of its base tables.
- The call takes effect immediately, also inside a transaction; the refetches then wait until that transaction has ended.
- A deduplicating observer whose data did not change refetches and delivers nothing.
- On a database where nothing is observed the call does nothing and installs nothing.

Both methods are isolated to `DatabaseActor`; from other code they are called with `await`.

### Other connections and other processes

Set ``DatabaseConfiguration/pollExternalChanges`` to have Loom poll `PRAGMA data_version`, which changes when another connection commits to the same file: a second ``Database`` in the process, an app extension, another process.

```swift
var configuration = DatabaseConfiguration()
configuration.pollExternalChanges = .seconds(1)

let url = URL.documentsDirectory.appending(path: "app.sqlite")
let shared = try await Database.open(url: url, configuration: configuration)
```

- Polling is off by default. When it is on, it runs only while something is observed or a live object exists, and stops by itself when there is none.
- A changed reading says that something changed, not what. It is treated as a commit that changed every table: every observer refetches and every live object is refreshed. Deduplication keeps the unaffected ones silent.
- The first reading after polling starts counts as a change, so each start costs one refetch per observer. A commit from outside that lands between an observer's first fetch and the first reading is therefore not lost.
- This connection's own commits do not change `data_version`, so polling never duplicates the refetches of ordinary change tracking.
- A reading that fails, typically because the file is locked while the other connection writes, is skipped and repeated at the next interval.
- The delay between an outside commit and its delivery is up to one interval. The interval is the cost: one cheap statement per tick.

Where the other writer can tell this process when it has written (a Darwin notification, an XPC message), `notifyChanges(tables:)` on receipt is more precise and has no polling delay.

## SwiftUI

``Fetch`` and ``FetchOne`` are property wrappers that run an observation for a view and re-evaluate its body when a new value arrives. They read the database from the environment.

### Providing the database

`loomDatabase` is an environment value of type `Database?`, `nil` until the app sets it. The `loomDatabase(_:)` view modifier accepts `nil` on purpose: `Database.open` is asynchronous, so the first frames of an app have no database yet. The wrappers show their loading state meanwhile and subscribe when the database appears.

```swift
import SwiftUI

struct RootView: View {
  @State private var database: Database?

  var body: some View {
    UserList()
      .loomDatabase(database)
      .task {
        let url = URL.documentsDirectory.appending(path: "app.sqlite")
        database = try? await Database.open(url: url, configuration: DatabaseConfiguration())
      }
  }
}

struct UserList: View {
  @Fetch(User.all().order(\.name)) var users

  var body: some View {
    List(users) { user in
      Text(user.name)
    }
  }
}
```

A real app sets the configuration's migrator before opening; see <doc:DatabaseAndConfiguration>. View code that needs the database itself reads `@Environment(\.loomDatabase)`.

### @Fetch

``Fetch`` takes an unbound query and exposes its rows as an array, empty until the first result arrives. The projected value (`$users`) is a ``FetchState``:

| State | Meaning |
|---|---|
| ``FetchState/loading`` | no value yet: no database in the environment, the first fetch is still running, or the database was closed before the wrapper subscribed |
| ``FetchState/loaded`` | at least one value was delivered |
| ``FetchState/failed(_:)`` | the observation ended with an error; the wrapped value keeps the last delivered rows |

```swift
import SwiftUI

struct LargeFiles: View {
  @Fetch(UserFile.all().where { $0.size > 1024 }.order(\.size, .desc)) var files

  var body: some View {
    switch $files {
    case .loading:
      ProgressView()
    case .failed(let error):
      Text(error.localizedDescription)
    case .loaded:
      List(files) { file in
        Text(file.file?.path ?? "")
      }
    }
  }
}
```

Rows that are `Equatable` are deduplicated: a commit to the observed tables that leaves the rows as they were does not re-evaluate the body. Tuple rows from a multi-column `select` are not `Equatable`, and a view over them is re-evaluated after every commit to their tables.

Values are assigned on the main actor. The observation itself runs off the main actor, in a task that is independent of whatever code caused the view update.

### Queries that depend on view input

The wrapper subscribes again when its query's SQL text, its `id` or the environment's database changes. Bound values are not part of the SQL text, so a query that differs only in a value it binds needs the `id` parameter to tell the wrapper apart from its predecessor:

```swift
import SwiftUI

struct FilesOfUser: View {
  @Fetch<UserFile> var files: [UserFile]

  init(user: User.ID) {
    _files = Fetch(UserFile.all().where { $0.userID == user }, id: user)
  }

  var body: some View {
    List(files) { file in
      Text("\(file.size) bytes")
    }
  }
}
```

Pass every value that varies, as one `Hashable` value. A query whose bound values change without a change of `id` keeps the old subscription and shows the old rows. When the subscription is replaced, the previous rows stay on screen until the new ones arrive, and the replaced subscription assigns nothing afterwards.

### @FetchOne

``FetchOne`` observes a single optional row: the first row of a query, or one row by primary key. The by-key form uses ``Database/observe(_:id:)`` and has its precision; the key is part of the subscription, so a view created again with another key subscribes again.

```swift
import SwiftUI

struct FileDetail: View {
  @FetchOne<UserFile> var file: UserFile?

  init(id: UserFile.ID) {
    _file = FetchOne(UserFile.self, id: id)
  }

  var body: some View {
    if let file {
      Text(file.file?.path ?? "")
    } else if case .loading = $file {
      ProgressView()
    } else {
      Text("This file was deleted.")
    }
  }
}
```

The wrapped value is `nil` both while loading and when no row matches; the state tells the two apart.

### Lifecycle

- A wrapper subscribes at the first view update that has a database in its environment, and its observer is removed when SwiftUI releases the view's state.
- Without a database the state stays ``FetchState/loading``. A view tree that never receives one stays there.
- When the environment's database is replaced by another one, the wrapper subscribes to the new one. When it becomes `nil`, the subscription is cancelled and the rows and the state stay as they were.
- When the database is closed, the observation ends without an error: rows and state stay as they were. A wrapper that subscribes to a database that is already closed stays in ``FetchState/loading`` with an empty value.
- After ``FetchState/failed(_:)`` the wrapper does not retry by itself. Changing its `id` subscribes again.

## Guidance

- Observe the list, not each row. One observation of a query is one fetch per commit; one observation per list cell is a fetch per cell.
- Share one observation among consumers that need the same data.
- For a single row prefer ``Database/observe(_:id:)``, which is row-precise for integer keys.
- Keep fetches small. Every commit that touches the region runs the fetch again in full; `select` projections and `limit` reduce what is read and decoded.
- For objects that outlive a single view and need identity, see <doc:LiveObjects>.

## Limits

These are outside the current release:

- Column-level precision. An observer refetches after a change to any column of a table in its region.
- Row precision for keys that are not the rowid, and for the tables of relationships.
- A Combine publisher. A ``ValueObservation`` is an `AsyncSequence` only.
- A live, self-updating list type; use ``Fetch`` or an observation of a query.
- Cross-process change notification other than `data_version` polling and `notifyChanges(tables:)`.
- A guard against a fetch closure that writes.
