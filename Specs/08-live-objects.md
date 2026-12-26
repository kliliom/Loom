# 08 — Live objects

## 1. Purpose

A live object is a `@MainActor`, `@Observable` reference type that holds the latest snapshot of one row and updates itself after every commit that touches that row. It gives SwiftUI and other observation-driven UI a stable identity per row without the thread-confinement traps of Core Data, SwiftData and Realm. Values remain the default; live objects are created explicitly.

## 2. Requirements

1. MUST: `Live<Entity>` is a `final class` isolated to `MainActor`, conforming to `Observable` and `Identifiable`, exposing `value: Entity`, `isDeleted: Bool`, `id: Entity.ID` and `database: Database`, and forwarding entity properties through dynamic member lookup.
2. MUST: for one `Database`, one `(entity type, id)` maps to at most one `Live` instance while any strong reference to it exists; a second request returns the same instance.
3. MUST: after a commit on the database that changes the row (or a row of a table its relationships were loaded from, the type's own table included), the instance's `value` is refreshed from the database with relationships loaded; after a commit that deletes the row, `isDeleted` becomes `true` and `value` keeps the last snapshot.
4. MUST: all live objects affected by one commit are refreshed by one batched fetch per entity type and applied in one `MainActor` hop.
5. MUST: a refresh that finds a row equal to the current `value` assigns nothing, so unchanged objects notify no observer.
6. MUST: live objects are never written through; mutation goes through `Database`/`Repository` writes and arrives back via refresh.
7. MUST: creation is `async` and allowed from any actor; property reads happen on `MainActor`.
8. MUST: the registry holds live objects weakly and never keeps them alive. A live object holds its database strongly and keeps it open.
9. MUST: closing the database freezes its live objects at their last value; nothing crashes and nothing changes afterwards.
10. MUST: views that are `Identified` (`02-identifiers.md` §6.13) get live objects like tables do, refreshed at table level.
11. SHOULD: a row deleted and later re-inserted with the same key revives the same live object (`isDeleted` returns to `false`) if it is still referenced.
12. SHOULD: refresh failures keep the last value and are logged in DEBUG; they do not crash and do not poison the registry. A failure that is likely to pass (a busy database, an interrupted statement) is retried without waiting for the next commit, and a type whose rows cannot be read does not stop the refresh of other types (§6.3 rule 16).
13. MUST: a live object does not keep a state that was never committed. An object created inside a transaction scope is read again once the outermost scope has ended, whether that scope committed or rolled back. Until then the object is unverified, and a `live(…)` call from outside every transaction scope MUST NOT return an unverified object that the call did not seed itself; it waits for the read (§6.10 rule 34). The limits are stated there: the holder of the object, callers inside a transaction scope, and a database that is closed or cannot be read.
14. MUST: creating live objects for a collection of rows or of ids costs a fixed number of actor hops and one batched `find(ids:)`, whatever the size of the collection. A wait for another call's object (§6.10 rule 34) comes on top and is one wait for the whole collection.
15. MUST: marking the objects of a type inside the commit hook costs a fixed amount of work when the whole type is affected, whatever the number of live objects (§6.3 rule 11).
16. MUST: no DEBUG log line of the registry contains a value read from a column (§6.3 rule 16, `11-errors.md` Requirement 7).

## 3. Public API

```swift
import LoomCore
import Observation

/// The latest snapshot of one row, refreshed after every commit that affects it.
///
/// Read properties through dynamic member lookup (`live.size`) or through `value`. Both are
/// tracked by the Observation framework, so SwiftUI views and `withObservationTracking`
/// re-evaluate when a refresh changes the row. There are no setters: write through the database
/// (`_ = try await live.database.update(live.id) { $0.size = .set(5) }`) and the commit refreshes
/// the object.
///
/// `value`, `isDeleted`, `id` and `database` are members of `Live` itself and win over entity
/// properties of the same name: for an entity with a `value` column, `live.value` is the
/// snapshot and `live.value.value` the column.
///
/// Off the main actor, read through `value`: `await live.value.size`. The dynamic member form
/// does not compile there, because a key path cannot cross to the main actor (§6.7 rule 26).
@Observable
@MainActor
@dynamicMemberLookup
public final class Live<Entity: Identified>: Identifiable {
  /// The most recent snapshot. After deletion, the last snapshot before the delete.
  public private(set) var value: Entity

  /// `true` once a commit deleted the row. Returns to `false` if a row with the same key is
  /// inserted again while this object is alive.
  public private(set) var isDeleted: Bool = false

  /// The key this object tracks. Never changes; reading it is not an observed access.
  public nonisolated let id: Entity.ID

  /// The database this object is refreshed from, held strongly: a database with a live object
  /// stays open until `close()` is called or the last such object is released.
  public nonisolated let database: Database

  /// Forwards reads to `value`.
  public subscript<V>(dynamicMember keyPath: KeyPath<Entity, V>) -> V { value[keyPath: keyPath] }

  init(value: Entity, database: Database)

  /// Applied by `LiveRegistry`. `nil` marks deletion; a snapshot equal to `value` assigns nothing.
  func apply(_ snapshot: Entity?)
}

extension Database {
  /// Returns the live object for `id`, creating it from a fresh fetch if none is registered.
  /// `nil` when no row with `id` exists.
  ///
  /// Called inside `read {}` or `write {}`, the fetch sees that transaction's uncommitted
  /// changes. The new object starts from them and is read again when the outermost scope has
  /// ended, so a rollback leaves it on the committed row, or deleted if there is none.
  ///
  /// Called outside a transaction for a key whose object another task created inside a
  /// transaction or seeded from a row, the call waits until that object has been read again
  /// and then returns it; this holds for every `live` form (§6.10 rule 34).
  @MainActor
  public func live<T: Identified>(_ type: T.Type, id: T.ID) async throws -> Live<T>?

  /// Returns the live object for `row.id`. If none is registered, a new one is seeded from `row`
  /// without waiting for a fetch and is verified against the database by the next refresh pass,
  /// which is scheduled at once. If one is registered it is returned unchanged.
  ///
  /// The verification costs one fetch per call. For a list use the collection form below,
  /// which verifies all of its rows with one.
  @MainActor
  public func live<T: Identified>(_ row: T) async throws -> Live<T>

  /// Live objects for `rows`, in input order: the registered object where one exists, otherwise
  /// a new one seeded from the row. All new objects are entered in one step and verified by one
  /// batched fetch. A key that occurs more than once yields the same object each time, seeded
  /// from its first row.
  ///
  /// ```swift
  /// let files = try await db.live(try await db.from(UserFile.self).fetch())
  /// ```
  @MainActor
  public func live<T: Identified>(_ rows: some Collection<T> & Sendable) async throws -> [Live<T>]

  /// Live objects for every id, in input order, skipping missing rows. One fetch for the ids
  /// that are not registered yet.
  @MainActor
  public func live<T: Identified>(
    _ type: T.Type, ids: some Collection<T.ID> & Sendable
  ) async throws -> [Live<T>]
}

// Generated by @Table / @View on Identified types (`01-models-and-macros.md` §4.1):
//   typealias Live = Loom.Live<Self>
```

The generated typealias lets user code write `UserFile.Live`. `Live` is `Identifiable` by its row's key, so `ForEach(lives)` and `List(lives)` work without an `id:` argument.

### 3.1 Registry (internal, behaviour normative)

```swift
/// Identity map of live objects for one `Database`. Created by the first `live(…)` call; its
/// initializer registers it with `getService(ChangeTracker.self)` (`07-observation.md` §3.4).
/// It overrides no hook and keeps no change buffer of its own.
@DatabaseActor
final class LiveRegistry: Database.Service, ChangeConsumer {
  /// Per-entity-type state, type-erased. `TypeState<T>` is the only subclass. Nested types do
  /// not inherit the enclosing type's actor, so the attribute is written on both.
  @DatabaseActor
  class AnyTypeState {
    /// `T.tableName`, in the schema's spelling once a region was united (`07` §6.14 rule 54).
    var table: String
    /// Union of the regions of every by-id fetch the registry ran for this type, each completed
    /// by `ChangeTracker.complete` (`07-observation.md` §6.13, §6.14).
    /// `nil` until the first one; `nil` matches every change.
    var region: DatabaseRegion?
    /// `true` once the relationship loads of a by-id fetch for this type read `table`
    /// (§6.8 rule 32). Never reset.
    var relationshipsReadOwnTable = false
    /// What the type's last fetch threw; `nil` after one that succeeded (§6.3 rule 16).
    var failure: (any Error)?
    /// Removes dead entries, then reports whether a live one is left.
    var hasLiveEntries: Bool { get }
    var hasDirty: Bool { get }
    /// Marks entries per §6.3 rule 11.
    func mark(for changes: CommittedChanges)
    /// Takes what is dirty, fetches those ids with `findRecordingRelationships` under
    /// `recordingReadRegion`, unites the region, and returns the closure that applies the
    /// snapshots on `MainActor`.
    func refresh(on database: Database) async throws -> @MainActor @Sendable () -> Void
    /// After the `MainActor` hop: marks the entries the hop applied a snapshot to as verified.
    func didApply()
    /// After a failure: puts back what `refresh` took.
    func restore()
  }

  @DatabaseActor
  final class TypeState<T: Identified>: AnyTypeState {
    struct Entry {
      weak var object: Live<T>?
      /// `false` from a registration with `fetchedAt: nil` until a pass has applied a row it
      /// read outside every transaction scope (§6.1 rule 2, §6.10 rule 34).
      var isVerified: Bool
    }
    var entries: [T.ID: Entry] = [:]
    /// rowid → id, maintained when `T.primaryKeyIsRowID`.
    var idsByRowID: [Int64: T.ID] = [:]
    /// Ids waiting for the next refresh pass.
    var dirty: Set<T.ID> = []
    /// Every entry waits for the next refresh pass. Set in place of filling `dirty` when a
    /// batch marks the whole type (§6.3 rule 11).
    var allDirty = false
  }

  private var types: [ObjectIdentifier: AnyTypeState] = [:]   // key: ObjectIdentifier(T.self)
  /// Incremented by every `databaseDidChange`. `register` compares it with the count its caller
  /// read before fetching, to notice a commit that landed in between.
  private(set) var changeCount: UInt64 = 0
  /// The running refresh pass; `nil` when none runs. Set when a pass is started (§6.3 rule 12).
  /// Cleared by the pass itself, in the actor step in which it decides to end (§6.3 rule 14),
  /// and by `shutdown()`.
  private var refreshTask: Task<Void, Never>?
  /// Callers suspended in `waitUntilVerified`; all are resumed after every iteration of a pass.
  private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

  /// The registered objects among `ids`, and which of them are unverified. An id without a
  /// live entry is absent from both.
  func lookup<T: Identified>(
    _ type: T.Type, ids: [T.ID]
  ) -> (objects: [T.ID: Live<T>], unverified: Set<T.ID>)
  /// Enters `objects` and returns the registered instance per id: the object itself, or an
  /// instance that was registered first. `unverified` holds the ids for which such an earlier
  /// instance was returned and is unverified. An entered object is unverified when `fetchedAt`
  /// is `nil` (the object was seeded, or its fetch ran inside a transaction scope), and dirty
  /// when `fetchedAt` is `nil` or differs from `changeCount`. One call schedules at most one
  /// refresh pass, for all of its objects.
  func register<T: Identified>(
    _ objects: [Live<T>], fetchedAt changeCount: UInt64?
  ) -> (objects: [T.ID: Live<T>], unverified: Set<T.ID>)
  /// Suspends until no live entry among `ids` is unverified. Starts a pass when none is
  /// running. Throws what the type's fetch threw, `LoomError.core(.databaseClosed)` after
  /// `shutdown()`, or `CancellationError` (§6.10 rule 34).
  func waitUntilVerified<T: Identified>(_ type: T.Type, ids: Set<T.ID>) async throws
  /// Completes both regions, unites `region` into the type's region, and sets
  /// `relationshipsReadOwnTable` when `relationships` names the type's table.
  func unite<T: Identified>(
    _ region: DatabaseRegion, relationships: DatabaseRegion, for type: T.Type,
    on database: Database
  ) async throws

  func databaseDidChange(_ changes: CommittedChanges)
  var isActive: Bool { get }          // some type has a live entry
  override func shutdown()
}
```

### 3.2 The part of the declaration that Phase 1 delivers

The expansion of every `Identified` model names `Loom.Live` (§4), so the module has to declare the type in the phase that delivers `@Table` and `@View` (`13-roadmap.md` Phase 1), five phases before the registry (Phase 6). Phase 1 delivers these members of §3, and nothing else of this spec:

- the class declaration with its three attributes and its conformance: `@Observable @MainActor @dynamicMemberLookup public final class Live<Entity: Identified>: Identifiable`;
- the four stored properties `value`, `isDeleted`, `id` and `database`, with the access levels and the `nonisolated` of §3;
- `subscript(dynamicMember:)`;
- the internal `init(value:database:)`, which stores `value`, `value.id` as `id`, and `database`;
- the internal `apply(_:)`, with the comparison of §6.5 rule 21.

Phase 1 delivers neither `LiveRegistry` (§3.1) nor the four `Database.live(…)` functions, and nothing in Loom calls `init` or `apply` before Phase 6. Until then `UserFile.Live` can be named, as the type of a property or of a parameter, and no object of it can be obtained. Phase 6 adds the registry and the entry points and changes none of the members above.

The five items need `Database` from LoomCore 1.0.1, the Observation framework, and `Identified` with its `Equatable` and `Sendable` requirements; they need nothing of `12-loomcore-changes.md`. Built on their own in Swift 6 language mode (Swift 6.4.2) against LoomCore 1.0.1 and stand-ins for `Record` and `Identified`, together with a model that declares `typealias Live = <module>.Live<UserFile>`, they compile without a warning, and `apply` behaves as §6.5 rule 21 says.

## 4. Macro expansion

`@Table` and `@View` on an `Identified` type add `typealias Live = Loom.Live<Self>` (shown in `01` §4.1). Nothing else. The alias is why `Loom.Live` has to exist from the first phase on (§3.2): without the type, a model that the macro expanded does not compile (`no type named 'Live' in module 'Loom'`).

## 5. Generated SQL

None of its own. A refresh pass runs the statements of `find(ids:)` from `02-identifiers.md` §6.7 for each entity type with affected objects, plus the relationship batches of `05-relationships.md`, inside one deferred transaction (normalised form). It runs them through `findRecordingRelationships` (`07-observation.md` §3.4), which changes how the reads are recorded and not what is executed. The table-list read of `07-observation.md` §6.13 rule 53 joins the first such transaction of a database and is not shown:

```sql
BEGIN DEFERRED TRANSACTION
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"
  FROM "user_file" WHERE "user_file"."id" IN (?, ?, ?, ?)
SELECT <File.selectList> FROM "file" WHERE "file"."id" IN (?, ?)
SELECT <Attributes.selectList> FROM "attributes" WHERE "attributes"."user_file_id" IN (?, ?, ?, ?) ORDER BY "attributes"."id"
COMMIT TRANSACTION
```

## 6. Semantics and edge cases

### 6.1 Creation

1. `db.live(T.self, id:)` hops to `DatabaseActor`, reads `isInTransaction`, and asks the registry for the entry (`lookup`). A live entry is returned at once, without a fetch, with one exception: when the entry is unverified and the caller is outside every transaction scope, the call first waits until a refresh pass has verified it (rule 34), and looks again. Without a live entry the call reads `changeCount` and fetches the row by id with relationships loaded, through `findRecordingRelationships` (`07-observation.md` §3.4) under `recordingReadRegion`, inside one `read {}`, which joins the caller's transaction when there is one. Still inside it, `unite` adds the recorded region, completed as `07` §6.13 and §6.14 say, to the type's region, and notes whether the relationship loads read the type's own table (rule 32). `nil` → the call returns `nil`. Otherwise it returns to `MainActor`, constructs `Live(value:database:)`, and hops back to `register` it: with the `changeCount` it read, or with `fetchedAt: nil` when the fetch ran inside a transaction scope (rule 27).
2. `register` settles races and staleness under `DatabaseActor`. If another task registered the same key meanwhile and that instance is alive, it is returned and the new instance is discarded; identity therefore holds under concurrent creation. Otherwise the new instance is entered. It is marked dirty, and a refresh pass is scheduled, in two cases: `fetchedAt` is `nil`, or `changeCount` moved since the caller read it — a commit landed after the fetch. Either way the object cannot stay on a state the database does not have. An entry is *verified* when the rows its object holds were read outside every transaction scope, and were therefore committed when they were read. `register` enters an object as verified when `fetchedAt` is a count and as unverified when it is `nil`. An unverified entry is always dirty, and the pass that reads it makes it verified (rule 13). `register` also reports for which ids it returned an instance that was registered before the call and is unverified; a caller outside every transaction scope waits for those before it returns them (rule 34).
3. `db.live(row)` skips the fetch. A registered instance is returned unchanged; the registry keeps it current and `row` is not applied to it. If that instance is unverified and the caller is outside every transaction scope, the call waits for its verification first (rule 34). Otherwise the row seeds a new object, which `register` enters unverified and dirty: the caller gets the object immediately, and the refresh pass that follows replaces a stale seed, marks a seed whose row no longer exists as deleted, and records the type's region. The caller's own seed is returned without waiting; that is what the row form is for. Each call costs up to one iteration of a pass — one deferred transaction with a by-id fetch for a single id — which is about what `live(T.self, id:)` costs. Calls in a loop are not batched: the pass starts with the first registration and takes whatever is dirty, while the loop needs `MainActor` to construct its next object, so the two alternate and each iteration finds one id. Lists use the collection form of rule 4.
4. The collection forms do a fixed amount of work per call. `live(T.self, ids:)` looks every id up in one hop, fetches the missing ones with one by-id fetch in the same hop, constructs the missing objects on `MainActor`, enters them with one `register` call, and returns the objects in input order without the ids that have no row. `live(rows)` does the same without the fetch: one hop looks every `row.id` up, the objects for the keys that are not registered are constructed from their rows on `MainActor`, one `register` call enters them all as dirty, and the one pass it schedules verifies them with one by-id fetch. Both keep input order. A key that occurs more than once yields the same object at each position; for `live(rows)` the first row with that key is the seed. Where rule 34 makes a call wait, it waits once per hop, for all the instances concerned together.
5. Creating the registry creates `ChangeTracker` and with it LoomCore's change tracking (`07` §6.1 rule 2). On a closed database tracking cannot be installed; the registry detects it (`isChangeTrackingInstalled` is `false` right after the tracker was requested), the call removes the two services it has just created (`shutdownService`), so that a closed database keeps no registry, and throws `LoomError.core(.databaseClosed)`. Every `live(…)` call on a closed database ends that way.

    A `live(…)` call reaches `DatabaseActor` more than once: for the lookup and the fetch, and again for `register`, with the step on `MainActor` that constructs the objects in between. No hop keeps the registry it found for the next one. Each hop resolves the registry again, with `service(LiveRegistry.self)` and, when there is none, with `getService` and the test above. A `close()` that ran between two hops is therefore found by the later one: `shutdown()` removed the registry the earlier hop used (rule 9), the registry the later hop creates meets a closed database, and the call throws `LoomError.core(.databaseClosed)`. The objects the call had constructed are discarded, nothing is registered, and no service stays behind. A hop that kept the earlier reference would enter its objects into a registry that `shutdown()` has cleared and that no batch reaches any more, and the caller would get an object that never changes, without an error. A call that waits (rule 34) is covered by rule 9: `shutdown()` resumes it with the same error.

### 6.2 Identity and lifetime

6. The registry key is the entity type and the id (`ObjectIdentifier(T.self)`, then `T.ID`). Composite ids are `Hashable` (`02` §6.6) and work unchanged. Two Swift types mapped to the same table have separate live objects.
7. Entries hold the object weakly. When the last strong reference goes away the object deinitialises; its entry is removed the next time the registry walks that type's entries (a refresh that takes every entry, `isActive`), by a `lookup` that hits it, or by `register` once the type's entry count has doubled since its last purge. A dead entry costs one dictionary slot until then.
8. A live object holds its `Database` strongly; the database holds the registry; the registry holds objects weakly. There is no cycle, and a database referenced only by live objects stays open. `ValueObservation` behaves the same way (`10-database-and-configuration.md` §6.8).
9. `close()` calls `shutdown()`, and so does LoomCore when it closes the connection itself after a failed rollback (`12` §6.5 rule 28). `shutdown()` cancels the refresh task, clears the registry, and resumes every caller that waits for a verification by throwing `LoomError.core(.databaseClosed)` (rule 34). Existing live objects keep their last `value` and `isDeleted` and never change again; no `MainActor` hop is made. A `live(…)` call after `close()` throws (rule 5).

### 6.3 Refresh on commit

10. The registry receives each committed batch from `ChangeTracker` through `databaseDidChange(_:)` (`07` §6.3 rule 13), together with `notifyChanges` and polling batches (`07` §6.8). It increments `changeCount` and lets every type state mark its entries.
11. Marking, for a type `T` with table `t` and region `R`:
    - `R == nil`, or `changes.everything`: every entry.
    - `changes.rows(in: t) == .all`: every entry.
    - `changes.rows(in: t) == .rows(s)`: when `T.primaryKeyIsRowID` and no relationship load of the type has read `t` (rule 32), the entries `idsByRowID[r]` for `r` in `s`; otherwise every entry.
    - some other table of `R` has changes: every entry. This is how a change in `attributes` reaches `UserFile` objects, and how a change in a base table reaches the objects of a view, whose own name never appears in a batch.

    `t` is `T.tableName` in the schema's spelling (`07` §6.14 rule 54), like the names in `R` and in the batch. "Every entry" sets the type's `allDirty` flag and touches no entry, so the cost inside the commit hook is fixed per type, whatever the number of live objects (Requirement 15). Only the rowid case inserts ids, one for each changed row that has a live object.
12. If anything is dirty and no refresh pass is running, one is started as a detached task (`07` §6.1 rule 4). It waits at LoomCore's gate until the committing scope has closed, like an observation refetch.
13. A pass loops while any type has something dirty, not counting the types rule 16 has left out of the pass. One iteration opens one deferred transaction (`database.read`), and for each such type takes what is dirty — the ids in `dirty`, or every live id when `allDirty` is set — clears both, and fetches those ids with `findRecordingRelationships` under `recordingReadRegion`. The region of that scope holds the reads of the row statement and, because the reads of a nested scope are also part of every enclosing scope's region (`12` §6.3 rule 23), those of the relationship loads, which `findRecordingRelationships` returns once more on their own. `unite` then adds the region, after `ChangeTracker.complete` completed it (`07` §6.13 rule 52; this is how a write to an FTS5 table reaches the objects of a view that reads it), and notes whether the relationship loads read the type's own table (rule 32). The iteration then makes one `MainActor` hop that applies every result: found ids get `apply(row)`, missing ids get `apply(nil)`. Back on `DatabaseActor` it marks as verified every entry whose object the hop applied a snapshot to, and resumes the callers that wait for a verification (rule 34). The pass runs in a detached task and so outside every transaction scope: what it reads is committed.
14. Coalescing: marks that arrive while an iteration runs accumulate and are served by the next iteration of the same pass. There is at most one pass per database. Each iteration reads the current state, so intermediate states may be skipped (same rule as `07` §6.3 rule 18), and values are applied in the order they were read. A pass ends itself, and it does so in one step: the test that finds nothing left to fetch (no type has anything dirty, not counting the types rule 16 has left out) and the clearing of `refreshTask` belong to the synchronous step on `DatabaseActor` in which the last iteration resumed the waiting callers (rule 13), and no suspension point lies between them. The fourth failure of rule 16 ends a pass in the same way. A mark or a registration therefore arrives either before that step, and the running pass serves it, or after it, when it finds no pass running and starts one (rule 12); nothing stays dirty without a pass. A caller that the step resumed runs after it and, when it looks again, finds its entries verified or no pass running, in which case it starts one (rule 34). A pass that suspended between its last test and the clearing would strand whatever arrived in between until something else started a pass. Measured on a stand-in registry on LoomCore, with a seed registered while a pass was ending: the seed was still stale and unverified, with no pass running, in 275 and in 277 of 400 runs when the pass suspended once at that point, and in 0 of 400 when it did not.
15. The type's region is a union and never shrinks. A single fetch may not touch every relationship table (a batch for `file` is skipped when no fetched row has a `fileID`); replacing the region by that fetch's would make later changes to `file` invisible for other objects of the type. A stale table in the union after a schema change costs an unnecessary refresh at worst. `relationshipsReadOwnTable` follows the same rule: once set it stays set (rule 32).
16. **Failures.** The types of an iteration are fetched one after another inside its transaction, and a failure is handled by its cause.
    - *The connection is the cause*: `LoomORMError.isBusy(error)` is `true` (`11-errors.md` §3; another connection held the file for longer than `busyTimeout`), or the error is a `LoomError` whose `sqlite` is `.interrupt` while the pass's own task is not cancelled (`Database.interrupt()` is not targeted and hit the pass's statement), or the iteration's own `BEGIN` or `COMMIT` failed with an error that is not one of the third case. The iteration is abandoned: every type it had taken gets back what it gave, the ids into `dirty` and `allDirty` if it was set, and nothing is applied. The pass sleeps 100 ms and runs the iteration again. After three such failures in a row the fourth ends the pass: every type that still has something dirty keeps it and is left out with that error, as in the next case, which leaves the pass nothing to do.
    - *The type is the cause*: any other error from one type's fetch — a LoomCore decoding error after a schema change, an enum column that holds a raw value this build does not know, a `DecodingError` from a JSON column (`11-errors.md` §6.3). That type gets back what it gave, its objects stay at their last value, and it is left out for the rest of the pass, so that the pass does not spin on it. The other types of the iteration are fetched and applied as usual. One row that cannot be decoded stops the refresh of every object of its type, since one statement fetches them, and of no object of another type.
    - *The database is closing*: `CancellationError`, or `LoomError.core(.databaseClosed)`. The pass ends; `shutdown()` clears the registry (rule 9). Nothing is logged.

    In DEBUG builds a failure that leaves types out is logged once, through `os.Logger` and LoomCore's `breakOnWarning()`, as `11-errors.md` §6.10 prescribes for a warning about an error. The line is `live refresh failed: ` followed by the error's `description` when the error is a `LoomError` or a `LoomORMError`, neither of which holds a column value (`12` §6.10 rule 50); by its case and the number of components of its coding path, never the path itself, when it is Foundation's `DecodingError` or `EncodingError`, rendered as `11-errors.md` §3 renders them: `DecodingError.dataCorrupted (coding path: 2 components)`, `EncodingError.invalidValue (coding path: 1 component)`, `(coding path: 0 components)` for an empty path, and the type name alone for a case this build does not know; and by the error's type name and nothing else for any other error. The path is left out because for a dictionary-typed JSON column a path component is a dictionary key, which is stored data, and a `CodingKey` does not say whether it is a property name or a dictionary key. `String(describing:)` is never applied to a foreign error, whose text can quote a stored value. A retry is not logged. Callers that wait for the verification of an object of a type left out are resumed with the error (rule 34). The next batch of any kind starts a new pass, and so does the next `live(…)` call that registers an object or has to wait; a new pass tries every type again. There is no timer beyond the three retries.

### 6.4 Deletion and revival

17. A missing id in a refresh result sets `isDeleted = true`; `value` keeps the last snapshot so UI can show the old data in a "deleted" state.
18. If a later commit inserts a row with the same key and the object is still alive, the refresh finds the row and sets `isDeleted = false` with the new value. The insert is in the commit's batch for the table, so the entry is marked by rule 11 (for rowid keys, the new row has the same rowid because the rowid is the key).
19. A live object is never removed from the registry because of deletion; only deallocation removes it.

### 6.5 Observation semantics

20. `value` and `isDeleted` are `@Observable` stored properties. Dynamic member reads go through `value`, so any tracked read of `live.size` registers an access to `value`. A refresh that assigns a new `value` therefore notifies every reader, including readers of properties that did not change. Per-field granularity would require the macro to generate a class per entity; it was rejected for 1.0 (§12 Q1).
21. The Observation framework compares nothing: every assignment notifies. `apply` therefore compares first. `Record` refines `Equatable`, and `apply` assigns `value` only when the snapshot differs and `isDeleted` only when it flips. Objects that were refreshed because their table changed, but whose row is the same, notify nobody.
22. `id` and `database` are `let` constants: reading them registers no access and never notifies.
23. Ordering relative to `ValueObservation`: both are driven by the same batch; the registry's pass and an observation's refetch run as independent tasks after the commit. No ordering between them is guaranteed.

### 6.6 Writes

24. There are no setters. Write through the database or a repository: `_ = try await live.database.update(live.id) { $0.size = .set(5) }` for a partial update (the call returns the updated row, and Loom's write methods are not `@discardableResult`, `04` §12 Q8), or copy the snapshot, edit it and pass it to `update(_:)` for a full-row one (`04-writes.md` §3.2).
25. Between the write's commit and the refresh landing, `live.value` is stale. Code that needs the written value immediately uses the value returned by the write.

### 6.7 Actors

26. `Live` is `@MainActor`; `value`, `isDeleted` and dynamic members are read on `MainActor`. `id` and `database` are `nonisolated` and readable anywhere. Passing data to another actor means copying `value` (a `Sendable` struct); the `Live` reference itself is `Sendable` and may be passed around, it just cannot be read elsewhere without `await`. Code on another actor reads through `value`: `await live.value.size`. The dynamic member form does not compile there in Swift 6 mode, because the key path would have to cross to the main actor: for a `Live<User>` read as `await live.name` Swift 6.4.2 reports `non-Sendable type 'KeyPath<User, String>' cannot be sent into main actor-isolated context in call to subscript 'subscript(dynamicMember:)'`.
27. Creation from a non-main context is fine: `db.live(...)` is `@MainActor async` and the hop is implicit. Called inside `read {}` / `write {}`, the creating fetch joins that transaction, because the transaction scope follows the task across the hops, and the new object starts from that transaction's uncommitted state. Every object created this way is registered unverified and dirty (`fetchedAt: nil`, rules 1, 2 and 4). Its refresh pass waits at the gate until the outermost scope has ended and then reads what the database holds. After a commit the snapshot is equal and nothing is assigned. After a rollback — of the whole transaction, or of a nested scope inside a transaction that commits — the object takes the committed row, or becomes `isDeleted` when the row was never committed. Without this step a rolled-back scope would leave the object on a state the database never had: a rollback produces no batch (`07` §6.2 rules 8 and 9), `changeCount` does not move, and nothing would mark the entry. An object that was registered and verified before the transaction began is not affected by its uncommitted writes at all; `lookup` returns it as it is, and it changes after the commit (rule 25). Rule 34 says who can see an unverified object before its pass has run.
28. The registry runs on `DatabaseActor`. It stores weak references to `MainActor` objects and never reads their state; `apply` runs on `MainActor`.

### 6.8 Keys, views and precision

| Entity | A commit refreshes its live objects when |
|---|---|
| Table whose key Loom treats as the rowid (`primaryKeyIsRowID`: an integer key written `Int`, `Int32` or `Int64`, `02` §6.4), no relationship of which reads the table itself | that row changed, or more than `ChangeBuffer.rowLimit` rows of the table changed in one transaction, or a relationship table changed |
| Table whose key is the rowid, with a relationship that reads the table itself (`Node.children: [Node]`) | any row of the table changed, or a relationship table changed (rule 32) |
| Rowid table with another key (`UUID`, text, composite, or an integer key the macro cannot see, `02` §6.4 rule 6) | any row of the table changed, or a relationship table changed |
| `WITHOUT ROWID` table | a relationship table changed; its own rows are not reported, so otherwise only `notifyChanges` or a polling batch refreshes it (rule 31) |
| Identified view | any base table of the view changed |
| A row that a `REPLACE` conflict removed, whatever its entity | with that commit where the type is refreshed at table level; not at all where rowid precision applies (first row), until `notifyChanges` or a batch that marks the whole type (rule 33) |

29. Table-level refresh costs one by-id fetch over the type's live ids per commit that touches the table, and one flag to mark it (rule 11); rule 21 keeps unchanged objects silent. Narrowing non-rowid keys through the hidden rowid is on the roadmap (`07` §12 Q5).
30. A view's key is declared, not enforced (`02` §6.13). When the view yields no row for an id the object is marked deleted; when it yields several, `find(ids:)` keeps the first (`02` §6.13 rule 2).
31. `WITHOUT ROWID` tables report no changes (`07` §6.7); their live objects refresh only after `notifyChanges` or a polling batch.
32. **Relationships that read the type's own table.** The rowid lookup of rule 11 is sound only while an object's value depends on no other row of its table. A to-many from a type to itself breaks that: `Node.children: [Node]` (`05-relationships.md` §6.3 rule 8) loads the children of node 1 from `node`, and a commit that changes child 5 reports rowid 5, for which `idsByRowID` has no entry, so the object of node 1 would keep its old children for good (measured against the update hook's output for an update, an insert and a delete of a child). Every by-id fetch of the registry therefore goes through `findRecordingRelationships` (`07-observation.md` §3.4, §6.9 rule 34), which records the relationship loads apart from the row statement, and `unite` sets the type's `relationshipsReadOwnTable` when that region names the type's table. It does so whether the table is read directly, through a view that is the target of a to-one, or through another record type mapped to the same table. From then on a change to any row of the table marks every entry (rule 11). The flag is never reset. Before it is set the lookup is safe: an object whose relationship statements did not run, because its row was missing or had no key to follow, depends on its own row only, and the commit that changes that reports the row itself.
33. **Rows removed without a report.** SQLite does not report a row that a `REPLACE` conflict removes (`07` §6.7): not for `INSERT OR REPLACE` and `REPLACE INTO`, not for `UPDATE OR REPLACE`, not for a plain `INSERT` or `UPDATE` on a table with a constraint declared `ON CONFLICT REPLACE`, and not when the removed row is a foreign-key parent (measured). It reports the replacing row. A type refreshed at table level is covered by that report: every entry is marked, and the object of the removed row becomes `isDeleted` in the same pass. A type with rowid precision is not: the batch names the rowid of the replacing row only, and the object of the removed row keeps its last value with `isDeleted == false` until something marks the whole type. Loom generates none of these statements (`04-writes.md` §6.6). After raw SQL of this kind, and on a hand-written schema with such a clause, call `notifyChanges(tables:)` for the table.

### 6.9 SwiftUI and UIKit

```swift
struct FileRow: View {
  @Environment(\.loomDatabase) private var db
  @State private var file: UserFile.Live?
  let id: UserFile.ID

  var body: some View {
    Group {
      if let file {
        Text("\(file.size) bytes").opacity(file.isDeleted ? 0.3 : 1)
      } else {
        ProgressView()
      }
    }
    .task(id: id) { file = try? await db?.live(UserFile.self, id: id) }
  }
}
```

UIKit: `withObservationTracking({ _ = live.size }, onChange: { Task { @MainActor in render() } })`, re-arming inside `render()`.

### 6.10 Unverified objects

34. An entry is unverified from the moment `register` enters it with `fetchedAt: nil` — a seed, or a fetch that ran inside a transaction scope — until a pass has applied a row it read outside every transaction scope (rules 2 and 13). During that time the object can hold values that are not committed yet, or never will be. The identity map must not hand such an object to code that would otherwise have waited at the gate for the transaction to end (`10-database-and-configuration.md` §6.3); a task could read rolled-back values from it and write them back with a full-row `update(_:)`. Who gets the object while it is unverified:
    - *The call that created it.* It asked for the object inside its own transaction, or supplied the seed itself, and gets it at once. What it does with the reference is its own business: an object handed to a view inside a `write {}` body shows uncommitted rows until the pass has run.
    - *Callers inside a transaction scope.* `live(…)` returns the registered object as it is. Such a caller cannot wait, because the pass that would verify the object waits at the gate for the caller's own scope. In the common case the caller is inside the very transaction whose rows the object holds. In the other case, a transaction that began after the creating one ended and before the pass ran, it can see rows of a transaction that rolled back.
    - *Nobody else.* A `live(…)` call from outside every transaction scope does not return an unverified object that it did not seed in that same call. It calls `waitUntilVerified`, which starts a pass if none is running, suspends until an iteration has finished, and looks again, until the entries it asked for are verified or their objects are gone. The pass waits at the gate until the transaction that created the object has ended (rule 12), so the caller gets the object with committed rows, like any read that was issued while the transaction was open. This holds for all four forms, and for an instance that `register` returns in place of the caller's own (rule 2).

    The wait ends without the object in three cases. When the fetch of the object's type fails (rule 16), the call throws that error. When the database is closed, it throws `LoomError.core(.databaseClosed)`. When the calling task is cancelled, it throws `CancellationError`. An entry whose verification failed stays unverified and dirty; the next call waits again and thereby starts a new pass.

    Measured with stand-ins for the hooks of `12`, on LoomCore's gate: task A updates a row inside `write {}`, creates its object and holds the scope open; task B asks for the same key from outside. In 100 of 100 runs B returned after A's scope had ended, and in the 50 runs in which A rolled back B read the committed value.

## 7. Safety defaults

- Live objects are read-only; no accidental writes.
- One instance per key; no duplicate objects drifting apart.
- Weak registry; no leaks through the database.
- A seeded object is verified against the database without being asked.
- An object created inside a transaction is read again after the transaction has ended; a state that was rolled back does not survive in it.
- A `live(…)` call from outside a transaction never returns an object that still holds another call's uncommitted rows or unverified seed; it waits for the read.
- Unchanged rows notify nobody.
- Refresh errors never crash; last value wins. A busy or interrupted refresh is retried; a type that cannot be read does not stop the others.
- No log line of the registry holds a column value.
- Main-actor isolation enforced by the compiler; no "accessed from wrong thread" run-time crash.
- Change tracking is installed only once something is observed or made live (`07` Requirement 20).
- A `live(…)` call that `close()` overtakes throws; it never returns an object that nothing refreshes (§6.1 rule 5).

## 8. Errors

| Condition | Behaviour |
|---|---|
| `live(T.self, id:)` on a missing row | returns `nil` |
| `live(row)` or `live(rows)` for a row that no longer exists | returns the object; the verification pass sets `isDeleted` |
| `live(…)` inside a transaction that rolls back | returns the object with the uncommitted state; the pass after the scope sets the committed row, or `isDeleted` |
| `live(…)` outside a transaction, for a key registered unverified by another call | waits for the pass and returns the verified object; throws the error of the type's fetch if it fails, `LoomError.core(.databaseClosed)` if the database is closed meanwhile, `CancellationError` if the caller is cancelled |
| any `live(…)` call on a closed database | throws `LoomError.core(.databaseClosed)` |
| the creating fetch of `live(T.self, id:)` / `live(T.self, ids:)` throws | the error propagates unchanged (`LoomError`, or `DecodingError` from a JSON column, `11-errors.md` §6.3); nothing is registered |
| refresh fails because the database is busy or a statement was interrupted | retried up to three times, 100 ms apart; not logged |
| refresh of one type throws anything else | logged in DEBUG without any column value (§6.3 rule 16); that type's objects keep their last value; other types refresh; tried again by the next pass |
| a busy or interrupted refresh fails a fourth time in a row | the pass ends and is logged once in DEBUG; every type that still has something dirty keeps its last values; tried again by the next pass |
| a row removed by a `REPLACE` conflict, type with rowid precision | not noticed; call `notifyChanges` (§6.8 rule 33) |
| `WITHOUT ROWID` table | refreshes only through `notifyChanges` / polling |
| database closed while objects are alive, by `close()` or by LoomCore after a failed rollback | objects freeze at their last value |
| `close()` runs between the hops of a `live(…)` call | the call throws `LoomError.core(.databaseClosed)`; the objects it constructed are discarded and no service stays registered (§6.1 rule 5) |

## 9. Interaction with other specs

- `01-models-and-macros.md`: the `Live` typealias in the expansion of every `Identified` model, which is why Phase 1 delivers the declaration (§3.2); `Equatable` on records.
- `02-identifiers.md`: `find(ids:)`, `primaryKeyIsRowID`, `rowID(of:)`, composite ids, identified views (§6.13).
- `04-writes.md`: the write paths that replace setters.
- `05-relationships.md`: refresh loads relationships; relationship tables are in the type's region. A relationship that reads the type's own table, such as a to-many from a type to itself (`05` §6.3 rule 8), turns rowid precision off for the type (§6.8 rule 32).
- `06-repositories.md`: `live(id)`, `live(ids:)`. The row forms `live(_ row:)` and `live(_ rows:)` are called on the database.
- `07-observation.md`: `ChangeTracker`, `ChangeConsumer`, `CommittedChanges`, the detached-task rule, `notifyChanges`, polling, the completion of regions with shadow tables and with the schema's spelling of names (§6.13, §6.14), `findRecordingRelationships` (§3.4), a commit that fails after its hook (§6.3 rule 19), and ownership (§6.15).
- `10-database-and-configuration.md`: `close()` semantics, environment value.
- `11-errors.md` §6.3: the errors a creating fetch or a refresh can meet. §3: `LoomORMError.isBusy(_:)`, used by rule 16. §6.10 and Requirement 7: the text of the refresh warning.
- `12-loomcore-changes.md`: change tracking (§3.1), `recordingReadRegion` (§3.2) and its nested scopes (§6.3 rule 23), `isInTransaction` (§3.8, read by rule 1), service shutdown (§3.10, §6.5 rule 28), messages without stored values (§6.10 rule 50), and `recordingExecutedSQL(allTasks:)` (§3.15), with which §11 reads the statements of a pass.
- `13-roadmap.md`: Phase 1 delivers the part of the declaration that §3.2 lists; Phase 6 delivers the registry, the entry points and the tests of §11 other than `LiveDeclarationTests`.

## 10. Prior art and rationale

- **Core Data** `NSManagedObject`: context-bound, faulting, identity map per context. Loom keeps the identity map and per-row identity, drops faulting (values are fully loaded) and context confinement (one `MainActor` home).
- **SwiftData** `@Model`: observable live classes bound to a `ModelContext`; `@Query` on the main thread; `ModelActor` deadlocks reported. Loom's objects are main-actor by construction and never write through.
- **Realm** `Object`: live, auto-updating, thread-confined, invalidated after deletion (access crashes). Loom keeps the last value and exposes `isDeleted` instead; `freeze()` is replaced by copying `value`.
- **MikroORM / EF Core** identity maps: must be scoped or they leak. Loom's map is weak and per database.
- **GRDB** advises against one observation per list row; `Live` batches every affected object into one fetch per type per commit.
- **RelationalSwift** `observe(row:)`: an `AsyncStream<T?>` per row, re-fetching by key; the batching and identity map are new.

Why a region per type and not per object: every object of a type is fetched by the same statements, so their regions are the same set of tables. Keeping one region per type, and one flag for "every entry", makes marking O(types × changed tables) plus one lookup per changed rowid of a rowid-precise type, independent of the number of live objects. The refresh that follows is not independent of it: a type marked as a whole is fetched with one statement over all its live ids.

Why a live object keeps its database open: the alternative, a weak reference, turns "the app dropped its last `Database` variable" into live objects that silently stop updating. An explicit `close()` is the only way to end refreshes.

Why every object created inside a transaction is read again, and not only those of scopes that roll back: telling the two apart needs the registry to follow scope boundaries (which entries were created at which savepoint depth, and which of the tracker's rollback callbacks concerns them), and the registry deliberately overrides no hook. The unconditional re-read costs one batched fetch per transaction that created live objects and assigns nothing when the scope committed.

Why a collection form and not batching of single calls: a single call cannot know that another follows. Delaying the pass to collect more registrations would delay the verification of every seeded object by a guess. The caller knows it has a list, so it says so.

Why an outside caller waits for the pass and does not read the row itself: a caller that fetched the row and applied it would be a second writer of `value` beside the pass, and two writers can apply their snapshots in the opposite order to the one in which they read them. With the pass as the only writer, values are applied in the order they were read (rule 14). The price is that the caller's `live(…)` can throw an error of a fetch it did not issue.

Why failures are sorted by cause: a busy file or an interrupted statement says nothing about the rows, and the next attempt is likely to succeed, so waiting for the next commit would leave objects stale for no reason, objects created in a rolled-back transaction among them (Requirement 13). A row that cannot be decoded will fail again on every attempt; retrying it helps nobody, and letting it end the pass for every type would freeze all live objects of the application because of one value in one table.

## 11. Test plan

Refresh passes run in a detached task. `recordingExecutedSQL` records the calling task and the tasks that inherit its task-locals, which are its child tasks and an unstructured `Task {}` created inside its body; it does not record a detached task. Called with `allTasks: true` it records every statement stepped on the database by any task while its body runs (`12` §3.15). A test that asserts which statements a pass ran records with `allTasks: true` and awaits `LiveRegistry.idle()` inside the recorded body. The list then holds LoomCore's own transaction statements with their exact texts, which for a pass are `BEGIN DEFERRED TRANSACTION` and `COMMIT TRANSACTION`. One such scope can be open on a database at a time, so these tests do not nest it. A test that asserts only that a pass ran, or that none did, compares `statementStatistics` (`prepares + cacheHits`, which does not count LoomCore's transaction statements) before and after `LiveRegistry.idle()`, as in `07-observation.md` §11. The first recorded fetch of a database also runs the table-list read of `07` §6.13 rule 53; baselines and recordings are taken after it.

- `LiveDeclarationTests` (Phase 1, §3.2; no registry and no change tracking; `init` and `apply` are reached through `@testable import`): `UserFile.Live` is `Loom.Live<UserFile>`; an object built with `init(value:database:)` holds the value, `value.id` as `id`, and the database it was given; `live.size` reads through `value`; `apply` with an equal snapshot notifies no `withObservationTracking` reader, and with a different one assigns and notifies once; `apply(nil)` sets `isDeleted` and keeps the last value, and a following `apply(row)` clears it and assigns the row; a nonisolated function maps `[UserFile.Live]` to its ids and passes the array as `any Sendable`.
- `LiveRegistryTests` (in-memory, migrated running example): same instance for repeated `live(id)`; new instance after the first is released (weak); refresh after `update`; `isDeleted` after `delete`; revival after re-insert; rowid filtering (updating another `User` row runs no refresh); a transaction changing more than `rowLimit` users refreshes all live users once; composite ids; relationship change (`attributes` insert) refreshes the parent; region union (object A with a file, object B without: after B alone was refreshed, an update of A's `file` row still refreshes A); many live objects in one commit → one `find(ids:)` per type and one transaction (with four live `UserFile` objects over two files, the statements recorded with `allTasks: true` are exactly the five of §5); `live(row)` seeding returns without running a statement in the calling task (`recordingExecutedSQL` in its default form returns an empty list) and is followed by one verification pass; a stale seed is corrected; a seed for a deleted row becomes `isDeleted`; `live(rows)` with 50 rows is followed by one pass with one row statement: recorded with `allTasks: true`, the list holds one `BEGIN DEFERRED TRANSACTION`, one statement that selects from `"user_file"`, whose `IN` list has 64 placeholders (50 ids padded to the next list size, `02-identifiers.md` §6.7 rule 2), the relationship batches of that fetch, and one `COMMIT TRANSACTION`; with 20 of the 50 already registered the row statement has 32 placeholders (30 ids) and the 20 are returned as the same instances; a key that occurs twice in `rows` yields one object at both positions; `live(rows)` with an empty collection runs nothing and starts no pass; 50 single `live(row)` calls in a loop end with the same objects and at most 50 iterations of a pass (at most 50 `BEGIN DEFERRED TRANSACTION` in a recording with `allTasks: true`; the upper bound is asserted, not the alternation); `live(ids:)` fetches only unregistered ids and keeps input order; a commit between the creating fetch and `register` (test gate) leaves the object current; `close()` between the hops of one call (rule 5): with the same gate holding the call on `MainActor` after its first hop, the test closes the database and opens the gate → `live(T.self, id:)`, `live(T.self, ids:)`, `live(row)` and `live(rows)` each throw `.databaseClosed` and leave `service(LiveRegistry.self)` and `service(ChangeTracker.self)` `nil`, also when the registry existed before the call; the end of a pass (rule 14): in each of 400 rounds a commit starts a pass and `live(row)` seeds another key while that pass is ending (the seed call follows the commit after a varying number of yields) → after `LiveRegistry.idle()` every seed is verified and holds the stored row without a further batch, and a test accessor finds no type with anything dirty while `refreshTask` is `nil`, the types left out by rule 16 excepted; with a test gate that holds a pass on its `MainActor` hop while the seed registers, the same pass verifies the seed in a further iteration; `notifyChanges` triggers refresh; `close()` stops refreshes and later `live(…)` calls throw `.databaseClosed` and leave no service registered (`service(LiveRegistry.self) == nil`); a `shutdown()` delivered the way LoomCore's failed-rollback path delivers it freezes the objects the same way; a database referenced only by a live object stays open; dead entries are purged.
- `LiveRelationshipPrecisionTests` (rule 32), on test tables: `Node` (`Int` key, `parentID: Node.ID?`, `children: [Node]`) with root 1 and child 5: `live(Node.self, id: 1)` shows the new children after an update of row 5, after an insert of a second child and after a delete of row 5, and the type's `relationshipsReadOwnTable` is `true` after the creating fetch. `Order` (`Int` key, `items: [OrderItem]` in another table): updating order 2 runs no refresh for the live order 1, and the flag stays `false`.
- `LiveMarkingTests` (rule 11): with 1 000 live `UserFile` objects, a commit that inserts one `attributes` row leaves `dirty` empty and `allDirty` set when the batch has been delivered (read through a test consumer registered after the registry), and the pass fetches all of them in one transaction with two row statements: recorded with `allTasks: true`, one `BEGIN DEFERRED TRANSACTION`, two statements that select from `"user_file"`, each with an `IN` list of 500 placeholders (`02-identifiers.md` §6.7 rule 2), the relationship batches, and one `COMMIT TRANSACTION`; an iteration that fails restores `allDirty`.
- `LiveReplaceTests` (rule 33), on the `account` table of `07-observation.md` §11: after `UPDATE OR REPLACE` removed row 1, `Live<Account>` for id 1 still has `isDeleted == false`; after `notifyChanges(in: Account.self)` it is `true`. The same statement on a `UUID`-keyed copy of the table marks the object deleted without `notifyChanges`.
- `LiveObservationTests`: `withObservationTracking` fires once per refresh that changes the row and not for equal snapshots; reading `id` registers no access; `isDeleted` notifies only when it flips.
- `LiveActorTests`: creation from `DatabaseActor`, from a detached task, from `MainActor`, and inside `write {}` (sees the uncommitted row); identity holds across concurrent creation of the same key; on another actor `await live.value.size` compiles, and `await live.size` is a compile-fail fixture with the message of rule 26.
- `LiveTransactionTests` (each assertion after `LiveRegistry.idle()`, awaited outside the transaction):
  - rolled-back insert: `write {}` inserts a row, creates its object with `live(T.self, id:)` and throws → the object is `isDeleted`.
  - rolled-back update: `write {}` updates a committed row, creates its object (none was registered) and throws → the object holds the committed row.
  - rolled-back nested scope: an outer `write {}` that commits contains a nested `write {}` that inserts a row, creates its object and throws → the object is `isDeleted`. The outer scope also changes another row of the same table, so the committed batch is not empty and names other rowids only.
  - the same three with `live(T.self, ids:)` and, for objects seeded from rows written inside the scope, with `live(row)` and `live(rows)`.
  - committed scope: the object keeps its value, `isDeleted` stays `false`, and `withObservationTracking` on `value` does not fire.
  - an object registered before the transaction is returned by `live(T.self, id:)` inside it with its committed value, and changes after the commit.
  - created inside `read {}`: one verification fetch follows the scope and assigns nothing.
  - outside caller (rule 34): task A updates row 1 inside `write {}`, creates `live(T.self, id: 1)` and holds the scope open on a test gate; task B calls `live(T.self, id: 1)` from a detached task. B has not returned while the scope is open. When A throws, B returns the same instance, holding the committed row; when A commits, the new row. The same for B calling `live(T.self, ids:)`, `live(row)` and `live(rows)`, and for a B whose own object lost the race in `register` (test gate between its fetch and its `register`).
  - the caller's own seed: `live(row)` outside a transaction returns at once although its entry is unverified.
  - inside caller: a task inside A's scope gets A's object at once.
  - the wait ends early: B cancelled while it waits throws `CancellationError`; `close()` while B waits makes B throw `.databaseClosed`; with a fetch that fails for the type (below) B throws that error, and a later call waits again and succeeds once the cause is gone.
  - commit hook followed by rollback (`07` §6.3 rule 19): the case of `07` §11 leaves a live object unchanged after exactly one fetch.
- `LiveViewTests`: a live object of an identified view refreshes when a base table changes and is marked deleted when the view stops yielding its row; a live object of an identified view that reads an FTS5 table refreshes after an insert into that table (the type's region contains the shadow tables, `07` §6.13).
- `LiveErrorTests` (rule 16):
  - a refresh after a schema-breaking raw `ALTER` logs and keeps the last value; the next commit retries.
  - one type fails, the others refresh: with live objects of `UserFile` and of `User`, raw SQL stores a raw value without a case in an enum column of one `user_file` row, and one transaction then changes rows of both tables → the `User` objects show the new rows, the `UserFile` objects keep theirs, the failing type is fetched once in that pass, and one line is logged.
  - log text: for that failure the line is `live refresh failed: ` followed by the `LoomError`'s `description`, and it does not contain the stored raw value (`11-errors.md` §11); for a `DecodingError` from a JSON column whose document holds an enum raw value without a case in a property one key below the root, it is `live refresh failed: DecodingError.dataCorrupted (coding path: 1 component)`; for a JSON column typed `[String: Status]` whose stored key is a sentinel text and whose value has no case, it is the same line, and the line does not contain the sentinel although `String(describing:)` of the error does; for a document that is not JSON at all it ends with `(coding path: 0 components)`; for an error of a test type thrown by a fetch hook it ends with that type's name.
  - busy: on a file in `journalMode = .delete` with a 1 ms busy timeout, a second connection runs `BEGIN EXCLUSIVE` and updates a row; the first connection calls `notifyChanges(in:)`, which starts a pass that cannot read; the second connection commits within 200 ms → the objects show the second connection's row without a further batch, and nothing is logged. With the lock held for a second, the pass gives up after the fourth failure and logs once; the next `notifyChanges` refreshes the objects.
  - the pass's transaction cannot start: with a raw `BEGIN` open on the connection (`db.exec`), a batch starts a pass whose `BEGIN` fails → the pass ends after the fourth failure (`LiveRegistry.idle()` returns), logs once and has applied nothing; after the raw `COMMIT` the next batch refreshes the objects.
  - interrupt: `Database.interrupt()` during a refresh statement is followed by a retry that succeeds; nothing is logged.
- `LiveSwiftUITests`: `ForEach` over `[UserFile.Live]` compiles without `id:`; an entity with a `value` column is read as `live.value.value`.

## 12. Open questions

1. **Per-property observation granularity.** A generated `UserFile.Live` class with one `@Observable` stored property per column would notify only changed properties. Proposed default: generic `Live<Entity>` in 1.0; measure UI re-render cost before adding a macro-generated variant.
2. **Expose `lastRefreshError`?** Proposed default: no public surface in 1.0; DEBUG logging only.
3. **Seed verification.** Chosen: seed, return, verify in the next pass, for `live(row)` and `live(rows)` alike. Alternative: trust the seed and fetch nothing, which saves one fetch per `live(row)` call and one batched fetch per `live(rows)` call, and leaves a stale seed in place until its row changes. Proposed default: verify.
4. **Live collections (`LiveList<Entity>`)** mirroring a query with diffable updates. Roadmap; `@Fetch` plus `Identifiable` rows covers SwiftUI lists.
5. **Registry purge policy.** Proposed default: purge while walking plus a doubling threshold; tune after profiling.
6. **Relationship-table precision.** Any change to `attributes` refreshes every live `UserFile`. Narrowing it to the parents of the changed children needs the changed rows' foreign keys, which the update hook does not carry. Proposed default: table-level; revisit together with `07` §12 Q4 and Q5.
7. **Strong database reference.** Chosen: strong (§10). Alternative: weak, with objects freezing when the database is released. Proposed default: strong.
8. **How an outside caller gets a verified object.** Chosen: it waits for the pass (rule 34). Alternative: it reads the row itself and applies it, which returns sooner when the pass has many types to fetch and gives `value` a second writer (§10). Decided (project owner, 2026-12-24): wait.
9. **Retry limits.** Three retries, 100 ms apart, are a guess (rule 16). Decided (project owner, 2026-12-24): keep both values for 1.0. They are still unmeasured (`13-roadmap.md` §5.2); tune them when an application with a second writer process reports how long its files stay locked.
10. **A row that cannot be decoded stops its whole type.** The by-id fetch is one statement, so one bad row fails it for every object of the type (rule 16). Alternative: on such a failure, fetch the ids one by one and mark the failing object alone. Proposed default: per type in 1.0; revisit together with Q2.

Resolved since the first draft:

- **Where the region lives.** One region per entity type, built as a union (§6.3 rule 15).
- **Equal snapshots.** Not assigned (§6.5 rule 21).
- **A `with` helper on records.** Dropped; the patch closure and a plain copy cover it (§6.6).
