#if canImport(SwiftUI)
import LoomCore
import Observation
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
/// import SwiftUI
///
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
  public var wrappedValue: [Row] { subscription.value ?? [] }
  /// Subscription state.
  public var projectedValue: FetchState { subscription.state }

  @Environment(\.loomDatabase) private var database
  @State private var subscription = FetchSubscription<[Row]>()
  private let sql: String
  private let id: AnyHashable
  private let makeObservation: @Sendable (Database) -> ValueObservation<[Row]>

  /// Observes `query`, delivering every refetch.
  ///
  /// `id` distinguishes queries whose SQL is identical but whose bound values differ
  /// (`where { $0.userID == selected }`); pass the values that vary. A query whose bound
  /// values change without a change of `id` keeps the old subscription.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0) {
    sql = query.statement().sql
    self.id = AnyHashable(id)
    makeObservation = { query.observe(on: $0) }
  }

  /// Observes `query`, suppressing refetches whose rows equal the rows on screen.
  ///
  /// `id` distinguishes queries whose SQL is identical but whose bound values differ
  /// (`where { $0.userID == selected }`); pass the values that vary. A query whose bound
  /// values change without a change of `id` keeps the old subscription.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0)
  where Row: Equatable {
    sql = query.statement().sql
    self.id = AnyHashable(id)
    // Overload resolution picks the deduplicating `observe` here, where `Row` is known to be
    // `Equatable` (§6.11 rule 43).
    makeObservation = { query.observe(on: $0) }
  }

  /// Called by SwiftUI before each body evaluation. Subscribes when the query, `id` or
  /// database differs from the current subscription's.
  public mutating func update() {
    let key = FetchKey(sql: sql, id: id, database: database.map(ObjectIdentifier.init))
    subscription.subscribe(key: AnyHashable(key), to: database.map(makeObservation))
  }
}

/// Observes a single row.
///
/// ```swift
/// import SwiftUI
///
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
  public var wrappedValue: Row? { subscription.value ?? nil }
  /// Subscription state.
  public var projectedValue: FetchState { subscription.state }

  @Environment(\.loomDatabase) private var database
  @State private var subscription = FetchSubscription<Row?>()
  private let sql: String
  private let id: AnyHashable
  private let makeObservation: @Sendable (Database) -> ValueObservation<Row?>

  /// Observes `query.fetchOne(on:)`, delivering every refetch.
  ///
  /// `id` distinguishes queries whose SQL is identical but whose bound values differ; pass
  /// the values that vary.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0) {
    sql = query.statement().sql
    self.id = AnyHashable(id)
    makeObservation = { database in
      ValueObservation(
        database: database,
        fetch: { db in (try await query.fetchOne(on: db), nil) },
        isDuplicate: nil
      )
    }
  }

  /// Observes `query.fetchOne(on:)`, suppressing refetches equal to the row on screen.
  ///
  /// `id` distinguishes queries whose SQL is identical but whose bound values differ; pass
  /// the values that vary.
  public init(_ query: some QueryProtocol<some Record, Row>, id: some Hashable & Sendable = 0)
  where Row: Equatable {
    sql = query.statement().sql
    self.id = AnyHashable(id)
    makeObservation = { database in
      ValueObservation(
        database: database,
        fetch: { db in (try await query.fetchOne(on: db), nil) },
        isDuplicate: { $0 == $1 }
      )
    }
  }

  /// Observes one row by primary key (`Database.observe(_:id:)`); `id` is part of the
  /// subscription key, so a view re-created with another id re-subscribes.
  public init(_ type: Row.Type, id: Row.ID) where Row: Identified {
    sql = Row.tableName
    self.id = AnyHashable(id)
    makeObservation = { $0.observe(Row.self, id: id) }
  }

  /// Called by SwiftUI before each body evaluation. Subscribes when the query, `id` or
  /// database differs from the current subscription's.
  public mutating func update() {
    let key = FetchKey(sql: sql, id: id, database: database.map(ObjectIdentifier.init))
    subscription.subscribe(key: AnyHashable(key), to: database.map(makeObservation))
  }
}

/// `(sql, id, ObjectIdentifier(database))` of a subscription.
private struct FetchKey: Hashable {
  var sql: String
  var id: AnyHashable
  var database: ObjectIdentifier?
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

  init() {}

  /// Called by `update()`. When `key` differs from the stored one: stores it, advances
  /// `generation`, cancels `task` and, unless `observation` is `nil`, starts a new task.
  /// Writes only the ignored members: assigning an observed property during a view update
  /// would invalidate the view that is being updated.
  func subscribe(key: AnyHashable, to observation: ValueObservation<Value>?) {
    guard key != self.key else {
      return
    }
    self.key = key
    generation &+= 1
    task?.cancel()
    task = nil
    guard let observation else {
      return
    }
    let generation = generation
    // Detached: `update()` may run inside any task, a transaction body included, and a plain
    // `Task {}` would inherit its task-locals (§6.11 rule 45). The box is captured weakly and
    // held only for the length of one call, never while the task waits in `next()`.
    task = Task.detached(priority: .userInitiated) { [weak self] in
      await self?.begin(generation)
      do {
        for try await element in observation {
          if let database = observation.database {
            await ObservationTestGate.pass(.wrapperDelivery, database)
          }
          guard await self?.deliver(element, generation: generation) == true else {
            return
          }
        }
        // The sequence ended without an error: the database was closed. `value` and `state`
        // stay as they are.
      } catch {
        await self?.fail(error, generation: generation)
      }
    }
  }

  /// Sets `.loading` unless it already is.
  func begin(_ generation: UInt64) {
    guard generation == self.generation else {
      return
    }
    if case .loading = state {
      return
    }
    state = .loading
  }

  /// Assigns `value` and, once, `.loaded`. Returns `false` when `generation` is outdated.
  func deliver(_ element: Value, generation: UInt64) -> Bool {
    guard generation == self.generation else {
      return false
    }
    value = element
    if case .loaded = state {
      return true
    }
    state = .loaded
    return true
  }

  /// Sets `.failed(error)`.
  func fail(_ error: any Error, generation: UInt64) {
    guard generation == self.generation else {
      return
    }
    state = .failed(error)
  }

  deinit { task?.cancel() }
}
#endif
