# Live Objects

Hold one observable, main-actor object per row that always shows the row's latest committed state.

## Overview

Rows fetched from Loom are value types: a `UserFile` is a snapshot, and it stays what it was when it was read. A ``Live`` object is the opt-in alternative for code that wants a reference: a `@MainActor`, `@Observable` class that holds the latest snapshot of one row and is refreshed after every commit that affects it.

```swift
let created = try await db.insert(User.Draft(name: "ada"))

if let user = try await db.live(User.self, id: created.id) {
  print(user.name)  // "ada"

  _ = try await db.update(User.self, id: created.id) { $0.name = .set("lovelace") }
  // Shortly after the commit: user.name == "lovelace"
}
```

A live object has three properties that matter in daily use:

- It is **identical** for everyone: one instance per record type and key per database, for as long as someone holds it.
- It is **current**: after a commit that changes its row or a row of its relationships, it takes the new snapshot. When the row is deleted it keeps the last snapshot and sets ``Live/isDeleted``.
- It is **read-only**: it has no setters and saves nothing by itself. Writes go through the database, and the commit refreshes the object.

Live objects are built on the change tracking described in <doc:ObservingChanges>; what that article says about which writes are detected applies here too.

## The Live type

<!-- doc-check: skip -->
```swift
@Observable @MainActor @dynamicMemberLookup
public final class Live<Entity: Identified>: Identifiable
```

| Member | Isolation | |
|---|---|---|
| ``Live/value`` | main actor, observed | the most recent snapshot; after a delete, the last snapshot before it |
| ``Live/isDeleted`` | main actor, observed | `true` once a commit deleted the row |
| ``Live/id`` | nonisolated, constant | the key the object tracks |
| ``Live/database`` | nonisolated, constant | the database the object is refreshed from |
| `live.someProperty` | main actor, observed | dynamic member lookup; forwards to `value.someProperty` |

Every identified record, table or view, can be made live. The `@Table` and `@View` macros add a `Live` type alias to each identified model, so `UserFile.Live` is `Live<UserFile>`.

The object's own members win over entity properties of the same name. For an entity that has a column called `value`, `live.value` is the snapshot and `live.value.value` the column; the same goes for `isDeleted`, `id` and `database`.

## Creating live objects

There are four entry points on ``Database``. All are `@MainActor` and `async throws`; called from another actor, the hop to the main actor is implicit in the `await`.

| Call | Returns | Cost |
|---|---|---|
| `db.live(T.self, id: id)` | `Live<T>?`, `nil` when no row has the key | one by-key fetch, unless the object exists already |
| `db.live(T.self, ids: ids)` | `[Live<T>]` in input order, missing rows skipped | one fetch for all keys that have no object yet |
| `db.live(row)` | `Live<T>` | no fetch in the call; one verifying fetch afterwards |
| `db.live(rows)` | `[Live<T>]` in input order | no fetch in the call; one verifying fetch for all new objects |

```swift
// From a key.
let id = User.ID(rawValue: 7)
let user = try await db.live(User.self, id: id)

// From rows that were fetched anyway: no second fetch before the call returns.
let rows = try await db.from(UserFile.self).order(\.size, .desc).fetch()
let files = try await db.live(rows)
```

A repository has `live(_:)` and `live(ids:)` for its entity; see <doc:Repositories>.

**Seeding from a row.** The row forms return at once with an object that starts from the given row. Loom then verifies every new object against the database without being asked: a seed that is out of date is replaced by the current row, and a seed whose row no longer exists becomes ``Live/isDeleted``. If an object for the key exists already, it is returned as it is and the given row is ignored, because the registered object is the current one.

**Collections.** Prefer the collection forms for lists. `db.live(rows)` verifies all of its new objects with one fetch; calling `db.live(row)` in a loop costs one fetch per call. A key that occurs more than once yields the same object at each position. An empty collection returns `[]` without touching the database.

**First use.** The first `live(…)` call on a database installs change tracking, with the costs described in <doc:ObservingChanges#Change-tracking-and-its-cost>. A database that has neither observers nor live objects has none.

## Identity and lifetime

Loom keeps one live object per record type and key for each ``Database``. Asking again returns the same instance, from any task and through any of the four forms, also when two tasks ask at the same moment:

```swift
let id = User.ID(rawValue: 7)
let first = try await db.live(User.self, id: id)
let second = try await db.live(User.self, id: id)
// first === second
```

- The key is the record type and the id. Two Swift types mapped to the same table have separate objects. Composite ids work like any other.
- Loom holds its objects weakly. An object lives as long as the application references it; when the last reference is gone it is released, and a later request creates a new instance from a fresh fetch.
- A live object holds its database strongly. A ``Database`` that is referenced only by live objects stays open until they are released or ``Database/close()`` is called.
- A deleted row does not remove its object. The object stays registered, marked deleted, until it is released.

After ``Database/close()``, existing live objects keep their last `value` and `isDeleted` and never change again. Every `live(…)` call on a closed database throws `LoomError.core(.databaseClosed)`, including a call that `close()` overtakes while it is in progress; such a call never returns an object that nothing refreshes.

## Refresh after commits

When a transaction commits, Loom marks the live objects it may have affected and reads them again in a *refresh pass*:

- **One batch.** A pass reads all affected objects of a type with one by-key statement (plus the statements of their relationships), all affected types inside one read transaction, and then applies every result in a single hop to the main actor. Objects changed by one commit change together, between two turns of the main actor.
- **After the commit, never before.** Nothing is refreshed until the outermost transaction has committed. A pass reads committed data only.
- **Coalesced.** At most one pass runs per database. Commits that land while it runs are served by a further round of the same pass. Each round reads the current state, so an object may skip intermediate states; it never goes back to an older one.
- **Silent when nothing changed.** A refreshed snapshot that equals the current `value` is not assigned, and `isDeleted` is assigned only when it flips. Objects that were read again because their table changed, but whose row is the same, notify nobody.
- **Rollbacks cost nothing.** A transaction that rolls back marks no object and runs no pass.

A refresh is asynchronous. Between the commit of a write and the refresh, `value` still holds the previous snapshot. Code that needs the written row immediately uses the value the write returned:

```swift
let id = User.ID(rawValue: 7)
guard let user = try await db.live(User.self, id: id) else { return }

let updated = try await db.update(User.self, id: id) { $0.name = .set("lovelace") }
print(updated.name)  // "lovelace", now
print(user.name)     // "lovelace" once the refresh has been applied
```

There is no ordering between a live object's refresh and the delivery of a ``ValueObservation`` for the same commit.

### Deletion and revival

When a refresh finds no row for an object's key, the object sets ``Live/isDeleted`` to `true` and keeps its last snapshot in ``Live/value``, so a view can keep showing the old data in a "deleted" style. If a later commit inserts a row with the same key while the object is still referenced, the object takes the new row and `isDeleted` returns to `false`.

### What triggers a refresh

A live object's value includes its relationships (`UserFile.file`, `UserFile.attributes`), so its type depends on the row's table and on the relationship tables.

| Entity | A commit refreshes its live objects when |
|---|---|
| Table whose key is the rowid (a single key written `Int`, `Int32` or `Int64`), with no relationship that reads the table itself | that row changed, or a relationship table changed, or more than 1 000 rows of the table changed in one transaction |
| Table whose key is the rowid, with a relationship back to its own table (`Node.children: [Node]`) | any row of the table changed, or a relationship table changed |
| Table with another key (`UUID`, text, composite) | any row of the table changed, or a relationship table changed |
| `WITHOUT ROWID` table | a relationship table changed; its own rows are not reported by SQLite, so otherwise only after `notifyChanges(tables:)` or a polling tick |
| Identified view | any base table of the view changed |

A change in a relationship table refreshes every live object of the parent type, not only the parents of the changed rows: a new `Attributes` row refreshes all live `UserFile` objects with one fetch, and those whose value is unchanged stay silent.

Refreshing "every object of the type" costs one by-key fetch over the type's live keys per such commit. Marking it costs a fixed amount of work inside the commit, whatever the number of live objects.

Two cases need ``Database/notifyChanges(tables:)``, as they do for observation:

- **`WITHOUT ROWID` tables**, whose writes SQLite does not report.
- **A row removed by a `REPLACE` conflict** (`INSERT OR REPLACE`, `REPLACE INTO`, `UPDATE OR REPLACE`, a constraint declared `ON CONFLICT REPLACE`) on a type with rowid precision. SQLite reports the replacing row only, so the object of the removed row keeps its last value with `isDeleted == false`. Types refreshed at table level notice the removal with that commit. Loom's own writes never generate `REPLACE`.

With ``DatabaseConfiguration/pollExternalChanges`` set, polling for other connections' commits runs while a live object exists, and a detected change refreshes every live object.

## Reading and observing

On the main actor, read properties directly. Both forms below are tracked by the Observation framework:

```swift
let id = User.ID(rawValue: 7)
guard let user = try await db.live(User.self, id: id) else { return }

let name = user.name          // dynamic member lookup
let snapshot = user.value     // the whole row, a Sendable struct
let gone = user.isDeleted
```

Observation is per object, not per property. A dynamic member read is a read of `value`, so a refresh that assigns a new snapshot notifies every reader of the object, including readers of properties that did not change. Reading ``Live/id`` or ``Live/database`` registers no access and never notifies.

Off the main actor, read through `value`. A `Live` reference is `Sendable` and can be passed anywhere, but the dynamic member form does not compile outside the main actor, because its key path cannot cross to it:

```swift
func currentSize(of file: UserFile.Live) async -> Int {
  await file.value.size
}
```

To hand data to another actor, copy `value`; it is a plain `Sendable` struct.

## Writing

A live object is never saved automatically and cannot be assigned to. Change the row through the database, or through a repository, and the commit refreshes the object:

```swift
let id = User.ID(rawValue: 7)
guard let user = try await db.live(User.self, id: id) else { return }

// Partial update: only the named columns are written.
_ = try await user.database.update(user.id) { $0.name = .set("lovelace") }

// Full-row update: copy the snapshot, edit the copy, write it.
var copy = user.value
copy.name = "ada lovelace"
_ = try await user.database.update(copy)

// Delete: the object becomes isDeleted.
_ = try await user.database.delete(User.self, id: user.id)
```

Prefer the patch form for edits that start from a live object. A full-row update writes every column from a snapshot that may be older than the row; a patch writes what the user changed. See <doc:WritingData> for both, and for optimistic locking with a version column.

## Live objects and transactions

A `live(…)` call may run inside `read {}`, `write {}` or `transaction {}`. Its fetch then joins that transaction and sees its uncommitted changes:

```swift
let user = try await db.write { db in
  let row = try await db.insert(User.Draft(name: "ada"))
  return try await db.live(User.self, id: row.id)
}
```

An object created this way starts from the transaction's own state. Loom reads it again as soon as the outermost transaction has ended:

- After a commit the snapshot is equal and nothing changes.
- After a rollback, of the whole transaction or of a nested one inside it, the object takes the committed row, or becomes ``Live/isDeleted`` when its row was never committed.

So a rolled-back state does not survive in a live object. Until that read has happened the object is *unverified*, and Loom controls who can get hold of it:

| Caller | Gets an unverified object |
|---|---|
| The call that created it (inside its transaction, or by seeding it from a row) | at once |
| Another `live(…)` call inside a transaction | at once, as it is; such a caller cannot wait, because the verifying read waits for the caller's own transaction |
| A `live(…)` call outside every transaction | only after it was verified: the call waits for the read and then returns the object with committed rows |

The third row is the guarantee: code outside a transaction never receives a live object that still holds another task's uncommitted rows or an unchecked seed. It behaves like any read issued while a transaction is open, which waits for the transaction to end.

An object that existed and was verified before a transaction began is not touched by that transaction's uncommitted writes. It changes after the commit.

The call that creates an object inside a transaction owns the consequences of sharing it early: an object handed to a view from inside a `write {}` body shows uncommitted rows until the transaction has ended and the object has been read again.

## Failures

### Errors thrown by live(…)

| Condition | Result |
|---|---|
| `db.live(T.self, id:)` for a key without a row | returns `nil` |
| `db.live(T.self, ids:)` with keys without rows | those keys are skipped |
| `db.live(row)` / `db.live(rows)` for a row that no longer exists | returns the object; the verification sets `isDeleted` |
| The database is closed, before or during the call | throws `LoomError.core(.databaseClosed)` |
| The creating fetch fails | throws that error unchanged (a `LoomError`, or a `DecodingError` from a JSON column); nothing is registered |
| The call waits for an unverified object and the refresh of its type fails | throws the error of that refresh |
| The call waits and its task is cancelled | throws `CancellationError` |

### Refresh failures

A refresh pass has no caller to throw to. It never crashes and never clears an object: on failure the affected objects keep their last value.

- **Busy or interrupted.** When the read fails because another connection held the database for longer than the busy timeout, or because ``Database/interrupt()`` hit its statement, the pass waits 100 ms and tries again, up to three times. Nothing is logged for a retry. If the fourth attempt in a row fails as well, the pass ends, and the objects that were waiting keep their last values until the next pass.
- **One type cannot be read.** Any other error from the fetch of one type, such as a row that no longer decodes after a schema change, an enum column with a raw value this build does not know, or a JSON column of another shape, stops the refresh of that type only. Its objects keep their last values, and the other types are refreshed as usual. Because one statement reads all affected objects of a type, one undecodable row stops the refresh of every object of its type.
- **Closing.** A pass that meets a closed database ends silently.

Nothing is retried on a timer beyond the three attempts. A failed refresh is tried again by the next pass, which the next relevant commit, the next `notifyChanges`, or the next `live(…)` call that registers or waits for an object starts; a new pass tries every type again.

In DEBUG builds a failure that leaves objects unrefreshed is logged once as a warning, `live refresh failed: …`, followed by the description of a Loom or LoomCore error, by the case and the length of the coding path of a `DecodingError`, or by the bare type name of any other error. The line never contains a column value. Release builds log nothing. See <doc:ErrorHandling> for the rules behind that.

## SwiftUI

A view obtains a live object from the environment's database and keeps it in `@State`. Because ``Live`` is `@Observable`, reading its properties in `body` is all it takes for the view to follow the row.

```swift
import SwiftUI

struct FileRow: View {
  @Environment(\.loomDatabase) private var db
  @State private var file: UserFile.Live?
  let id: UserFile.ID

  var body: some View {
    Group {
      if let file {
        Text("\(file.size) bytes")
          .opacity(file.isDeleted ? 0.3 : 1)
      } else {
        ProgressView()
      }
    }
    .task(id: id) {
      file = try? await db?.live(UserFile.self, id: id)
    }
  }
}
```

The body is evaluated again when a refresh changes the row and when a commit deletes it; a commit that leaves the row as it was evaluates nothing. Without a database in the environment (`loomDatabase` is `nil` until the app provides one) the view asks nobody and keeps no object.

``Live`` is `Identifiable` by its key, so a list of live objects works with `List` and `ForEach` directly. Pass the object to the row view; each row then depends on its own object and is re-evaluated alone when its row changes.

```swift
import SwiftUI

struct FileList: View {
  @Environment(\.loomDatabase) private var db
  @State private var files: [UserFile.Live] = []

  var body: some View {
    List(files) { file in
      FileCell(file: file)
    }
    .task {
      guard let db else { return }
      do {
        let rows = try await db.from(UserFile.self).order(\.size, .desc).fetch()
        files = try await db.live(rows)
      } catch {
        files = []
      }
    }
  }
}

struct FileCell: View {
  let file: UserFile.Live

  var body: some View {
    Text(file.file?.path ?? "")
      .strikethrough(file.isDeleted)
  }
}
```

An array of live objects is a fixed set of rows. Each element follows its own row, but the array does not grow when a matching row is inserted, and a deleted row stays in it, marked deleted. When membership and order must follow the database, use ``Fetch`` or observe the query, as described below.

Outside SwiftUI, track a live object with `withObservationTracking` and arm it again after each change:

```swift
import Observation

@MainActor
func render(_ file: UserFile.Live, show: @escaping @MainActor (String) -> Void) {
  withObservationTracking {
    show(file.isDeleted ? "deleted" : "\(file.size) bytes")
  } onChange: {
    Task { @MainActor in render(file, show: show) }
  }
}
```

## Choosing between live objects, @Fetch and plain values

| Need | Use |
|---|---|
| Read rows once, compute, pass between actors | plain values: `fetch`, `find` |
| A list whose membership and order follow the database | ``Fetch``, or `query.observe()` |
| One row in one view, by key | ``FetchOne``, or a live object |
| One row shown in several places that must agree, or held by a long-lived model object | a live object |
| A detail or edit screen for a row that may be deleted meanwhile | a live object (``Live/isDeleted``, last snapshot kept) |
| Work off the main actor | plain values, or a ``ValueObservation`` |
| Aggregates, joins, projections | `query.observe()` or ``Fetch``; live objects are whole identified rows only |

Points to weigh:

- **Identity.** Two `@FetchOne` wrappers for the same key are two subscriptions with two copies of the row. Two requests for a live object return one instance.
- **Main actor.** Live objects are read on the main actor. An observation can be consumed anywhere.
- **Granularity.** A live object refreshes when its table or a relationship table changes, by the table above; an observation refetches by its region. Neither is finer than a row, and for keys that are not the rowid both are table-level. Deduplication keeps unchanged values silent in both.
- **Cost per commit.** All affected live objects of a type are read with one statement. A list shown through ``Fetch`` is one query. One observation per list row is one query per row and is the shape to avoid.
- **Lists.** There is no live list type. A common combination is ``Fetch`` for the list and a live object for the detail screen of the selected row.

Live objects do not replace values. Fetched rows remain the default: they are `Sendable`, cost nothing after the fetch, and need no change tracking.
