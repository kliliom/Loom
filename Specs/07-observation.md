# 07 — Observation

## 1. Purpose

Observation turns any fetch into an `AsyncSequence` that re-runs after every committed change to the data it read. Loom records the *region* a fetch touches through SQLite's authorizer, buffers the row changes SQLite's update hook reports per physical transaction, and at commit schedules one refetch per affected observer, coalescing bursts and dropping values equal to the last one delivered. The same machinery feeds `08-live-objects.md`. This spec defines the LoomCore surface Loom consumes, the internal `ChangeTracker` and `ObservationService`, `ValueObservation<Value>`, the public entry points, the escape hatches for writers Loom cannot see, and the SwiftUI wrappers `@Fetch` / `@FetchOne`.

## 2. Requirements

1. `ValueObservation<Value>` MUST be an `AsyncSequence` whose first element is the current fetch result, delivered without waiting for a change.
2. After a physical transaction commits, every observer whose region intersects the committed row changes MUST receive a fresh value, unless it equals the last value delivered to that observer.
3. Row changes buffered during a transaction that rolls back MUST NOT trigger a refetch. One case is outside this rule because SQLite reports the failure too late: a commit that fails after the commit hook ran has delivered its batch already. The refetch then reads the unchanged rows, and a deduplicating observer delivers nothing (§6.3 rule 19).
4. Row changes buffered inside a nested `db.transaction` scope (a `SAVEPOINT`) that rolls back MUST be discarded without discarding the enclosing scope's changes.
5. Autocommit writes (statements executed outside `db.transaction`) MUST be observed; the hooks are connection-level.
6. Raw SQL executed through LoomCore (`db.exec`, `db.query`) MUST be observed when it changes a rowid table.
7. There MUST be at most one refetch in flight per observer. A commit that lands while a refetch is running MUST set a dirty flag and trigger exactly one further refetch when the running one completes. The pending work MUST NOT grow with the number of commits.
8. Each refetch MUST re-record the observer's region; the region in force is always the one recorded by the most recent fetch.
9. Values MUST be delivered to one observer in commit order: a value computed from a later database state is never delivered before a value computed from an earlier one.
10. A slow consumer MUST see the latest value only: the stream buffers with `.bufferingNewest(1)`.
11. Dropping the iterator or cancelling the consuming task MUST unregister the observer; no further fetches run for it. This MUST hold in whichever order the registration and the termination reach `DatabaseActor`: no observer stays registered for a stream that has ended.
12. An error thrown by the fetch MUST terminate the sequence with that error and unregister the observer.
13. Precision MUST be table-level by default and rowid-level for `observe(_:id:)` when the key is the table's rowid (`T.rowID(of:)` returns a value, `02-identifiers.md` §3) and the relationship loads of the fetch read no row of the type's own table. A type whose relationships read its own table, such as `Node.children: [Node]`, MUST be observed at table level (§6.9 rule 34).
14. `DELETE` without a `WHERE` clause on a rowid table MUST be observed: change tracking defeats SQLite's truncate optimisation.
15. Reads of a view MUST be observed through the view's base tables.
16. A fetch that joins or aggregates MUST observe the union of every table it read.
17. `db.notifyChanges(tables:)` MUST behave like a committed transaction that changed every row of the given tables. A view observer MUST be reached through the view's name, whatever statement read the view.
18. With `DatabaseConfiguration.pollExternalChanges` set, a change of `PRAGMA data_version` MUST be treated as a committed transaction that changed every table, and so MUST the first reading after polling starts.
19. Loom MUST NOT execute SQL from inside `rowDidChange`, `connectionWillCommit`, `connectionDidRollback` or the savepoint callbacks; they run inside the statement that triggered them.
20. Change tracking MUST be installed lazily. A database on which nothing was ever observed and no live object was ever created has no hooks, no authorizer, and an intact truncate optimisation.
21. The change buffer MUST be bounded: its memory per transaction is proportional to the number of tables changed, not to the number of rows.
22. Awaiting an observation from inside a transaction scope of the same database MUST throw; it MUST NOT deadlock. This includes a child task of the scope while another child task holds a nested scope. An unstructured `Task {}` created inside a scope carries the scope's task-locals and is refused like the scope itself while the scope is open (§6.6 rule 29); Loom's own tasks, the one behind `@Fetch` and `@FetchOne` included, MUST NOT be created that way.
23. Closing the database MUST end every active observation normally (end of sequence, no error). The same holds when LoomCore closes the connection itself after a rollback that failed. A subscription that meets a database already closed MUST end the same way, without a value and without an error, whether `close()` ran before `makeAsyncIterator()` or between it and the registration (§6.5 rule 26).
24. The `@Fetch` and `@FetchOne` wrappers MUST deliver on `MainActor`, start observing when the view first updates with a database in its environment, stop when the view's state is released, and re-subscribe when their query, `id` or database changes. A subscription that was replaced MUST NOT assign a value or a state afterwards.
25. Tables declared `WITHOUT ROWID` SHOULD trigger a DEBUG warning on first observation; SQLite's update hook does not report them.
26. Loom MAY add a Combine publisher bridge after 1.0; 1.0 ships none.
27. Reads of a virtual table whose module keeps its data in shadow tables (FTS5, rtree) MUST be observed: a committed change to a shadow table counts as a change to the virtual table that owns it.
28. An observation that deduplicates MUST NOT hand its consumer two consecutive equal values, however slow the consumer is.
29. Table and view names MUST be matched the way SQLite matches them, without regard to ASCII case: a statement that spells a table differently from the schema, and a name given to `notifyChanges`, reach the same observers as the schema's spelling (§6.14 rule 54).
30. Observation MUST NOT keep itself alive. When the last observer and the last live object of a database are gone and the application releases the `Database` without `close()`, the tracker, its consumers and the polling task go with it (§6.15 rule 55).

## 3. Public API

### 3.1 LoomCore surface consumed by Loom

Specified in `12-loomcore-changes.md` §3.1, §3.2, §3.4, §3.8 and §3.10; restated here because this spec is the main consumer. Where the two differ, `12` wins.

```swift
// LoomCore
extension Database {
  /// One row insert, update, or delete reported by SQLite's update hook.
  public struct RowChange: Sendable, Hashable {
    public enum Operation: Sendable, Hashable { case insert, update, delete }
    public let operation: Operation
    public let database: String     // "main", "temp", or an attached schema
    public let table: String        // unquoted
    public let rowID: Int64         // for an update, the rowid after the update
  }

  open class Service {
    /// `true` asks LoomCore to install the update, commit and rollback hooks and the authorizer.
    open class var usesChangeTracking: Bool { false }
    open func rowDidChange(_ change: Database.RowChange) {}
    /// A physical transaction, explicit or autocommit, starts to commit. Not yet durable.
    open func connectionWillCommit() {}
    open func connectionDidRollback() {}
    /// Nested `transaction` scopes; `depth` is 2 for the first savepoint.
    open func savepointDidBegin(depth: Int) {}
    open func savepointDidRelease(depth: Int) {}
    open func savepointDidRollback(depth: Int) {}
  }

  /// `true` while the hooks and the authorizer are installed on this connection.
  public var isChangeTrackingInstalled: Bool { get }

  /// Runs `body` while collecting the read region of every statement prepared or re-prepared
  /// inside it, including statements served from the statement cache. Nested scopes each
  /// report their own region, and the reads of an inner scope are also part of the region of
  /// every enclosing scope. Throws `LoomCoreErrorCode.unexpectedState` when change tracking
  /// is not installed.
  public func recordingReadRegion<T>(
    _ body: @DatabaseActor () async throws -> T
  ) async throws -> (T, DatabaseRegion)

  /// `true` when the calling task is inside a `transaction` scope of this database, at any
  /// depth, also while another task of that scope holds a nested scope. An unstructured
  /// `Task {}` created inside a scope reads `true` until the outermost scope closes; a
  /// detached task reads `false`.
  public var isInTransaction: Bool { get }

  /// `PRAGMA data_version`. Changes only when another connection commits.
  public func getDataVersion() async throws -> Int64

  /// The registered service of `type`, or `nil`; never creates one.
  public func service<T: Service>(_ type: T.Type) -> T?
}

/// The tables, and where known the columns, a set of statements read.
public struct DatabaseRegion: Sendable, Hashable {
  /// Unquoted table or view name → unquoted column names. An empty set means the whole table
  /// and absorbs any other set in `formUnion`.
  public var tables: [String: Set<String>]
  public init(tables: [String: Set<String>] = [:])
  public var isEmpty: Bool { get }
  public mutating func formUnion(_ other: DatabaseRegion)
  public func intersects(_ change: Database.RowChange) -> Bool
}
```

What Loom relies on, with the rule of `12` that guarantees it:

| Guarantee | `12` |
|---|---|
| Hooks and authorizer are installed when the first service whose class opts in is created, and removed with the last. Creating such a service on a closed database installs nothing | §6.1 rule 1 |
| While installed, `DELETE` without `WHERE` deletes row by row, so every row is reported | §6.2 rule 12 |
| `DROP TABLE` / `DROP VIEW` are exempt from that rule and still work | §6.2 rules 13–14 |
| The commit callback fires before the commit is durable. A commit that fails after it is followed by `connectionDidRollback` or leaves the transaction open. A `COMMIT` that fails on the final lock of a rollback-journal mode, or on a deferred foreign-key violation, fires no callback and leaves the transaction open | §6.1 rule 6 |
| A statement undone by `ABORT` inside a transaction has already reported its rows and fires no further callback | §6.1 rule 8 |
| A cached statement's region is recorded again whenever SQLite re-prepared the statement: after a schema change, and at each execution of a statement whose plan depends on a bound value (`LIKE ?` and `GLOB ?` on 3.54.0 and on 3.43.2, a bound `LIMIT` on 3.54.0; rule 38 here) | §6.3 rules 20–22 |
| A region names every view its statements read through, as a whole-table entry; "whole table" absorbs a column set; the first execution of a virtual-table statement may record the module's own reads as well | §6.3 rule 19 |
| Nested `recordingReadRegion` scopes each report their own region, and the reads of an inner scope are also part of the region of every enclosing scope | §6.3 rule 23 |
| Rows of a dropped table are reported in two cases, both with `foreign_keys` on | §6.2 rule 16 |
| `close()` calls `shutdown()` on every service, and so does the path on which LoomCore closes the connection after a failed rollback | §6.5 rule 28 |
| `isInTransaction` is `true` for every task inside a transaction scope of the database, whichever task of that scope opened the innermost one, and for an unstructured `Task {}` created inside a scope while the outermost scope is open; it is `false` in a detached task | §6.5 rule 30 |

One guarantee comes from LoomCore as it is today: `tableList(schema:)` (`Database+Pragmas.swift`) reads `pragma_table_list` and reports a virtual table with `type == "virtual"` and each of its shadow tables with `type == "shadow"` (§6.13).

### 3.2 ValueObservation

```swift
import LoomCore

/// A cold asynchronous sequence of fetch results that re-runs after each commit touching the
/// region the fetch read.
///
/// Each iterator is an independent subscription: creating the value registers nothing;
/// `makeAsyncIterator()` does. The first element is the current result. Later elements are
/// delivered after commits, one per coalesced batch, and an iterator never returns an element
/// equal to the one it returned before (unless duplicates are included). The sequence ends
/// normally when the consuming task is cancelled, the iterator is dropped, or the database is
/// closed, also when it was closed before the subscription started. It ends with an error
/// when the fetch throws.
///
/// Do not await an observation inside `read {}`, `write {}` or `transaction {}` of the same
/// database: `next()` throws `LoomORMError.unsupported` there (the fetch it waits for cannot
/// start before that scope ends). A `Task {}` created inside such a scope counts as inside it
/// until the scope has ended, because it inherits the scope's task-locals. Consume an
/// observation in a task created outside the scope, or in a `Task.detached`.
public struct ValueObservation<Value: Sendable>: AsyncSequence, Sendable {
  public typealias Element = Value
  public typealias Failure = any Error

  /// The database the fetch runs on. `nil` for an observation built from an unbound query
  /// without `on:`; such an observation fails with `LoomORMError.unboundQuery` on first `next()`.
  public let database: Database?

  /// The fetch to run initially and after each relevant commit. Runs inside a deferred
  /// transaction on `DatabaseActor` with region recording on. Must not write.
  ///
  /// `relationships` is the region the relationship loads of a by-id fetch read, recorded
  /// apart from the row statement (§6.9 rule 34); `nil` for every other fetch.
  let fetch:
    @DatabaseActor @Sendable (Database) async throws -> (value: Value, relationships: DatabaseRegion?)

  /// Decides whether a refetched value is suppressed. `nil` means every refetch is delivered.
  let isDuplicate: (@Sendable (Value, Value) -> Bool)?

  /// The rowid restriction `observe(_:id:)` asks for when the key is the rowid; `nil`
  /// otherwise. Every fetch decides anew whether it is in force (§6.9 rule 34).
  let rowFilter: RowFilter?

  /// Owns the subscription's stream and remembers the value it returned last, which `next()`
  /// compares with the value it takes from the stream (§6.4 rule 21).
  public struct AsyncIterator: AsyncIteratorProtocol {
    /// Returns the next value, `nil` after cancellation or close, or throws the fetch error.
    /// Nonisolated: the check of §6.6 rule 29 and the comparison of §6.4 rule 21 run on the
    /// global executor, whichever actor the `for try await` loop is on.
    public mutating func next() async throws -> Value?
  }

  /// Registers an observer and starts the initial fetch. Each call is a new subscription.
  public func makeAsyncIterator() -> AsyncIterator
}

extension ValueObservation {
  /// Returns a copy that delivers every refetch, even when the value is unchanged.
  public func includingDuplicates() -> ValueObservation<Value>

  /// Returns a copy that suppresses a refetched value when `isDuplicate(last, new)` is `true`.
  /// For values that are not `Equatable`, such as arrays of tuples:
  ///
  /// ```swift
  /// query.select(\.size, \.count).observe().removingDuplicates { $0.elementsEqual($1, by: ==) }
  /// ```
  public func removingDuplicates(
    by isDuplicate: @escaping @Sendable (Value, Value) -> Bool
  ) -> ValueObservation<Value>
}

/// Rowid restriction for one table of a region.
struct RowFilter: Sendable, Hashable {
  var table: String
  var rowIDs: Set<Int64>
}
```

### 3.3 Entry points

```swift
extension Database {
  /// Observes the result of `fetch`, delivering every refetch. The region is whatever `fetch`
  /// reads: any mix of `find`, `Query.fetch`, raw `db.query`, joins, aggregates and views.
  public nonisolated func observe<V: Sendable>(
    _ fetch: @escaping @DatabaseActor @Sendable (Database) async throws -> V
  ) -> ValueObservation<V>

  /// Observes the result of `fetch`, suppressing values equal to the last one delivered.
  ///
  /// ```swift
  /// for try await current in db.observe({ db in try await db.find(UserFile.self, id: created.id) }) { … }
  /// ```
  public nonisolated func observe<V: Sendable & Equatable>(
    _ fetch: @escaping @DatabaseActor @Sendable (Database) async throws -> V
  ) -> ValueObservation<V>

  /// Observes an `Identified` row by primary key, relationships loaded; emits `nil` while no row
  /// has the key. Where the key is the table's rowid and no relationship of the type reads the
  /// type's own table, the observer refetches when that row or a table of its relationships
  /// changes, and not when another row of its table does. For every other key, for a type whose
  /// relationships read its own table (`Node.children: [Node]`) and for views it refetches
  /// when the table changes.
  public nonisolated func observe<T: Identified>(_ type: T.Type, id: T.ID) -> ValueObservation<T?>

  /// Treats `tables` as changed by a committed transaction. Use after writes Loom cannot see:
  /// another connection, another process, a `WITHOUT ROWID` table, a row removed by a
  /// `REPLACE` conflict, or a virtual table that keeps its data outside shadow tables. Names
  /// are matched without regard to ASCII case. No-op when nothing on this database is observed.
  public func notifyChanges(tables: [String])

  /// `notifyChanges(tables:)` with the table or view names of `types`.
  public func notifyChanges(in types: any Record.Type...)
}

extension QueryProtocol {
  /// Observes `fetch(on:)`. Delivers after every relevant commit; rows are not compared.
  public func observe(on database: Database? = nil) -> ValueObservation<[Row]>
}
extension QueryProtocol where Row: Equatable {
  /// Observes `fetch(on:)`, suppressing emissions whose rows equal the last delivered rows.
  public func observe(on database: Database? = nil) -> ValueObservation<[Row]>
}
```

Both pairs are overloads distinguished only by the `Equatable` constraint; the compiler picks the constrained one whenever the value type is known to be `Equatable` at the call site. `Record` refines `Equatable`, so `Query<T, T>` and single-column selections deduplicate. Multi-column tuple rows do not, because tuples cannot conform to `Equatable`; `removingDuplicates(by:)` covers them.

`notifyChanges` is isolated to `DatabaseActor` like every `Database` member and does not suspend; callers on other actors write `await db.notifyChanges(tables: ["user_file"])`.

The repository forwards (`observeAll()`, `observe(_ query:)`, `observe(_ id:)`) are specified in `06-repositories.md` §3.

### 3.4 Internals

Internal; shown because the behaviour is normative.

```swift
/// Rows of one table changed by a transaction.
enum ChangedRows: Sendable, Equatable {
  /// These rowids; never more than `ChangeBuffer.rowLimit`.
  case rows(Set<Int64>)
  /// More rowids than the limit, or rows that are not known (`notifyChanges`, polling).
  case all
}

/// What one physical transaction changed.
struct CommittedChanges: Sendable {
  /// Unquoted table name, as the schema spells it (§6.14) → changed rows.
  var tables: [String: ChangedRows] = [:]
  /// Set by `data_version` polling: any table may have changed.
  var everything = false
  /// `.all` when `everything`, else `tables[table]`.
  func rows(in table: String) -> ChangedRows?
  var isEmpty: Bool { get }
}

/// Row changes of the open physical transaction, one frame per open transaction scope.
struct ChangeBuffer: Sendable {
  /// Distinct rowids kept per table and frame before the entry collapses to `.all`.
  static let rowLimit = 1_000
  /// `frames[0]` belongs to the outermost scope (or the autocommit statement);
  /// `frames[d - 1]` to the savepoint at depth `d`.
  private(set) var frames: [[String: ChangedRows]] = [[:]]
  mutating func record(table: String, rowID: Int64)   // into the innermost frame
  mutating func push()                                // savepointDidBegin
  mutating func mergeTop()                            // savepointDidRelease: union into the parent
  mutating func dropTop()                             // savepointDidRollback
  /// Replaces all frames by one frame that holds their union. For a callback whose depth does
  /// not fit the frames (§6.2 rule 8).
  mutating func collapse()
  /// All frames united (`.all` wins, sets are united and capped), then reset. Called at commit.
  mutating func takeAll() -> CommittedChanges
  mutating func reset()                               // rollback
}

/// Receives committed batches from `ChangeTracker`. `ObservationService` and `LiveRegistry`
/// (`08-live-objects.md`) conform. The tracker holds its consumers; a consumer stores no
/// reference to the tracker and asks for `database?.service(ChangeTracker.self)` (§6.15).
@DatabaseActor
protocol ChangeConsumer: AnyObject {
  /// Called synchronously from `connectionWillCommit`, `notifyChanges` or a polling tick.
  /// Must not touch the database; may start tasks.
  func databaseDidChange(_ changes: CommittedChanges)
  /// `true` while the consumer has something to refresh. Polling runs while any consumer is active.
  var isActive: Bool { get }
}

/// The one Loom service that opts in to LoomCore's change tracking. Created with the first
/// observer or live object of a database; owns the only change buffer and the polling task.
@DatabaseActor
final class ChangeTracker: Database.Service {
  override class var usesChangeTracking: Bool { true }

  private var buffer = ChangeBuffer()
  private var consumers: [any ChangeConsumer] = []
  /// The running polling task. Set by `activityChanged()`; cleared by the task itself, in the
  /// actor step in which it decides to end, and by `shutdown()` (§6.8 rule 32).
  private var pollingTask: Task<Void, Never>?
  /// `nil` while polling is stopped and until its first reading after a start.
  private var lastDataVersion: Int64?
  /// Virtual table → its shadow tables, for the virtual tables `main` had when the table list
  /// was last read (§6.13).
  private var shadowTables: [String: Set<String>] = [:]
  /// A name with its ASCII letters in lower case → the name as the schema spells it, for
  /// every table and view that reading listed. A region name it did not list maps to itself.
  private var classifiedTables: [String: String] = [:]

  func add(_ consumer: any ChangeConsumer)
  /// `region` with every name in the schema's spelling (§6.14 rule 54), plus a whole-table
  /// entry for every shadow table of each virtual table it names (§6.13 rule 52). Reads
  /// `tableList(schema: "main")` first when `region` names a table that is not classified yet.
  /// Consumers call it inside the fetch's transaction, after `recordingReadRegion` returned.
  func complete(_ region: DatabaseRegion, on database: Database) async throws -> DatabaseRegion
  /// `table` as the schema spells it, by the classification read last; `table` itself when
  /// that reading did not list it. Does not touch the database.
  func canonicalName(_ table: String) -> String
  /// Starts the polling task when none is running, a consumer is active and
  /// `pollExternalChanges` is set. Synchronous. Consumers call it when they become active.
  func activityChanged()
  /// Delivers `changes` to every consumer. `notifyChanges` and polling land here.
  func report(_ changes: CommittedChanges)

  override func rowDidChange(_ change: Database.RowChange)
  override func connectionWillCommit()
  override func connectionDidRollback()
  override func savepointDidBegin(depth: Int)
  override func savepointDidRelease(depth: Int)
  override func savepointDidRollback(depth: Int)
  override func shutdown()
}

/// Owns observer registration and the refetch scheduler. One instance per `Database`, created
/// by the first subscription; its initializer registers it with `getService(ChangeTracker.self)`.
@DatabaseActor
final class ObservationService: Database.Service, ChangeConsumer {
  /// Refetch scheduling state of one observer.
  enum FetchState { case idle, fetching, fetchingAndDirty }

  /// One live subscription. A nested type does not inherit the enclosing type's actor, so the
  /// attribute is written out.
  @DatabaseActor
  final class Observer {
    let id: UUID
    /// `nil` until the initial fetch recorded one; `nil` intersects every change.
    var region: DatabaseRegion?
    /// The row filter in force for `region`. Replaced together with it by every fetch; `nil`
    /// until the first one, and whenever the fetch found the observation's filter not
    /// applicable (§6.9 rule 34).
    var rowFilter: RowFilter?
    /// Starts at `.fetching`: the initial fetch is in flight from registration on.
    var state: FetchState = .fetching
    /// The fetch task in flight, the initial one included; cancelled by `unregister` and
    /// `shutdown`.
    var task: Task<Void, Never>?
    /// Runs the fetch in `read {}` under `recordingReadRegion` and completes the region
    /// (`ChangeTracker.complete`) inside that transaction. After `read {}` has returned it
    /// decides the row filter, applies `isDuplicate` and yields, without suspending (§6.1
    /// rule 3). Returns the region and the filter, and `isTerminated == true` when the yield
    /// found the stream already ended.
    let refetch:
      @DatabaseActor @Sendable () async throws -> (
        region: DatabaseRegion, rowFilter: RowFilter?, isTerminated: Bool
      )
    /// Finishes the stream: `nil` ends it normally, an error ends it with that error.
    let finish: @Sendable ((any Error)?) -> Void
  }

  private var observers: [UUID: Observer] = [:]
  private var warnedTables: Set<String> = []          // WITHOUT ROWID warnings already logged

  /// Enters the observer and starts its initial fetch task. Called by the registration task,
  /// in the same synchronous step that checked the task's cancellation (§6.1 rule 2).
  func register(_ observer: Observer)
  /// Removes the observer and cancels its fetch task. An unknown `id` is ignored.
  func unregister(_ id: UUID)

  func databaseDidChange(_ changes: CommittedChanges)
  var isActive: Bool { get }                          // !observers.isEmpty
  override func shutdown()
}

extension Database {
  /// `find(_:ids:)` (`02-identifiers.md` §3) with one difference: `T.loadRelationships(into:on:)`
  /// runs inside a nested `recordingReadRegion`, and the region of that scope is returned with
  /// the rows. The region is empty when no row was found and when `T` has no relationships.
  /// `observe(_:id:)` and `LiveRegistry` fetch by id through it (§6.9 rule 34). Needs change
  /// tracking installed.
  func findRecordingRelationships<T: Identified>(
    _ type: T.Type, ids: some Collection<T.ID> & Sendable
  ) async throws -> (rows: [T], relationships: DatabaseRegion)
}
```

`ObservationService` and `LiveRegistry` return `false` from `usesChangeTracking` and override none of the hook methods; they see changes only through `ChangeTracker`. Row changes are therefore buffered once per database, however many consumers exist.

### 3.5 SwiftUI wrappers

`EnvironmentValues.loomDatabase` and `View.loomDatabase(_:)` are declared in `10-database-and-configuration.md` §3.

```swift
import SwiftUI

/// Lifecycle of a `@Fetch` / `@FetchOne` subscription.
public enum FetchState: Sendable {
  /// No value delivered yet: no database in the environment, a first fetch still running, or
  /// a database that was closed before the wrapper subscribed.
  case loading
  /// At least one value delivered.
  case loaded
  /// The observation ended with an error; `wrappedValue` keeps the last delivered value.
  case failed(any Error)
}

/// Observes a query's rows and republishes them into a SwiftUI view.
///
/// ```swift
/// struct FilesView: View {
///   @Fetch(UserFile.all().where { $0.size > 1024 }.order(\.size, .desc)) var files
///   var body: some View { List(files) { Text($0.file?.path ?? "") } }
/// }
/// ```
///
/// The query is unbound; the wrapper binds it to `Environment(\.loomDatabase)`. While the
/// environment has no database the wrapper stays in `.loading` and subscribes as soon as one
/// appears, so a root view may render before `Database.open` has returned.
@propertyWrapper
@MainActor
public struct Fetch<Row: Sendable>: @preconcurrency DynamicProperty {
  /// Rows last delivered; empty while loading.
  public var wrappedValue: [Row] { get }
  /// Subscription state.
  public var projectedValue: FetchState { get }

  /// Observes `query`, delivering every refetch.
  ///
  /// `id` distinguishes queries whose SQL is identical but whose bound values differ
  /// (`where { $0.userID == selected }`); pass the values that vary.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0)

  /// Observes `query`, suppressing refetches whose rows equal the rows on screen.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0)
  where Row: Equatable

  @Environment(\.loomDatabase) private var database
  @State private var subscription = FetchSubscription<[Row]>()
  private let sql: String
  private let id: AnyHashable
  private let makeObservation: @Sendable (Database) -> ValueObservation<[Row]>

  public mutating func update()
}

/// Observes a single row.
///
/// ```swift
/// struct FileView: View {
///   @FetchOne var file: UserFile?
///   init(id: UserFile.ID) { _file = FetchOne(UserFile.self, id: id) }
///   var body: some View { Text(file?.file?.path ?? "deleted") }
/// }
/// ```
@propertyWrapper
@MainActor
public struct FetchOne<Row: Sendable>: @preconcurrency DynamicProperty {
  /// Row last delivered; `nil` while loading or when nothing matched.
  public var wrappedValue: Row? { get }
  public var projectedValue: FetchState { get }

  /// Observes `query.fetchOne(on:)`, delivering every refetch.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0)
  /// Observes `query.fetchOne(on:)`, suppressing refetches equal to the row on screen.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0)
  where Row: Equatable
  /// Observes one row by primary key (`Database.observe(_:id:)`); `id` is part of the
  /// subscription key, so a view re-created with another id re-subscribes.
  public init(_ type: Row.Type, id: Row.ID) where Row: Identified

  public mutating func update()
}

/// The `@State` box of a wrapper. Observable, so that assigning `value` or `state` invalidates
/// the views that read them; a plain class in `@State` would not.
@Observable
@MainActor
final class FetchSubscription<Value: Sendable> {
  var value: Value?
  var state: FetchState = .loading
  /// `(sql, id, ObjectIdentifier(database))` of the current subscription.
  @ObservationIgnored var key: AnyHashable?
  /// Counts subscriptions. A subscription's task carries the count it was started with, and
  /// `begin`, `deliver` and `fail` do nothing for any other count (§6.11 rule 45).
  @ObservationIgnored var generation: UInt64 = 0
  @ObservationIgnored var task: Task<Void, Never>?

  /// Called by `update()`. When `key` differs from the stored one: stores it, advances
  /// `generation`, cancels `task` and, unless `observation` is `nil`, starts a new task.
  /// Writes only the ignored members.
  func subscribe(key: AnyHashable, to observation: ValueObservation<Value>?)
  /// Sets `.loading` unless it already is.
  func begin(_ generation: UInt64)
  /// Assigns `value` and, once, `.loaded`. Returns `false` when `generation` is outdated.
  func deliver(_ element: Value, generation: UInt64) -> Bool
  /// Sets `.failed(error)`.
  func fail(_ error: any Error, generation: UInt64)

  deinit { task?.cancel() }
}
```

## 4. Macro expansion

None. No macro is owned by this spec. `@Table` and `@Repository` (specs 01, 06) generate nothing observation-specific.

## 5. Generated SQL

Observation renders no statements of its own; it runs the statements of the fetch it wraps, inside `BEGIN DEFERRED TRANSACTION … COMMIT TRANSACTION`. What it adds is the recorded region, and two reads through LoomCore helpers: the table list of §6.13 and §6.14 (`tableList(schema: "main")`, one statement inside the fetch's transaction the first time a region names a table the tracker has not classified, which in an app whose tables all exist at `open` means once per database) and the polling read below. For the running example of `00-overview.md` (rendered SQL in the normalised form of `00-overview.md`, Conventions):

| Fetch | Statements | Recorded `DatabaseRegion.tables` | `rowFilter` |
|---|---|---|---|
| `db.find(UserFile.self, id: x)` | `UserFile.selectByIDSQL`; `SELECT <File.selectList> FROM "file" WHERE "file"."id" IN (?)`; `SELECT <Attributes.selectList> FROM "attributes" WHERE "attributes"."user_file_id" IN (?) ORDER BY "attributes"."id"` | `user_file: {id, user_id, file_id, size, count}`, `file: {id, path}`, `attributes: {id, user_file_id, key, value}` | none (`UUID` key) |
| `db.observe(User.self, id: User.ID(7))` | `SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (?)`: the `find(ids:)` statement of `02-identifiers.md` §5.3 for one id, because `observe(_:id:)` fetches through `findRecordingRelationships` (§3.4) | `user: {id, name}` | `(user, {7})`: `User` has no relationship, so none reads `user` (§6.9 rule 34) |
| `db.from(UserFile.self).select(\.size, \.count).where { $0.size > 1024 }.fetch()` | `SELECT "user_file"."size", "user_file"."count" FROM "user_file" WHERE ("user_file"."size" > ?)` | `user_file: {size, count}` | none |
| `db.from(CustomerEvent.self).fetch()` | `SELECT "v_custom_data"."other_name" FROM "v_custom_data"` | `v_custom_data: {}` (whole table), `attributes: {key}` | none |
| `db.from(CustomerEvent.self).fetchCount()` | `SELECT COUNT(*) FROM "v_custom_data"` | `v_custom_data: {}`, `attributes: {}` (both whole table) | none |
| `db.from(UserFile.self).fetchCount()` | `SELECT COUNT(*) FROM "user_file"` | `user_file: {}` (whole table) | none |

The view rows are observed because the authorizer reports `SQLITE_READ` on `attributes.key` while SQLite expands the view; no `RowChange` ever names `v_custom_data`. The view's own name is in both regions as a whole-table entry, because every read that SQLite expands from the view names the view as its accessor and LoomCore adds each accessor to the region (`12` §6.3 rule 19). For the first statement SQLite also reports a read of `v_custom_data.other_name`, which the whole-table entry absorbs. For the count it reports no read of the view at all: it flattens the view, and the reports are `READ(attributes, key)` with accessor `v_custom_data` followed by `READ(attributes, "")` (measured on SQLite 3.54.0). The accessor is then the only place where the view's name appears.

The running example has no virtual table. For an FTS5 table, which `Schema` does not describe and which is created in `Migrator.seed` and in one migration (`09-schema-and-migrations.md` §6.19 rule 60), `CREATE VIRTUAL TABLE "note_fts" USING fts5(body)`, the statement `SELECT rowid FROM "note_fts" WHERE "note_fts" MATCH ?` records `note_fts: {ROWID, note_fts}`. Its first execution records more: FTS5 prepares statements of its own while the query steps, and their reads, `note_fts_idx: {pgno, segid, term}` and `note_fts_content: {id, c0}`, reach the same collector (`12` §6.3 rule 19; measured). Either way the observer's region becomes `note_fts` plus `note_fts_config`, `note_fts_content`, `note_fts_data`, `note_fts_docsize` and `note_fts_idx` as whole tables (§6.13), since a whole-table entry absorbs a column set. An insert into `note_fts` is reported as row changes of `note_fts_content`, `note_fts_docsize` and `note_fts_data`.

External-change polling adds `PRAGMA data_version`, once per `pollExternalChanges` interval while something is observed.

## 6. Semantics and edge cases

### 6.1 Subscription lifecycle

1. `makeAsyncIterator()` creates an `AsyncThrowingStream<Value, any Error>` with `.bufferingNewest(1)`, starts the registration task of rule 2, and then installs the stream's `onTermination` handler of rule 5. The handler comes second because it cancels that task. The producer can therefore end the stream before the handler exists: the registration can reach the actor, find the database closed and finish the stream (rule 26) while `makeAsyncIterator()` is still running. A handler installed after the stream ended is not called with `.finished`. It is called with `.cancelled` when the stream and its iterator are released (measured), and then takes the path of rule 5, which finds nothing to cancel and nothing to remove, and creates nothing. The initial fetch starts at once; it does not wait for the first `next()`. An observation whose `database` is `nil` returns a stream that is already finished with `LoomORMError.unboundQuery`, starts no task and installs no handler.
2. The registration task calls one synchronous function on `DatabaseActor`. If the task is cancelled, which rule 5 does when the stream ended first, the function returns and nothing is registered. Otherwise it obtains `getService(ObservationService.self)`. Creating the service creates `ChangeTracker` on first use, and with it LoomCore's change tracking (§3.4). If `isChangeTrackingInstalled` is `false` after that call, the database is closed, since a closed connection is the one case in which creating the tracker installs nothing (`12` §6.1 rule 1): the function removes the two services it has just created (`shutdownService`), finishes the stream normally and registers nothing (rule 26). Otherwise it registers an `Observer` with `region = nil` and `state = .fetching`, and starts the observer's initial fetch task. The cancellation check and the registration are one step with no suspension point between them.
3. A fetch, initial or repeated, is one `database.read { … }` transaction. Inside it the fetch closure runs under `recordingReadRegion`; then, still inside the transaction but outside the recording scope, the recorded region is completed: its names are put into the schema's spelling and the shadow tables of the virtual tables it names are added (rules 52 and 54). On success the observer's region and row filter are replaced by the results of this fetch (rule 34 decides the filter), the value is delivered or suppressed (§6.4), and the state advances (rule 17). All of that happens in the actor step in which `read {}` returned: deciding the filter, comparing and `yield` are synchronous, and no suspension point separates the end of the transaction from the assignment of the region. A commit is therefore never matched against a region older than the rows the observer read last. A fetch that left the actor between reading and storing, to compare a large value for instance, would open that window: a commit landing in it would be matched against the old region and could miss a table the new value was read from (§12 Q13). Measured on LoomCore with a writer parked at the gate: in 300 of 300 runs the writer ran after the code that follows the awaited fetch, never before it. `region == nil` during the initial window means any commit marks the observer dirty, so a commit that lands between registration and the first fetch is never missed.
4. Registration, fetch and unregistration tasks are `Task.detached(priority: .userInitiated)`, and so is the task behind `@Fetch` and `@FetchOne` (rule 45). A plain `Task {}` would inherit the task-locals of whatever code happened to start it, including LoomCore's transaction token (the fetch would then run inside, or fail with `transactionScopeLost` after, a transaction it has nothing to do with), the statement-caching scope and a region collector. Detached tasks wait at the gate like any outside caller. The closure given to `Task.detached` is nonisolated and awaits a `@DatabaseActor` function; the form `Task.detached { @DatabaseActor in … }` is not used, because the Swift 6.4 compiler rejects it inside a function body. Such a task reaches the actor some time after it was created, and two of them need not arrive in the order of their creation. No rule depends on that order: not the pair of registration and unregistration (rule 5), and not a registration and a `close()` (rule 26).
5. **Termination.** The stream's `onTermination` handler does nothing when the reason is `.finished`: the producer ended the stream and has already removed the observer (rules 17, 23 and 25). When the reason is `.cancelled` — the iterator was dropped, or the consuming task was cancelled — the handler cancels the registration task and then starts a task that calls `unregister(id)` on `DatabaseActor`, which removes the observer and cancels its fetch task. That task looks the service up with `service(ObservationService.self)`, which creates nothing, and does nothing when there is none. `getService` would be wrong here: it would create the service, the tracker and LoomCore's change tracking on a database where nothing is observed, which is the state after a registration that was cancelled before it ran, after `close()`, and for the stream of rule 1 that ended before its handler was installed (Requirement 20). Registration and unregistration may reach the actor in either order, and neither order leaves an observer behind. When the registration runs first, the unregistration removes what it registered. When the unregistration runs first, it finds nothing to remove, and the registration that follows finds itself cancelled and registers nothing: the handler cancels before it creates the unregistration task, and a registration that passed its check before the cancel has finished registering before the unregistration can run, since check and registration are one step on the actor (rule 2). A fetch that completes for an observer that is no longer registered discards its result. As a second line of defence, a fetch whose `yield` finds the stream terminated unregisters its observer (rule 17). Cancellation makes `next()` return `nil`; it does not throw.
6. Change tracking may be installed while another task's transaction is open. Row changes that transaction made before the installation were not buffered. This loses nothing: the subscriber that caused the installation has not fetched yet, its first fetch waits at the gate until that transaction ended, and it then reads the transaction's result. The tracker starts with one frame, whatever the depth of the scope that is open at that moment; rule 8 covers the callbacks that then arrive for scopes whose begin it never saw.

### 6.2 Change buffering

7. `rowDidChange` records `(change.table, change.rowID)` into the innermost frame of the tracker's `ChangeBuffer` when `change.database == "main"`, and ignores the change otherwise (`10-database-and-configuration.md` §6.9). Loom's part of the cost per row is one dictionary lookup and one set insertion. LoomCore's part comes before it: the `RowChange` it builds from the hook's arguments holds two `String`s, of which a table name longer than 15 UTF-8 bytes is allocated on the heap, and it calls every registered service of the database, whether the service overrides the method or not (`12` §6.1 rule 4). Neither part has been measured. A frame holds up to `ChangeBuffer.rowLimit` distinct rowids per table; the change that would add one more turns the entry into `.all`, and further changes to that table cost the lookup only. A transaction that rewrites a million rows of three tables buffers three entries.
8. `savepointDidBegin(depth:)` pushes a frame; `savepointDidRelease(depth:)` unites the top frame into its parent; `savepointDidRollback(depth:)` drops the top frame. Each callback first compares its depth with the frames: a begin fits when `depth == frames.count + 1`, a release or a rollback when `depth == frames.count`. A callback that does not fit collapses all frames into one that holds their union (`ChangeBuffer.collapse()`) and does nothing else: such a begin pushes nothing and such a rollback drops nothing. That over-notifies and never under-notifies. A callback that does not fit is an ordinary event, and the tracker asserts nothing about it. It happens when the tracker was created inside a nested scope and then receives the release or the rollback of a scope whose begin it never saw (rule 6), when a `ROLLBACK TO` or `RELEASE` failed and fired no callback, and after a scope was lost because SQLite rolled the transaction back underneath it. Frames and scopes are in step again when the physical transaction ends (rules 9 and 13).
9. `connectionDidRollback` resets the buffer to one empty frame.
10. Raw `SAVEPOINT` / `ROLLBACK TO` statements issued through `db.exec` fire no savepoint callbacks. Their changes stay in the current frame and are reported at commit; a rolled-back raw savepoint therefore causes at most one spurious refetch.
11. A failed autocommit statement rolls back through `connectionDidRollback`, which clears the frame.
12. A statement that fails with `ABORT` semantics inside a transaction (a constraint violation in the middle of a multi-row `UPDATE`, for instance) undoes its own rows without any callback, after the update hook reported them. Those reports stay in the buffer. If the transaction later commits, observers of that table refetch once and, the data being unchanged, deliver nothing when they deduplicate. A change is never missed this way; only an unnecessary refetch can result.

### 6.3 Commit

13. `connectionWillCommit` takes the buffer (`takeAll()`), and if the batch is not empty calls `databaseDidChange(_:)` on every consumer, synchronously, in registration order.
14. `ObservationService.databaseDidChange` marks an observer when its `region` is `nil`, or `changes.everything` is set, or some table `t` of `region.tables` has `changes.rows(in: t) == c` with: `rowFilter == nil`, or `rowFilter.table != t`, or `c == .all`, or `c` and `rowFilter.rowIDs` share a rowid. `rowFilter` is the observer's, which is `nil` whenever no filter is in force (rule 34). Table names are compared with `==`: regions, filters and batches all hold the schema's spelling (rule 54). Cost is O(observers × changed tables).
15. A marked observer in `.idle` moves to `.fetching` and a refetch task starts. One in `.fetching` moves to `.fetchingAndDirty`. One already in `.fetchingAndDirty` stays. No queue exists.
16. The callbacks run inside `COMMIT` (or inside the autocommit statement) on `DatabaseActor`. They only mutate service state and start tasks. The refetch itself starts after the committing statement returned and the transaction scope closed, because it waits at the gate.
17. When a fetch completes, two cases end it early: an observer that is no longer registered has its result dropped, and an observer whose `yield` found the stream terminated is unregistered (rule 5). Otherwise `.fetchingAndDirty` → `.fetching` and another refetch starts; `.fetching` → `.idle`. The dirty flag is cleared before the next refetch starts, not after, so a commit during that refetch is not lost.
18. A refetch reads the *current* database state, which may already include later commits. Observers see a prefix-consistent sequence of states, not every intermediate one. This is the ObjectBox / GRDB behaviour.
19. **A commit that fails.** The commit callback fires before the commit is durable (`12` §6.1 rule 6). Three cases follow from that.
    - *The commit fails after the callback* (an I/O error, a full disk). Rule 13 has delivered the batch and it cannot be taken back: the marks of rule 14 and the state changes of rule 15 stay. SQLite then rolls back, and `connectionDidRollback` resets a buffer that is already empty; or it leaves the transaction open, and LoomCore's scope rolls it back with the same result. The refetches wait at the gate until the scope has ended, read the old rows, and deliver nothing when they deduplicate. An observation with `includingDuplicates()` delivers the unchanged value once. Live objects are read again and assign nothing (`08-live-objects.md` §6.5 rule 21). This is the one case in which a transaction that did not commit costs a refetch (Requirement 3).
    - *`COMMIT` fails before the callback.* A `COMMIT` that cannot get the final lock in a rollback-journal mode (`SQLITE_BUSY`), and one with an outstanding deferred foreign-key violation, fire no commit hook and leave the transaction open (`12` §6.1 rule 6; both measured on SQLite 3.54.0). Nothing was delivered and the buffer keeps its frames until the transaction ends. LoomCore's scope answers a failed `COMMIT` with `ROLLBACK`, whose hook resets the buffer (rule 9). A caller that issued `BEGIN` and `COMMIT` itself through `db.exec` may remove the cause and commit again; that `COMMIT` fires the callback, and the batch holds everything recorded since `BEGIN`.
    - *A commit that is retried after the callback ran* fires the callback again. The batch holds what was recorded since the first callback, usually nothing, and rule 13 drops an empty batch.

### 6.4 Delivery and deduplication

20. After a refetch, `isDuplicate(last, new)` decides, where `last` is the value last yielded to the stream. `true` suppresses the yield and keeps `last`. The initial value is always yielded. The comparison runs after the fetch's transaction has ended, in the same actor step (rule 3). The `Equatable` overloads of §3.3 use `==`; `includingDuplicates()` sets `isDuplicate = nil`; `removingDuplicates(by:)` sets the given closure.
21. The comparison of rule 20 alone does not keep a slow consumer from reading the same value twice, because the stream's buffer can replace a value nobody read: the consumer reads A, a commit yields B, a further commit restores A, which differs from B and takes its place in the buffer. `next()` therefore compares once more. The iterator keeps the value it returned last, and when `isDuplicate` reports the value taken from the stream equal to it, `next()` takes the following one instead of returning. An iterator of a deduplicating observation never returns two consecutive equal values (Requirement 28); with `.bufferingNewest(1)` a slow consumer skips intermediate values and nothing else. Measured on a stand-in for the stream and its iterator on LoomCore, with a consumer held between two reads: it read A, commits produced B and then A again, and on release it received nothing; the next commit produced C and it read C; held again while commits produced D and then C, it received nothing until a commit produced E. Its sequence was A, C, E; with `includingDuplicates()` the same commits delivered A, A, C, C, E. The producer's comparison stays, because in the common case it spares the consumer a wake-up. `includingDuplicates()` turns both comparisons off. The iterator's comparison does not run on the consumer's actor. `next()` is a nonisolated `async` function, so it runs on the global concurrent executor, and the check of rule 29 with it: a `for try await` loop on `MainActor` leaves the main actor for each `next()` and returns to it for the loop body (measured). Declaring `next(isolation:)` would move both onto the caller's actor; it is not declared, because comparing two large values is work that should stay off `MainActor`.
22. Per observer, delivery order equals the order of the refetches that produced the values, and each refetch observes a database state no older than the previous. Across observers there is no ordering guarantee; two observers of the same table may receive the same commit's effects in either order.

### 6.5 Errors and closing

23. A fetch that throws (initial or refetch) finishes the stream with that error and unregisters the observer. The observer does not retry. That includes errors the fetch did not cause: a `LoomError` whose `sqlite` is `.interrupt`, when `Database.interrupt()` hit the fetch's statement (the call is not targeted and interrupts whatever statement is running), and `.busy`, when another connection held the file for longer than `busyTimeout`. The consumer has the error and decides; `LoomORMError.isBusy(_:)` (`11-errors.md` §3) tells whether subscribing again is worth trying. Loom logs nothing for a failed fetch, in any build: the error goes to the consumer. Two errors do not end the stream with an error: `CancellationError` and `LoomError.core(.databaseClosed)` end it normally (rules 25 and 26).
24. `observe(on: nil)` on an unbound query yields an observation with `database == nil`; its first `next()` throws `LoomORMError.unboundQuery`.
25. `Database.close()` calls `shutdown()` on Loom's services before the handle closes, and LoomCore does the same when it closes the connection itself because a rollback failed (`12` §6.5 rule 28). `ObservationService.shutdown()` cancels every fetch task, finishes every stream normally and removes every observer: `next()` returns `nil`. A fetch that was in flight and fails with `LoomError.core(.databaseClosed)` or `CancellationError` is dropped with its observer. `ChangeTracker.shutdown()` cancels the polling task and releases its consumers.
26. **A database that is already closed.** A subscription whose registration finds the database closed ends normally: `next()` returns `nil`, no value is delivered and nothing is thrown. The registration recognises the case by the missing change tracking, removes the services it created and finishes the stream (rule 2). It makes no difference whether `close()` ran before `makeAsyncIterator()` or after it and before the detached registration reached the actor (rule 4). The consumer cannot tell those two apart, so it must not get an error in one and the end of the sequence in the other. A fetch that fails with `LoomError.core(.databaseClosed)` ends its stream normally for the same reason. Observation is the one part of Loom that does not throw `.databaseClosed` on a closed database; every other call does (`10-database-and-configuration.md` §6.8). Measured with stand-ins for the hooks of `12`: `close()` called right after `makeAsyncIterator()` ended the sequence normally in 200 of 200 runs, and a subscription started after `close()` left no service registered.

### 6.6 Transactions

27. Nothing is emitted until the outermost physical transaction commits. A `db.write { }` body that runs many statements produces one batch and at most one refetch per observer.
28. A fetch runs in its own deferred transaction. It cannot start while another task's transaction is open and cannot block one: it waits at the gate, then holds the gate for the duration of the read. A fetch closure that awaits anything but database work stalls every other user of the database for that long (`10` §6.3).
29. **Awaiting inside a transaction.** `next()` first asks, on `DatabaseActor`, whether the calling task is inside a transaction scope of `database` (`isInTransaction`, `12` §3.8). If it is, `next()` throws `LoomORMError.unsupported("ValueObservation awaited inside a transaction on the same database")` and the subscription ends: the iterator releases its stream, which unregisters the observer through rule 5, and every later `next()` returns `nil`. Without the check the task would never resume: the fetch that produces the value waits at the gate for the scope that is waiting for the value. The rule covers `read {}`, `write {}`, `transaction {}` and migration bodies, and every task that belongs to such a scope. A child task (`async let`, a task group) of a transaction body is inside the scope at every moment, also while a sibling child holds a nested `write {}`: `isInTransaction` answers for the scope the task belongs to, not for the innermost scope that happens to be open (`12` §6.5 rule 30). Code inside a transaction that needs the current value fetches it (`find`, `Query.fetch`).

    An unstructured `Task {}` created inside a scope is refused as well, for as long as the scope is open. It copies the scope's task-locals, the transaction token among them, and `isInTransaction` reads `true` in it until the outermost scope closes (`12` §6.5 rule 30). Nothing would deadlock in such a task, because the scope does not wait for it; but the token does not distinguish it from a child task, for which the scope does wait, so `next()` throws there too and the subscription is over. Whether it happens depends on timing: the task's first `next()` has to run while the scope is open, which it does when the body suspends once more after creating the task (measured on LoomCore: 200 of 200 runs with a further suspension, 0 of 200 without). The consuming task therefore has to be created outside the scope, or with `Task.detached`, which copies no task-local. Loom's own tasks are detached for this reason (rule 4), the wrapper task of rule 45 included.
30. A fetch closure that writes is unsupported. The write's own commit marks the observer dirty again and the observation loops. The closure SHOULD only read; see Open questions for a run-time guard.

### 6.7 What is and is not detected

| Change source | Detected | Why |
|---|---|---|
| Loom writes, autocommit or in `db.write` | yes | the update hook is connection-level |
| Raw `db.exec` / `db.query` through LoomCore | yes | same connection |
| Rows changed by triggers and foreign-key actions (`ON DELETE CASCADE`, `SET NULL`) | yes | SQLite reports them through the update hook like direct changes |
| `DELETE FROM t` without `WHERE` | yes | truncate optimisation is off while tracking is installed (`12` §6.2 rule 12) |
| A row removed by a `REPLACE` conflict: `INSERT OR REPLACE`, `REPLACE INTO`, `UPDATE OR REPLACE`, or a plain `INSERT` or `UPDATE` on a table with a constraint declared `ON CONFLICT REPLACE` | table-level only | SQLite does not report the removed row, also when it is a foreign-key parent, where only the child rows removed by the cascade are reported (measured). The replacing insert or update is reported, under its own rowid. Table-level observers refetch; a rowid-filtered observer of the removed row does not. Loom never generates `REPLACE` (`04-writes.md` §6.6); after raw statements of this kind, and on a hand-written schema with such a clause, call `notifyChanges` |
| Rowid change of an observed row (`UPDATE … SET id = …`) on a rowid-filtered observer | no | `RowChange.rowID` is the new rowid; Loom writes never change a primary key (`04-writes.md` §6.3) |
| A transaction that changed no row (`read {}`, or a `write {}` whose body only read) | nothing to deliver | SQLite does not call the commit hook for a deferred transaction that never wrote. It does call it for an immediate or exclusive transaction that wrote nothing; the batch is then empty and rule 13 drops it |
| A commit that fails after SQLite ran the commit hook | refetch, nothing delivered | the batch was delivered before the failure; the refetch reads the unchanged rows (rule 19) |
| Schema changes (`ALTER`, `DROP`) | no | not reported by the update hook. The rows of a dropped table are not reported either, with two exceptions while `foreign_keys` is on (`12` §6.2 rule 16). When other tables reference the dropped table, SQLite deletes its rows one by one, and those deletes and the foreign-key actions they trigger in the child tables are reported like any other. When the dropped table is itself a child with a deferred foreign key and a deferred violation is outstanding in the transaction, its own rows are reported (measured); with no violation outstanding nothing is. Either way the batch can name a table that no longer exists at commit. Marking is by name and tolerates that; an observer of the dropped table refetches, and its fetch ends it with SQLite's `no such table` error (rule 23). The `Migrator` runs before observers exist |
| Writes to `WITHOUT ROWID` tables | no | the update hook does not fire; DEBUG `warn` on first observation (rule 37), `notifyChanges` required |
| Writes to a virtual table that keeps its data in shadow tables (FTS5, rtree) | table-level | the update hook names the shadow tables (`note_fts_data`, `rt_node`), never the virtual table; a region that names the virtual table contains its shadow tables (rule 52). Rowid precision does not apply |
| Writes to a virtual table without shadow tables (a module that keeps its data in memory or in a file of its own) | no | nothing is reported; `notifyChanges` required |
| Other connections, other processes | no | hooks are per connection; use `pollExternalChanges` or `notifyChanges` |
| `sqlite3_interrupt` mid-transaction | discarded | SQLite rolls back and fires the rollback hook |

### 6.8 Escape hatches

31. `notifyChanges(tables:)` builds a `CommittedChanges` with `.all` for every named table and hands it to `ChangeTracker.report`: every observer whose region contains a named table is marked as in rule 14, row filters included (`.all` matches every filter), and `LiveRegistry` receives the same batch (`08-live-objects.md` §6.3). The given names are put into the schema's spelling first (rule 54), so `notifyChanges(tables: ["USER_FILE"])` reaches the observers of `user_file`. The call takes effect immediately, also inside a transaction; the refetch then waits at the gate until that transaction ends. A view observer is reached through the view's name or through any of its base tables; the view's name is in the region of every statement that reads through the view (rule 36). Without a `ChangeTracker` (nothing was ever observed) the call does nothing and creates nothing.
32. `pollExternalChanges: Duration?` (default `nil`). When it is set, `ChangeTracker.activityChanged()` starts a polling task if none is running and a consumer is active. Consumers call it when they become active (an observer registers, a live object is created). Nobody stops the task from outside except `shutdown()`; it ends itself. Each tick begins with one synchronous step on `DatabaseActor` that asks whether the tracker and its database still exist and whether any consumer is still active; live objects are held weakly, so the registry learns that its last object is gone only when asked. If the answer is no, the same step clears `pollingTask` and `lastDataVersion`, and the task returns. Because no other task can run between the decision to end and the clearing of `pollingTask`, polling cannot stop under an active consumer: a consumer that becomes active before that step is found active by it, and one that becomes active after it finds no task and starts one. Otherwise the tick reads `getDataVersion()`; when the value differs from the previous reading the tracker reports `CommittedChanges(everything: true)`. `data_version` never changes for this connection's own commits, so polling never duplicates hook-driven refetches. The first reading after each start has nothing to be compared with and is reported as `CommittedChanges(everything: true)` as well. Treating it as a mere seed would lose a commit: a consumer's first fetch can run before that reading, another connection can commit between the two, and no later reading would differ from the seed. Measured on SQLite 3.54.0 with a stand-in for the tracker on LoomCore, two `Database` instances on one file, a 15 ms interval, and the second instance committing while the first subscribes, 150 rounds for each configuration in each of three runs: with the first reading reported, the observer received the outside commit in 150 of 150 rounds, in WAL mode and in `journal_mode=delete`, in every run; with the first reading kept as a seed, it never received it in 11, 0 and 6 of 150 rounds in WAL mode and in 2, 2 and 5 of 150 in `journal_mode=delete`. With the commit made by another process (`/usr/bin/sqlite3`) the observer received it in 40 of 40 rounds in either mode. The cost is one refetch per consumer at each start, which deduplication keeps silent. `lastDataVersion` is cleared when polling stops, so the rule applies to every start. A tick that arrives while a transaction is open waits at the gate like any statement; ticks cannot pile up, because the loop sleeps only after its read returned. A read that fails with `LoomError.core(.databaseClosed)` ends the task, and so does cancellation by `shutdown()`. A read that fails with anything else is skipped: the task sleeps and reads again, with `lastDataVersion` unchanged, so a later tick sees the change. `.busy` is the likely case. In a rollback-journal mode `PRAGMA data_version` fails with `SQLITE_BUSY` while another connection holds the file exclusively, which is the moment a change from outside is being written (measured on SQLite 3.54.0 in `journal_mode=delete`; in WAL mode the reading succeeds). Ending the task there would stop polling for good, since `pollingTask` would stay set.

### 6.9 Precision

33. Table-level: an observer whose region names `user_file` refetches on any change to `user_file`, including columns it did not read. Columns are recorded in `DatabaseRegion.tables` for diagnostics and future `preupdate_hook` support and are not consulted when matching.
34. Rowid-level: `observe(T.self, id:)` asks for the filter `RowFilter(table: T.tableName, rowIDs: [rowID])` when `T.primaryKeyIsRowID` is `true` and `T.rowID(of: id)` returns `rowID` (`02-identifiers.md` §3). Every fetch decides anew whether the filter is in force: it is, unless the relationship loads of that fetch read `T`'s own table. To know that, `observe(_:id:)` fetches through `findRecordingRelationships` (§3.4), which runs `T.loadRelationships(into:on:)` in a nested recording scope and so yields the region of the relationship statements on its own. The reads of that scope are also part of the region of the enclosing scope (`12` §6.3 rule 23), the one rule 3 records for the fetch, so the observer's region names the row's table and the relationship tables whether or not the filter is in force. Both regions are completed (rule 54) before the table is looked up in the relationship region. With the filter in force, an insert of a row with that rowid, an update of it and a delete of it match; other rows of the table do not, unless the transaction changed more than `ChangeBuffer.rowLimit` rows of the table, in which case every filter on it matches. Other tables in the region (relationships) stay table-level.

    The condition is there because the filter is sound only while the value depends on no other row of the table. `Node.children: [Node]` (`05-relationships.md` §6.3 rule 8) loads the children of node 1 from `node`. A commit that renames child 5 reports `node: {5}`, which the filter `(node, {1})` does not match, and the observer would keep the old children for good, not for a moment (measured against the update hook's output for an update, an insert and a delete of a child). The relationship region catches every read of that kind: a to-many back to the same table, a to-one whose target is a view over it (`02-identifiers.md` §6.13), and a relationship to another record type that is mapped to the same table. It is taken from what the statements read and not from the declarations, because a declaration does not say which tables a view reads. A fetch whose relationship statements did not run, because the row was missing or had no key to follow, does not depend on other rows, and its filter is in force; the change that gives the row such a key changes the row itself, and the refetch that follows records the wider region and drops the filter.
35. Every other key — `UUID`, text, composite, an integer key the macro cannot see (`02-identifiers.md` §6.4 rule 6) — and every identified view (`02-identifiers.md` §6.13) is observed at table level, and so is a rowid-keyed type whose relationships read its own table (rule 34): `observe(UserFile.self, id:)` refetches one row whenever `user_file`, `file` or `attributes` changes and delivers nothing when the row is equal. Narrowing these through the table's hidden rowid is on the roadmap (§12).
36. Views, joins and aggregates: the region is the union of every `SQLITE_READ` the statements report, across views' base tables, joined tables and subqueries. The view's own name is in the region too, as a whole-table entry, for every statement that reads through the view: SQLite names the view as the accessor of each read it expands from it, and LoomCore adds every accessor to the region (`12` §6.3 rule 19). For `fetchCount()` and `exists()` on a view that SQLite flattens this is the only way the name gets there, since SQLite then reports reads of the base table and none of the view (§5). A view over a view contributes every level the same way. The view's name matches only `notifyChanges`: no row change is reported under it. A virtual table in the region brings its shadow tables with it (rule 52).
37. `WITHOUT ROWID`: after each fetch the service compares the region's table names, without regard to ASCII case (rule 54), with the tables of `configuration.migrator?.schema` whose `withoutRowID` is `true`, and in DEBUG builds logs one warning per such table and database (`observing "<t>", a WITHOUT ROWID table: changes are not detected; call notifyChanges(tables:)`). Without a configured schema Loom cannot tell and logs nothing. This is the only warning observation logs. It names a table and holds neither an error nor a value, so the rule of `11-errors.md` §6.10 for warnings about errors has nothing to apply to here; a failed fetch is not logged at all (rule 23).
38. SQLite re-prepares a cached statement on its own, inside the first `sqlite3_step` of an execution, in two situations: after a schema change, and at every execution that follows a bind when the statement's plan depends on the bound value. The second holds for `LIKE ?` and `GLOB ?` on both measured libraries, and for a bound `LIMIT` on Apple's SQLite 3.54.0 and not on 3.43.2 (`03-query-dsl.md` §6.2 rule 9). `limit(_:)` binds its count, so on 3.54.0 every refetch of an observed query with a `limit` is compiled again by SQLite; `fetchOne()` renders the literal `LIMIT 1` and is not; whether `limit(_:)` should render a literal as well is `03-query-dsl.md` §12 Q11. Each time, the authorizer reports the statement's complete read set again, and LoomCore records the region afresh from those reports (`12` §6.3 rules 20–22), so a fetch is never given a region older than the statement it ran. Measured with an authorizer installed, three executions per statement: for `SELECT x FROM t WHERE y > ? LIMIT ?` on 3.54.0, and for `SELECT x FROM t WHERE x LIKE ?` on 3.54.0 and on 3.43.2, `SQLITE_STMTSTATUS_REPREPARE` rose by one per execution and the reads reported inside `sqlite3_step` were the ones reported at prepare; for `LIMIT 1` and `LIMIT 5 OFFSET ?` on both libraries, and for `LIMIT ?` on 3.43.2, the counter stayed at 0 and no read was reported after the prepare. As long as every execution of such a statement is a recorded one, the re-prepare costs no prepare of LoomCore's: the cache entry's region and counter are brought up to date when the statement returns to the cache (`12` §6.3 rule 22). An execution outside every recording scope between two recorded ones, as when the application also calls `fetch()` on the query it observes, leaves the entry's counter behind, and the next recorded use prepares the statement once more (`12` §6.3 rule 21). An observer's region is replaced as a whole by its next fetch and never patched in place.

### 6.10 Back-pressure and performance

39. `.bufferingNewest(1)` means a consumer that is slower than the commit rate sees the latest value when it resumes. The producer never suspends on the consumer.
40. Guidance: share one observation among views that need the same data; avoid one observer per list row and observe the list instead; for a single row prefer `observe(_:id:)`, which is rowid-precise on integer keys unless the type's relationships read its own table (rule 34); keep fetch closures small, as each commit touching the region reruns them in full; use `select` projections to shrink the fetch.
41. Cost of change tracking: one callback per changed row while it is installed, and row-by-row deletes for `DELETE` without `WHERE`. A database that never observes pays neither (Requirement 20).

### 6.11 SwiftUI wrappers

42. The wrapper's initializers run on every view update and only store values: the SQL text of `query.statement()`, the `id`, and a closure that produces the observation for a database. They start nothing.
43. There are two query initializers, not one, because the choice between the deduplicating and the plain `QueryProtocol.observe` is made by overload resolution where `Row` is concrete. Inside a single unconstrained initializer the call would always bind the plain overload, and a `@Fetch` of `Equatable` rows would re-render after every unrelated commit to its tables. At a property declaration the compiler prefers the initializer constrained to `Row: Equatable` whenever it applies.
44. `update()` runs on `MainActor` before each body evaluation. It computes `key = (sql, id, database.map(ObjectIdentifier.init))` and passes it to `FetchSubscription.subscribe(key:to:)`, together with the observation for the environment's database, or `nil` when there is no database. When the key equals `subscription.key` nothing happens. Otherwise `subscribe` stores the key, advances `generation`, cancels the running task, and, if it was given an observation, starts a new one. It writes only the `@ObservationIgnored` members `key`, `generation` and `task`: assigning an observed property during a view update would invalidate the view that is being updated.
45. The task is created with `Task.detached(priority: .userInitiated)`. It captures the subscription box weakly and the generation by value. A plain `Task {}` would inherit the task-locals that are current when `update()` runs. When SwiftUI updates the view inside a `MainActor` hop of a `write {}` body, those include the transaction token; the task's first `next()` would then throw by rule 29 and the wrapper would show `.failed` for a subscription that had no reason to fail (measured with stand-ins for the hooks of `12`: a plain task failed in 32 and in 70 of 100 such subscriptions in two runs, a detached task in none of 200). The task iterates the observation off the main actor and makes three kinds of calls on the box, each one hop to `MainActor`: `begin` before the first element sets `state = .loading` unless it already is, `deliver` assigns `value` and (once) `state = .loaded` for each element, and `fail` sets `state = .failed(error)`. Each of them compares the generation it is given with the box's and does nothing when they differ; `deliver` then returns `false` and the task ends. Cancelling the task is not enough for that: a cancelled consumer still receives an element that is already buffered (measured), so without the comparison the task of the previous key could assign its rows, and `.loaded`, after `update()` had subscribed to the new key. The task holds the box strongly for the duration of one such call and never while it waits in `next()`. `value` survives a re-subscription, so a list whose `id` changed shows the previous rows, not an empty frame, until the new rows arrive. When the sequence ends without an error, which means the database was closed, `value` and `state` stay as they are; a wrapper that subscribed to a database already closed therefore stays in `.loading` (rule 26).
46. With no database in the environment no task starts and the state stays `.loading`. `Database.open` is `async`, so the first frames of an app legitimately have none; when the environment value becomes non-`nil` the key changes and rule 44 subscribes. A view tree that never receives a database stays in `.loading` (§12). When the environment value becomes `nil` after a subscription has delivered, the key changes and the task is cancelled, and `value` and `state` stay as they were: `update()` cannot assign an observed property (rule 44), and the last rows are what the view shows until a database appears again. The task started then sets `.loading`.
47. SwiftUI releases the `@State` box when the view leaves the hierarchy. Its `deinit` cancels the task; cancellation makes the pending `next()` return `nil`, the loop ends, the iterator is dropped, and rule 5 unregisters the observer. The weak capture in rule 45 is what allows the box to be released at all: a task that called one long-running method on the box would hold it for as long as the method ran.
48. The `id` parameter exists because `SQLStatement.binders` are closures and cannot be compared. A query whose bound values change without an `id` change keeps the old subscription. This is documented on the initializer.
49. `FetchOne(_:id:)` uses `Database.observe(Row.self, id:)` and inherits its precision (rules 34–35); its key is `(Row.tableName, id, database)`.
50. `DynamicProperty.update()` is a nonisolated protocol requirement that SwiftUI calls on the main thread. The wrappers are `@MainActor` types and conform with `@preconcurrency DynamicProperty`, which checks that assumption at run time instead of rejecting the conformance.

### 6.12 Combine

51. No Combine API ships in 1.0. Combine offers `Publisher.values` (publisher → sequence) but no sequence → publisher bridge. A `ValueObservation.publisher` under `#if canImport(Combine)` is a roadmap item (`13-roadmap.md`).

### 6.13 Virtual tables

52. SQLite reports a read of a virtual table under the virtual table's name and a write to it under the names of its shadow tables: a `MATCH` query on the FTS5 table `note_fts` records `note_fts`, and an insert into it changes rows of `note_fts_content`, `note_fts_docsize` and `note_fts_data`. The two sets of names never meet. Every recorded region is therefore completed before it is stored: for each virtual table it names, that table's shadow tables are added as whole-table entries (`ChangeTracker.complete`). `ObservationService` does this for every fetch (rule 3) and `LiveRegistry` for every by-id fetch (`08-live-objects.md` §6.3 rule 13). Matching is unchanged (rule 14): a batch that names `note_fts_data` marks the observer because its region contains `note_fts_data`. Shadow tables match at table level only. Their rowids belong to the module and say nothing about the rows of the virtual table, and no `RowFilter` names a shadow table. A recorded region can hold some of the shadow tables already, with column names: a module that prepares statements of its own while the recorded statement steps has those reads recorded too, and FTS5 does so on the first execution of a query and not on later ones (`12` §6.3 rule 19; measured: `note_fts_idx` and `note_fts_content` on the first execution, nothing on the second). The whole-table entries added here absorb them, so the completed region is the same for every execution. The region as `recordingReadRegion` returns it is not, which is why a test that compares recorded regions for equality uses ordinary tables (§11).
53. The tracker takes the table kinds from `tableList(schema: "main")`. A row with `type == "virtual"` is a virtual table; a row with `type == "shadow"` belongs to the virtual table whose name is the shadow table's name up to its last underscore (`note_fts_docsize` → `note_fts`, `rt_node` → `rt`), which is the rule SQLite applies when it marks a table as shadow. An ordinary table that only shares the prefix (`note_fts_log`) has `type == "table"` and is left alone. The list is read inside the fetch's transaction when a region names a table that is not classified yet, and replaces the previous classification as a whole. Region names the list does not contain (table-valued functions such as `json_each`) are remembered as classified, so they cause no further read. A database whose tables all exist when its first observer starts is read once; a table created later costs one more read when it first appears in a region. The classification lives as long as the tracker. Whether a name is classified is decided without regard to ASCII case (rule 54). Limits:
    - A table that is dropped and re-created under the same name as a different kind while the tracker exists keeps its first classification. Schema changes of that sort belong in a migration, which runs before the tracker is created; `notifyChanges` covers the rest.
    - An external-content FTS5 table is observed through its index: the shadow tables that the triggers on its content table write. A change to the content table that no trigger forwards reaches only the fetches that read the content table themselves.
    - A virtual table whose module keeps its data outside shadow tables reports nothing (§6.7).
    - Virtual tables of `temp` and of attached schemas are ignored, like every change outside `main` (rule 7).

### 6.14 Table names

54. SQLite matches the names of tables and views without regard to the case of the ASCII letters, and it does not report one spelling. The update hook, and a `SQLITE_READ` that names a column, give the name as the schema spells it. A `SQLITE_READ` without a column (`COUNT(*)`, `EXISTS`, a join that reads no column) and the accessor of rule 36 give it as the statement spells it. Measured on SQLite 3.54.0 for a table created as `"User_File"`: `SELECT x FROM user_file` reports `User_File`, `SELECT COUNT(*) FROM USER_FILE` reports `USER_FILE`, and a row inserted through either statement is reported as `User_File`. Matched as reported, the count observer of that example would never refetch. `ChangeTracker.complete` therefore rewrites every name of a region to the schema's spelling. It takes the spellings from the table list it already reads to classify virtual tables (rule 53), which lists tables and views alike: a name is looked up with its ASCII letters folded to lower case, and a name the list does not hold stays as it is. Only the letters `A` to `Z` fold, as in SQLite, for which `"É"` and `"é"` are two tables (measured); Swift's `lowercased()` is not that comparison (`09-schema-and-migrations.md` §6.18 rule 59 states the same rule for the migrator). After completion regions hold the schema's spelling, which is also what the update hook puts into a batch, and rule 14 compares with `==`. Three further names go through the same lookup, by `ChangeTracker.canonicalName`: the names given to `notifyChanges(tables:)` (rule 31), the table of a row filter (rule 34), and `T.tableName` of a live type (`08-live-objects.md` §6.3 rule 11). `canonicalName` uses the classification read last and does not touch the database. A table created since then, which no region has named yet, is therefore used as given; no observer can depend on it, because the first region that names it causes the next reading. Loom's own statements quote `T.tableName` as it is, and the migrator creates the table under that spelling, so on a database Loom created nothing is rewritten. The rule matters for raw SQL in a fetch closure, for a schema written by hand, and for callers of `notifyChanges`. The names are not folded in `rowDidChange` instead, because that would add work to every changed row (rule 7), while completion runs once per fetch.

### 6.15 Ownership

55. A `Database` holds its services, and a service refers to its database weakly (LoomCore's `Service.database`). `ChangeTracker` holds its consumers. A consumer stores no reference to the tracker: it asks for `database?.service(ChangeTracker.self)` each time it needs it, for `complete`, `canonicalName` and `activityChanged`. The polling task holds the tracker weakly and takes the database from it for the length of one tick. Fetch tasks and refresh passes hold the database while they run. An `Observer` holds the database through its `refetch` closure, and a live object holds it directly (`08-live-objects.md` §6.2 rule 8), so a database with a registered observer or a referenced live object is never released (`10-database-and-configuration.md` §6.8). When neither is left and the application drops its last reference without calling `close()`, the database is released, and with it the tracker and both consumers, because nothing else refers to them. `shutdown()` is not called on that path and nothing needs it: no stream is open and no pass is running. The polling task finds no tracker at its next tick and ends (rule 32). A consumer that stored the tracker would form a cycle with it; the pair would outlive the database, with the polling task ticking for nobody. Measured with stand-ins for the hooks of `12`, polling on: the database stayed alive while an observer or a live object existed, and database, tracker and both consumers were released once both were gone, without `close()`.

## 7. Safety defaults

| Default | Value | Override |
|---|---|---|
| Deduplication | on for `Equatable` values; a consumer never reads two consecutive equal values | `includingDuplicates()`, `removingDuplicates(by:)` |
| Buffering | `.bufferingNewest(1)` | none |
| Observer of a stream that has ended | never left registered, in either order of registration and termination | none |
| Change tracking (hooks, authorizer) | off until the first observer or live object of a database; then on until `close()` | none |
| Truncate optimisation | off while change tracking is installed (deletes without `WHERE` run row by row) | none; documented cost |
| Change buffer | bounded: 1 000 rowids per table and scope, then "whole table" | none |
| Awaiting an observation inside a transaction | refused with `.unsupported`; a `Task {}` created inside the scope counts as inside it while the scope is open | none; consume in a task created outside the scope or in `Task.detached` |
| Subscribing to a closed database | the sequence ends normally, without a value | none |
| Rowid precision of `observe(_:id:)` | on for integer keys; off for a type whose relationships read its own table | none |
| Table and view names | matched without regard to ASCII case | none |
| External change polling | off; when on, the first reading after each start counts as a change, and a reading that fails is skipped, not fatal | `DatabaseConfiguration.pollExternalChanges` |
| `WITHOUT ROWID` observation | allowed, DEBUG warning once per table | `notifyChanges` |
| Virtual tables with shadow tables (FTS5, rtree) | observed at table level through their shadow tables | none |
| Virtual tables without shadow tables | not observed | `notifyChanges` |
| Refetch priority | `.userInitiated`, detached | none |
| A failed fetch | ends the observation with the error; no retry, nothing logged | subscribe again |
| Fetch isolation | deferred transaction, region recording on | none |
| `@Fetch` without a database | `.loading`, subscribes when one appears | none |
| `@Fetch` task | detached from the task-locals of the code that updated the view; a replaced subscription assigns nothing | none |

## 8. Errors

| Situation | Error | Where |
|---|---|---|
| Unbound query observed without `on:` | `LoomORMError.unboundQuery` | first `next()` |
| `next()` awaited inside a transaction scope of the same database, or in a `Task {}` created inside one while it is open | `LoomORMError.unsupported(…)` | that `next()`; sequence ends |
| Fetch throws (SQL, decode) | the thrown error, unchanged: a `LoomError`, a `DecodingError` from a JSON column (`11-errors.md` §6.3), or whatever the fetch closure threw | `next()`; sequence ends |
| The fetch's statement is interrupted by `Database.interrupt()`, or waits longer than `busyTimeout` | the `LoomError` (`sqlite == .interrupt`, `.busy`), unchanged | `next()`; sequence ends; no retry (rule 23) |
| The table-kind lookup of rule 53 throws | the `LoomError`, unchanged | `next()`; sequence ends |
| Database closed while observing, by `close()` or by LoomCore after a failed rollback | none; `next()` returns `nil` | |
| Subscribing to a closed database, or closing between `makeAsyncIterator()` and the registration | none; `next()` returns `nil` without a value | |
| A commit fails after SQLite ran the commit hook | none; one refetch, nothing delivered when deduplicating | |
| A polling read fails for a reason other than a closed database | none; the tick is skipped | |
| Task cancelled, iterator dropped | none; `next()` returns `nil` | |
| `notifyChanges` on a closed or never-observed database | none; no-op | |
| `@Fetch` / `@FetchOne` observation fails | `projectedValue == .failed(error)`; last value kept | |

Observation introduces no new `LoomORMError` case.

## 9. Interaction with other specs

- `02-identifiers.md` §3, §6.13: `rowID(of:)` and `primaryKeyIsRowID` decide rowid precision together with the relationship condition of rule 34; identified views are observed at table level.
- `03-query-dsl.md` §3: `QueryProtocol.observe(on:)`; `QueryProtocol.statement()` provides the SQL used as the `@Fetch` key; fetches run in `db.cached {}`, so recorded regions are stored on cached statements. §6.2 rule 9: `limit(_:)` binds its count, and SQLite 3.54.0 compiles such a statement again at every execution (rule 38 here).
- `04-writes.md`: all writes go through LoomCore on the same connection and are observed; `update` never changes a primary key (rule 34 relies on it); Loom never emits `REPLACE` (§6.7, `04` §6.6).
- `05-relationships.md`: relationship loads run inside the fetch's transaction and therefore inside the recording scope; their tables join the region. A by-id fetch records them in a nested scope of their own, to learn whether they read the type's own table (rule 34); a to-many from a type to itself (`05` §6.3 rule 8) and a to-one whose target is a view over the type's table are the cases.
- `06-repositories.md` §3: `observeAll`, `observe(_ query:)`, `observe(_ id:)` forward to the entry points defined here.
- `08-live-objects.md`: `LiveRegistry` is the second `ChangeConsumer`; `notifyChanges` and polling reach both, both complete their regions through `ChangeTracker.complete` (§6.13, §6.14), and both fetch by id through `findRecordingRelationships` (§3.4).
- `09-schema-and-migrations.md`: `withoutRowID: true` tables are the ones rule 37 warns about. `Schema` does not describe virtual tables; they are created in `Migrator.seed` and in one migration (`09` §6.19 rule 60), which is why rule 53 reads the table list. Names are matched without regard to ASCII case there as here (`09` §6.18 rule 59).
- `10-database-and-configuration.md`: `pollExternalChanges`; `read {}` is the transaction a fetch runs in; `loomDatabase` environment value; `close()` (§6.8; a subscription that meets a closed database ends normally, rule 26); §6.7 states the detached-task rule for all of Loom's background tasks (rule 4 here), the wrapper task of rule 45 included.
- `11-errors.md` §6.3: what a fetch can throw, `DecodingError` from a JSON column included; it reaches the consumer unchanged (§8). §3: `LoomORMError.isBusy(_:)`. §6.10: the rule for warnings; observation logs one, which holds no error (rule 37).
- `12-loomcore-changes.md`: §3.1 (hooks, `usesChangeTracking`, savepoint callbacks, `isChangeTrackingInstalled`), §6.1 rule 1 (nothing is installed on a closed database, rule 2 here) and rule 6 (commits that fail, rule 19 here), §3.2 (`DatabaseRegion`, `recordingReadRegion`), §6.3 rule 19 (view names, absorbing whole-table entries, module-internal reads), rules 20–22 (regions of cached statements, also of those SQLite re-prepares, rule 38 here) and rule 23 (nested recording, whose reads the enclosing scope records as well, rule 34 here), §3.4 (`getDataVersion`), §3.8 and §6.5 rule 30 (`isInTransaction`, which rule 29 relies on for sibling tasks and for unstructured tasks), §3.10 and §6.5 rule 28 (`service(_:)`, shutdown on close and on the failed-rollback path), §6.2 rule 16 (rows of a dropped table), §3.15 (test support: `statementStatistics`, and `recordingExecutedSQL` with `allTasks: true` for the statements of Loom's own tasks, §11).

## 10. Prior art and rationale

| Source | Taken | Rejected or adapted |
|---|---|---|
| GRDB `ValueObservation` | authorizer-recorded regions; `SQLITE_IGNORE` on `SQLITE_DELETE` to defeat truncation; per-savepoint event buffering; commit-time refetch with coalescing; `removeDuplicates`; `notifyChanges(in:)` | Snapshot hand-off to a reader pool: Loom has one connection, so the refetch runs on the writer after the commit. Per-statement region pre-filtering: table-level matching is enough without a pool. |
| Blackbird | `PRAGMA data_version` polling for other connections | Truncate detection via `sqlite3_changes` after each statement: it needs an extra call per statement and a table name the change count does not carry; the authorizer is cheaper and exact. |
| RelationalSwift `ObservationService` | update-hook service, per-transaction batching, rollback discard, `AsyncStream` with `onTermination` cleanup, the test matrix in §11 | Per-table orchestrators refetching `SELECT *` for every observer: replaced by per-observer regions and fetch closures; synchronous refetch inside `transactionDidCommit`: not possible from SQLite's commit hook, replaced by scheduled tasks. |
| Room / Drift / SQLDelight | table-level invalidation; `distinctUntilChanged` on by default | Query keys derived from table lists declared by hand: the authorizer derives them. |
| ObjectBox | one notification per transaction, coalesced; observers see the latest state | |
| SQLiteData `@FetchAll` / GRDBQuery | `DynamicProperty` wrappers, `Environment` database, re-subscription on request change | Request equality via value-typed bindings: LoomCore binders are closures, hence the `id` parameter. |

Why not column-level precision: `sqlite3_update_hook` does not say which columns changed. `sqlite3_preupdate_hook` does, but it is not public API on Apple platforms. Both measured libraries, Apple's SQLite 3.54.0 (the macOS 27 system library) and Apple's SQLite 3.43.2 (the library of the iOS 18.6 simulator runtime), are compiled with `SQLITE_ENABLE_PREUPDATE_HOOK` and export the symbol, and on both a program that declares the prototype itself links and receives the callback (measured). Neither SDK header declares the function: in the `sqlite3.h` of the macOS SDK and of the iOS simulator SDK its name occurs only in a comment. The oldest supported system library (iOS 17.0, macOS 14.0) was not run. Columns are recorded now so the matching rule can tighten later without changing the public API.

Why hooks instead of `transactionDidCommit`: the existing service callbacks fire only for `db.transaction` bodies; autocommit writes, which are the common case for single-row updates, would be invisible.

Why one tracker and two consumers: observation and live objects need the same information at the same moment. Two services that each buffered every row change would do the per-row work twice; one buffer with two readers does it once and keeps the bound of Requirement 21 in one place.

Why lazy installation: the authorizer turns `DELETE FROM t` into a row-by-row delete and the update hook adds a callback per changed row. An app that uses Loom only as a typed query layer should not pay for observers it never creates.

Why shadow tables are added to the region and not folded into the change batch: the mapping from a shadow table to its owner has to be read from the database, and no SQL may run inside the hooks that build a batch (Requirement 19). A fetch is the one place where the tracker both meets a new table name and is allowed to run a statement. Matching by name prefix alone, without the table list, was rejected: a region that names `user` would then match every change to `user_file`.

Why two comparisons for deduplication: with a one-element buffer, only the consumer knows which value it read last. Comparing in `next()` alone would wake the consumer for every refetch, most of which change nothing; comparing in the producer alone lets a slow consumer read A, miss B, and read A again. The alternative that needs a single comparison is a hand-written one-slot mailbox in place of `AsyncThrowingStream`, which the producer could ask for the value last taken; it is kept in reserve (§12).

Why registration tolerates either order: a subscription starts with one unstructured task and ends with another, and the language gives no order between two tasks that hop to the same actor. A consumer that is cancelled before its first `next()` creates both within microseconds. Cancelling the registration from the termination handler, and checking for that cancellation in the same actor step that registers, makes the outcome the same in both orders; an observer that slipped through would refetch on every commit and keep its database open for the rest of the process.

Why a closed database ends an observation normally in every case: the registration runs in a detached task, so whether it reaches the actor before or after a `close()` that the program issued "later" is not something the program controls. An error for the subscription that lost that race, and the end of the sequence for the one that won it, would make one program behave in two ways. Ending normally is what an observation does on close anyway, and a consumer has to handle it.

Why the relationship condition of rowid precision is read from the region: the declarations name target types, not tables. A to-one target can be a view, and which tables a view reads is known to SQLite alone; two record types can be mapped to one table. The authorizer reports what the relationship statements read in every one of these cases, so recording them apart from the row statement answers the question exactly and needs no new generated member. The alternative that needs no nested scope, dropping precision for every type that has any relationship, would make a single-row update of an `Int`-keyed type with children in another table refetch every observer of that type.

Why names are rewritten in the region and not folded in the hook: the hook runs once per changed row, the completion once per fetch. Folding in `notifyChanges` alone would not be enough, because SQLite itself reports two spellings of one table to the authorizer.

Why every error ends an observation, a busy database included: an observation that retried on its own would have to pick a delay and a limit for a consumer it knows nothing about, and would hide a locked database from the one piece of code that can react to it. The consumer gets the error and `LoomORMError.isBusy(_:)`. Live objects have no consumer to hand an error to, so the registry retries there (`08-live-objects.md` §6.3 rule 16).

Why the wrapper task is detached and carries a generation: it is started from `update()`, which SwiftUI may call inside any task, a transaction body included, and it can be replaced while an element is on its way to it. Detaching removes the first dependency, the generation the second; neither needs a lock, because the box is only touched on `MainActor`.

## 11. Test plan

All suites use `Database.openInMemory(configuration:)` with the running-example schema (items that need a constraint it lacks name their own tables), Swift Testing, and a `collect(_:)` helper that iterates an observation into an array inside a `Task` and is cancelled by the test.

Refetches and polling run in Loom's own detached tasks. `recordingExecutedSQL` records the calling task and the tasks that inherit its task-locals, which are its child tasks and an unstructured `Task {}` created inside its body; it does not record a detached task. Called with `allTasks: true` it records every statement stepped on the database by any task while its body runs (`12` §3.15). A test that asserts which statements a refetch, a polling tick or a refresh pass ran records with `allTasks: true` and awaits `idle()` inside the recorded body. The list then holds LoomCore's own transaction statements with their exact texts; a fetch is `BEGIN DEFERRED TRANSACTION`, its statements, `COMMIT TRANSACTION`. One such scope can be open on a database at a time, so these tests do not nest it. Tests that assert only "a refetch ran" or "nothing ran" compare the database-wide `statementStatistics` (`prepares + cacheHits`, which does not count LoomCore's transaction statements) before and after, once the service is idle. `ObservationService` and `LiveRegistry` each have an internal `idle()` for tests that suspends until no fetch is in flight and nothing is marked. The first recorded fetch on a database also runs the table-list read of rule 53; tests that compare statistics or list statements take their baseline after it. Tests that need a particular arrival order on `DatabaseActor`, or a consumer that is busy at a particular moment, use internal test gates (an `AsyncStream` the code under test awaits at a named point).

**`ChangeTrackerTests`**
- lazy installation: after `open`, a migration and CRUD calls, `isChangeTrackingInstalled` is `false`; it becomes `true` with the first `makeAsyncIterator()` or `db.live(…)`, and `false` again after `close()`.
- no tracking, no cost: without tracking, `DELETE FROM "user_file"` reports no row changes to a test service (truncate optimisation intact).
- one buffer: with an observer and a live object on the same table, a test hook counts one `record` per changed row.
- bound: a transaction that inserts `rowLimit + 1` rows yields `.all` for the table; one that inserts `rowLimit` rows yields `.rows` with all of them; memory does not grow past the limit (frame entry count asserted).
- `ChangeBuffer`: `record` / `push` / `mergeTop` / `dropTop` / `collapse` / `takeAll` / `reset` sequences, `.all` absorbing `.rows` on merge and on collapse.
- frames out of step (rule 8), by direct calls on a tracker with one frame and one recorded row: `savepointDidRelease(depth: 2)` leaves one frame with that row; `savepointDidBegin(depth: 3)` pushes nothing; after `savepointDidBegin(depth: 2)` and a second recorded row, `savepointDidRollback(depth: 3)` leaves one frame that holds both rows. End to end: the first `live(…)` of a database is called inside a nested `write {}` that then throws, and the outer `write {}` commits → no crash, and the outer scope's changes are delivered.
- changes with `database != "main"` (a `TEMP` table) are ignored.
- polling runs only while a consumer is active: the statistics do not move over several polling intervals before the first observer and after the last one unregistered, and move while one is registered. Recorded with `allTasks: true` over several intervals, once the refetch that follows the first reading is done and with no write in between, the statements are `PRAGMA data_version` and nothing else.
- polling, stop and start (rule 32): the last observer unregisters and a new one registers before the next tick → the same task goes on and the statistics keep moving; the new one registers after the tick that ended the task → a new task starts and its first reading is reported.
- polling, failed reading: on a file in `journalMode = .delete` with a 1 ms busy timeout, a second connection holds `BEGIN EXCLUSIVE` over several intervals, commits a change and releases the file → the observer on the first connection receives the change; polling did not end.
- commit hook followed by rollback (rule 19): inside `db.write {}` a row is inserted into `user_file`, then `connectionWillCommit()` and `connectionDidRollback()` are called on the tracker directly, in the order SQLite calls them for a commit that fails after its hook, and the body throws. The failure itself cannot be produced in a test (`12` §6.1 rule 6). Expected: the buffer is one empty frame; a deduplicating observer of `user_file` refetches once (statistics) and emits nothing; the same observer with `includingDuplicates()` emits the unchanged rows once; a live `UserFile` is fetched once and `withObservationTracking` on its `value` does not fire.
- `COMMIT` that fails before the hook (rule 19): a `db.write {}` whose body inserts a child row without its parent, into a table whose key is `DEFERRABLE INITIALLY DEFERRED`, throws the foreign-key error; no batch is delivered and no refetch runs. By direct calls: rows recorded, no callback, then `connectionWillCommit()` → one batch that holds those rows.
- names (rule 54), on a table created by raw SQL as `"User_File"`: `complete` turns a region `{USER_FILE: {}}` into `{User_File: {}}`; an observer of `SELECT COUNT(*) FROM USER_FILE` emits after `INSERT INTO user_file …`; `notifyChanges(tables: ["user_FILE"])` reaches it; `canonicalName("été")` does not return `"Été"` for a table of that name.
- ownership (rule 55): a database with polling on has an observer and a live object, and the test drops its own reference without `close()` → a weak reference to the `Database` stays set. The consuming task is cancelled and the live object released → within a few polling intervals the weak references to the `Database`, the `ChangeTracker`, the `ObservationService` and the `LiveRegistry` are all `nil`.
- polling, first reading: with a test gate holding the polling task before its first reading, an observer delivers its first value, a second `Database` on the same file commits a change, and the gate opens → the observer delivers the changed value. The same after polling stopped (last observer gone) and started again with a new observer.
- table kinds (rule 53): with an FTS5 table `note_fts`, an external-content FTS5 table `ext`, an rtree `rt` and an ordinary table `note_fts_log`, `complete` turns `{note_fts}` into itself plus `note_fts_config`, `note_fts_content`, `note_fts_data`, `note_fts_docsize`, `note_fts_idx`; `{rt}` into itself plus `rt_node`, `rt_parent`, `rt_rowid`; and leaves `{note_fts_log}` and `{user_file}` unchanged.
- table-kind reads: the first region costs one `tableList` statement and later regions over known tables none; a region naming `json_each` costs one more and the same region again none; a virtual table created afterwards costs one when it first appears in a region.

**`ObservationServiceTests`**
- initial emit, empty table → `[[]]`; initial emit, existing rows.
- insert, update, delete each produce one emission; multiple sequential autocommit writes produce one emission each (RelationalSwift "sends multiple events").
- change outside region: observing `user_file` and inserting into `user` emits nothing and runs no refetch (the statistics grow by the insert only).
- joined fetch: observing `user_file JOIN file` emits on a `file.path` update.
- aggregate fetch: `fetchCount()` emits when a row is inserted, not when a row is updated and the count is unchanged (deduplication).
- view fetch: observing `CustomerEvent` emits when `attributes.key` changes. Observers of `fetchCount()` and of `exists()` on `CustomerEvent`, and an observer of a view defined over `v_custom_data`, are each reached by `notifyChanges(tables: ["v_custom_data"])` (one refetch each).
- cascade: test tables `parent` and `child` with `child.parentID` declared `onDelete: .cascade` (the running example uses `RESTRICT`); deleting a parent emits for an observer that reads `child` only. The same pair with `.setNull` emits as well.
- one transaction, many writes → one emission with the final state (RelationalSwift "batches changes").
- rollback discards: a throwing `db.write {}` emits nothing and runs no refetch.
- savepoint rollback discards subset: outer `db.transaction` inserts A, nested `db.transaction` inserts B and throws, outer commits → one emission containing A, and an observer whose region covers only B's table emits nothing.
- savepoint release merges: nested scope returning normally → its changes reported at the outer commit.
- statement-level abort: inside `write {}`, a multi-row `UPDATE` that fails on a unique constraint is caught and the transaction commits with no other write → observers of the table refetch once and emit nothing.
- coalescing under rapid commits: 100 autocommit inserts while the fetch is artificially slow (a fetch that awaits a test gate) → emissions strictly fewer than 100, last emission has 100 rows, no emission out of order.
- duplicates: an `UPDATE` that writes the same values emits nothing; `includingDuplicates()` emits; a tuple projection emits; the same projection with `removingDuplicates(by:)` does not.
- `db.observe` overloads: an `Equatable` value deduplicates, a non-`Equatable` struct does not (asserted through emission counts).
- autocommit write outside any transaction emits.
- raw `db.exec("DELETE FROM user_file")` (truncate path) emits an empty list.
- raw `REPLACE INTO` on a test table `account` (`Int` key, `@Column(unique: true) var email`) that removes the row with rowid 1 through the conflict on `email` and inserts the replacement under a new rowid: a table-level observer emits; `observe(Account.self, id: 1)` does not until `notifyChanges`. The same for `UPDATE OR REPLACE "account" SET "email" = … WHERE "id" = 2`, and for a plain `INSERT` into a hand-written table whose `email` column is declared `UNIQUE ON CONFLICT REPLACE`.
- empty commits: `read {}` and a `write {}` whose body only reads deliver nothing and start no refetch.
- cancellation unregisters: cancel, assert `isActive == false` on the service, write, assert no further emission and no refetch (RelationalSwift "can be cancelled", "cancelled before first event").
- iterator drop unregisters: let the `for` loop break, assert `isActive == false`.
- termination before registration: 300 iterators created and dropped at once while `DatabaseActor` is kept busy, and 300 consumer tasks cancelled before they reach `for try await`, leave `isActive == false` once the service is idle. The same with a test gate that lets the unregistration task reach the actor before the registration task: no observer is registered, no fetch runs.
- terminated stream found by a fetch: with the unregistration task held back by a test gate, the next fetch of a dropped iterator's observer unregisters it (`isActive == false`) and no further fetch runs for it.
- slow consumer, value restored: the consumer reads A and is held; commits produce B and then A again; the consumer is released and a third commit produces C → the consumer reads A, C. Held again after C with commits producing D and then C: the consumer receives nothing until a later commit produces E. With `includingDuplicates()` the first sequence delivers A again and the second C again: A, A, C, C, E.
- FTS5: an observer of `SELECT … FROM "note_fts" WHERE "note_fts" MATCH ?` emits after an insert into `note_fts` and after a delete from it. An observer of the external-content table `ext` emits after an insert into its content table `note` whose trigger writes the index. An observer of the rtree `rt` emits after an insert into `rt`. An observer of the ordinary table `note_fts_log` neither emits nor refetches after a write to `note_fts`.
- dropped parent table: test tables `parent` and `child` with `child.parentID` declared `onDelete: .cascade` and rows in both; raw `DROP TABLE "parent"` with `foreign_keys` on emits an empty list for an observer that reads `child` only.
- dropped child table: a hand-written `child` whose key is `DEFERRABLE INITIALLY DEFERRED`; inside one transaction a child row without its parent is inserted and `DROP TABLE "child"` runs → the commit succeeds, an observer of `child` refetches and ends with SQLite's `no such table: child`, an observer of `user` is not marked. Without the pending violation the drop marks nobody.
- error terminates: a fetch that throws on the second run ends the sequence with that error; the service has no observer left.
- unbound query: `UserFile.all().observe()` ends with `.unboundQuery`; no service is created.
- awaiting inside a transaction: `db.write { _ in try await iterator.next() }` throws `.unsupported` and returns (a test timeout guards against the deadlock); the same for `read {}`; an iterator created inside `write {}` and awaited after it works; after the throw the iterator returns `nil` and its observer is unregistered.
- awaiting from a sibling task: inside one `db.write {}`, `async let a` holds a nested `db.write {}` open on a test gate and `async let b` calls `iterator.next()` while it is open → `b` throws `.unsupported`, the gate opens, the outer scope commits (test timeout as above).
- unstructured task inside a scope (rule 29): a `write {}` body creates a `Task {}` that iterates an observation of the same database, and then awaits a test gate that the task opens when its first `next()` has returned or thrown → that `next()` throws `.unsupported` (test timeout as above). The same body with `Task.detached` and no gate → the task receives the committed value after the scope.
- subscription started while another task holds `write {}`: the first value contains that transaction's rows.
- `notifyChanges(tables: ["user_file"])` emits for a `user_file` observer and not for a `user` observer; `notifyChanges(in: UserFile.self)` is equivalent; `notifyChanges(tables: ["v_custom_data"])` reaches a `CustomerEvent` observer; on a database without observers it creates no service (`service(ChangeTracker.self) == nil`).
- `data_version` polling: open a second `Database` on the same file, configure `pollExternalChanges = .milliseconds(20)` on the first, write through the second, expect an emission on the first within one second; with polling off, expect none.
- close ends streams: `close()` makes `next()` return `nil` for every active observation (RelationalSwift "cleans up after service shutdown"); closing with a refetch in flight neither crashes nor throws. A `shutdown()` delivered the way LoomCore's failed-rollback path delivers it ends the streams the same way.
- closed database (rule 26): subscribing after `close()` ends normally without a value, and afterwards `service(ObservationService.self)` and `service(ChangeTracker.self)` are `nil`. With the registration task held at a test gate until `close()` has run, the result is the same.
- nothing created by a termination (rule 5): on a database without services, an iterator is created and dropped with its registration task held at a test gate until the handler has cancelled it → afterwards `service(ObservationService.self) == nil` and `isChangeTrackingInstalled == false`.
- interrupt (rule 23): `Database.interrupt()` while a refetch is inside a long statement ends that observation with a `LoomError` whose `sqlite` is `.interrupt`, and the service has no observer left.
- `WITHOUT ROWID` table: observing emits the initial value and does not emit on write; `notifyChanges` makes it emit; the DEBUG warning is logged once.
- rowid precision: observe `User` id 1, update `User` id 2 → no emission and no refetch; update id 1 → emission; delete id 1 → `nil`; re-insert with rowid 1 → row; a transaction updating more than `rowLimit` other users → one refetch, no emission.
- rowid precision and relationships (rule 34), on test tables: `Node` (`Int` key, `parentID: Node.ID?`, `children: [Node]`) with root 1 and child 5: `observe(Node.self, id: 1)` emits after an update of row 5, after an insert of a second child and after a delete of row 5, and its observer has no row filter after the first fetch. `Order` (`Int` key, `items: [OrderItem]` in another table): the observer of order 1 keeps its filter; updating order 2 runs no refetch, inserting an item of order 2 runs one and emits nothing.
- `observe(_:id:)` on a `UUID` table: updating another `user_file` row refetches and deduplication suppresses the emission. Recorded with `allTasks: true`, the refetch is `BEGIN DEFERRED TRANSACTION`, the row statement `… FROM "user_file" WHERE "user_file"."id" IN (?)`, the `file` and `attributes` batches of §5, and `COMMIT TRANSACTION`.
- `observe(_:id:)` on an identified view refetches when a base table changes.

**`RegionTests`**
- `recordingReadRegion` around each fetch in §5 returns exactly the listed tables and columns. Recorded regions are compared for equality on ordinary tables and views only (rule 52).
- FTS5: the region recorded for the first execution of the `MATCH` statement of §5 is a superset of the one recorded for the second, and `ChangeTracker.complete` returns equal regions for both.
- `findRecordingRelationships` (rule 34): for `UserFile` the relationship region is `file` and `attributes` and does not name `user_file`; for `Node` it names `node`; for a row without relationships to follow, and for a missing row, it is empty. The region of a `recordingReadRegion` scope around the call names `user_file`, `file` and `attributes`: the reads of the nested scope are part of the enclosing one (`12` §6.3 rule 23), also on a second call, when every statement comes from the cache.
- a cached statement served on the second run returns the same region without a further prepare by LoomCore (`statementStatistics.prepares` unchanged, `cacheHits` grown).
- a statement cached before tracking was installed obtains a region on first recorded use.
- after `ALTER TABLE "user_file" ADD COLUMN`, the next recorded fetch of a cached statement reports the region of the re-prepared statement.
- a statement that SQLite compiles again at every execution (rule 38): `db.from(User.self).limit(10)` and `db.from(File.self).where { $0.path.like("a%") }`, each fetched three times under `recordingReadRegion` → the three regions of each are equal, and the second and third fetch add no prepare (`statementStatistics.prepares` unchanged, `cacheHits` grown), whether or not the library re-prepares the statement. With one fetch of the same query outside every recording scope between two recorded ones, the recorded regions are equal as well.
- `formUnion` merges column sets, and a whole-table entry absorbs a column set in either order; `intersects` is `true` for a change on a listed table and `false` otherwise; the view region includes its base table and the view's own name, for `fetch()` and for `fetchCount()`.

**`FetchWrapperTests`** (SwiftUI; a test `View` hosted in an `NSHostingView` / `UIHostingController` inside an off-screen window, with the main run loop pumped between steps)
- `@Fetch` reaches `.loaded` with the current rows; an insert re-evaluates `body` with the new rows on `MainActor`.
- deduplication binding: `@Fetch` of `Equatable` rows does not re-evaluate `body` after a commit that leaves its rows unchanged; a tuple-row `@Fetch` does.
- `@FetchOne(UserFile.self, id:)` shows the row, then `nil` after delete, then the row after re-insert.
- changing `id:` re-subscribes: rows reflect the new predicate, the previous rows stay on screen meanwhile, the old observer is unregistered.
- missing `loomDatabase` keeps `.loading`, an empty array and no observer; setting the environment value later subscribes.
- replacing the environment database re-subscribes on the new one.
- a fetch error moves `projectedValue` to `.failed` and keeps the last rows.
- started inside a transaction (rule 45): a view whose first `update()` runs inside a `MainActor` hop of a `write {}` body, with a further suspension in the body afterwards, reaches `.loaded` with the committed rows and never `.failed`.
- replaced subscription (rule 45): the task of the first key is held at a test gate after its `next()` returned an element; `id:` changes and the new rows arrive; the gate opens → the old rows are not assigned and the state does not change. By direct calls: `deliver` with an outdated generation returns `false` and assigns nothing, `fail` and `begin` with one change nothing.
- database removed (rule 46): setting the environment value to `nil` after `.loaded` keeps the rows and `.loaded` and unregisters the observer; setting a database again subscribes anew.
- closed database: a wrapper whose environment holds a closed database stays in `.loading` with an empty array.
- removing the view from the hierarchy unregisters the observer (`isActive == false`).
- the package builds in Swift 6 language mode with the wrappers' `@preconcurrency DynamicProperty` conformance and no warning.
- restored rows: a `@Fetch` of `Equatable` rows whose main actor is busy while commits change its rows and change them back does not re-evaluate `body` (rule 21).

## 12. Open questions

1. **Truncate handling.** Chosen: GRDB's `SQLITE_IGNORE` from the authorizer while tracking is installed. Alternative: Blackbird's change-count comparison per statement, which needs no authorizer but costs a `sqlite3_changes64` call per statement and cannot name the table. Decided (project owner, 2026-12-24): keep `SQLITE_IGNORE`; revisit if the row-by-row delete cost shows in LoomBench.
2. **Writes inside an observed fetch.** Chosen: documented as unsupported. Alternative: the region collector records `SQLITE_INSERT/UPDATE/DELETE` and the observation fails with `LoomORMError.unsupported`. Proposed default: add the guard in DEBUG only, in a later release.
3. **`@Fetch` query identity.** Chosen: SQL text plus an `id` the view supplies. Alternative: make `Query` store bound values as `any Bindable & Hashable` so the wrapper can compare them. Proposed default: keep `id`; reconsider with spec 03's binder representation.
4. **Column-level precision.** Blocked on `sqlite3_preupdate_hook` being public API: both measured libraries export the hook (3.54.0 on macOS 27, 3.43.2 in the iOS 18.6 simulator runtime), neither SDK header declares it, and the oldest supported system library (iOS 17.0, macOS 14.0) was not run (§10). Columns are already recorded. Proposed default: table-level until the header declares the function for every deployment target.
5. **Row precision for keys that are not the rowid.** `observe(_:id:)` and live objects on `UUID`-keyed tables work at table level (rule 35). A rowid table with such a key still has a hidden rowid; reading it with the row (`SELECT …, "rowid"`) would allow the same filter as for integer keys. Proposed default: roadmap; it changes the by-id statements and needs a benchmark first.
6. **`@Fetch` without a database.** Chosen: `.loading`, because an asynchronously opened database is missing for the first frames of every app. Cost: a forgotten `.loomDatabase(_:)` modifier shows a permanent loading state instead of an error. Alternative: `.failed(…)` when the value is `nil`, which forces every app to gate its root view on the open. Decided (project owner, 2026-12-24): `.loading`.
7. **Transaction check on every `next()`.** Rule 29 costs one hop to `DatabaseActor` per element. Alternative: DEBUG builds only. Proposed default: always; a hang in a release build is worse than a hop per delivered value.
8. **Combine bridge.** Roadmap; `ValueObservation.publisher` under `#if canImport(Combine)`.
9. **Observer-side refetch priority.** Chosen: `.userInitiated`. Alternative: inherit the priority of the first consumer. Proposed default: keep the constant until a profiling case appears.
10. **`ChangeBuffer.rowLimit`.** 1 000 is a guess that keeps single-row and small-batch writes precise. Proposed default: keep; tune with LoomBench.
11. **Deduplication for slow consumers.** Chosen: a second comparison in `next()` (rule 21). Alternative: replace `AsyncThrowingStream` with a one-slot mailbox that records the value the consumer took last, so that the producer compares once, against that value, and a value restored while the consumer was busy is never buffered. Proposed default: two comparisons; revisit when LoomBench shows result arrays large enough for the second comparison to matter. It runs on the global executor, not on the consumer's actor (rule 21).
12. **Lifetime of the table-kind classification.** Chosen: read the table list when a region names an unknown table and keep the result until `close()` (rule 53). Alternative: read `PRAGMA schema_version` in every recorded fetch and classify again when it moved, which closes the dropped-and-re-created case at the price of one more statement per refetch. Proposed default: keep; virtual tables are created in `seed` and in migrations (`09` §6.19), both of which run before the first observer.
13. **Where the producer's comparison runs.** Rule 20 compares on `DatabaseActor`, after the fetch's transaction. For large results this holds the one actor every database shares. Alternative: hand both values to a nonisolated function and compare off the actor; the observer is in `.fetching` meanwhile, so no second fetch can interleave. A commit can, though: the new region and row filter would have to be stored before the fetch leaves the actor, or a commit landing during the comparison is matched against the old region and can miss a table the new value was read from (rule 3). Proposed default: on the actor in 1.0; measure with LoomBench.
14. **Rowid precision for types whose relationships read their own table.** Chosen: table-level for such a type (rule 34). Alternative: narrow it through the foreign keys of the changed rows (a changed `node` row concerns the observer of node 1 when its `parent_id` is or was 1), which needs the changed rows' column values and therefore the pre-update hook of Q4. Proposed default: table-level; a refetch that changes nothing is deduplicated.
15. **Retrying a failed fetch.** Chosen: every error ends the observation, `.busy` and `.interrupt` included (rule 23). Alternative: retry errors that are likely to pass, as the live registry does (`08-live-objects.md` §6.3 rule 16). Proposed default: no retry; the consumer has the error and `LoomORMError.isBusy(_:)`.
16. **Subscribing to a closed database.** Chosen: the sequence ends normally (rule 26). Alternative: throw `LoomError.core(.databaseClosed)` like every other call on a closed database; rejected as the default because which of the two a subscription racing with `close()` would get is decided by task scheduling. Decided (project owner, 2026-12-24): end normally.

Resolved since the first draft:

- **Savepoint tracking.** The three savepoint callbacks are part of `12` §3.1.
- **Observation on close.** Ends normally (rule 25), also for a subscription that meets a database already closed (rule 26).
- **Where the buffer lives.** One `ChangeTracker` per database; `ObservationService` and `LiveRegistry` consume its batches (§3.4).
