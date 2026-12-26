import Foundation
import LoomCore

/// Owns observer registration and the refetch scheduler (`07-observation.md` §3.4). One
/// instance per `Database`, created by the first subscription.
///
/// It does not opt in to change tracking and overrides no hook: it sees changes only through
/// `ChangeTracker`, and stores no reference to it (§6.15).
final class ObservationService: Database.Service, ChangeConsumer {
  /// Refetch scheduling state of one observer.
  enum FetchState { case idle, fetching, fetchingAndDirty }

  /// One live subscription. A nested type does not inherit the enclosing type's actor, so the
  /// attribute is written out.
  @DatabaseActor
  final class Observer {
    typealias Refetch =
      @DatabaseActor @Sendable () async throws -> (
        region: DatabaseRegion, rowFilter: RowFilter?, isTerminated: Bool
      )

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
    let refetch: Refetch
    /// Finishes the stream: `nil` ends it normally, an error ends it with that error.
    let finish: @Sendable ((any Error)?) -> Void
    /// The warning sink of the task that subscribed (a test seam, `LoomLog.sink`); the fetch
    /// task is detached and has none of its own.
    let warningSink: (@Sendable (String) -> Void)?
    /// Counts the values yielded to the stream. Test support: after `idle()` the count says
    /// exactly how many values the observer produced, whatever its consumer has read so far.
    let yields: YieldCounter

    init(
      id: UUID,
      refetch: @escaping Refetch,
      finish: @escaping @Sendable ((any Error)?) -> Void,
      warningSink: (@Sendable (String) -> Void)?,
      yields: YieldCounter
    ) {
      self.id = id
      self.refetch = refetch
      self.finish = finish
      self.warningSink = warningSink
      self.yields = yields
    }
  }

  /// The number of values yielded to one observer's stream.
  @DatabaseActor
  final class YieldCounter {
    private(set) var count = 0
    func increment() { count += 1 }
  }

  /// The value last yielded to one observer's stream.
  @DatabaseActor
  private final class LastValue<Value: Sendable> {
    var value: Value?
  }

  private var observers: [UUID: Observer] = [:]
  /// WITHOUT ROWID warnings already logged, by folded table name.
  private var warnedTables: Set<String> = []
  /// The `WITHOUT ROWID` tables of the configured schema; read once.
  private var withoutRowIDTables: [String]?
  private var fetchesInFlight = 0
  /// The number of values yielded to all streams of this service so far. Test support.
  fileprivate(set) var yieldCount = 0
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []

  required init(database: Database) {
    super.init(database: database)
    database.getService(ChangeTracker.self).add(self)
  }

  // MARK: Subscription

  /// The registration of one subscription (§6.1 rule 2): one synchronous step on the actor,
  /// with no suspension point between the cancellation check and the registration.
  static func register<Value: Sendable>(
    _ observation: ValueObservation<Value>,
    id: UUID,
    continuation: AsyncThrowingStream<Value, any Error>.Continuation,
    warningSink: (@Sendable (String) -> Void)?,
    on database: Database
  ) {
    // Cancelled by the termination handler: the stream ended first, nothing is registered.
    guard !Task.isCancelled else {
      return
    }
    let created = database.getService(ObservationService.self)
    guard database.isChangeTrackingInstalled else {
      // A closed connection is the one case in which creating the tracker installs nothing.
      // The subscription ends normally and leaves no service behind (§6.5 rule 26).
      database.shutdownService(ObservationService.self)
      database.shutdownService(ChangeTracker.self)
      continuation.finish()
      return
    }

    let fetch = observation.fetch
    let isDuplicate = observation.isDuplicate
    let requestedFilter = observation.rowFilter
    let last = LastValue<Value>()
    let yields = YieldCounter()
    // The closure belongs to the observer, which the service holds: no strong reference back.
    let refetch: Observer.Refetch = { [weak created] in
      let fetched = try await database.read { db in
        try await db.cached {
          let (result, recorded) = try await db.recordingReadRegion { try await fetch(db) }
          // Still inside the transaction, outside the recording scope.
          guard let tracker = db.service(ChangeTracker.self) else {
            throw LoomError.core(.databaseClosed, message: "Database connection closed.")
          }
          let region = try await tracker.complete(recorded, on: db)
          var relationships: DatabaseRegion?
          if requestedFilter != nil, let recordedRelationships = result.relationships {
            relationships = try await tracker.complete(recordedRelationships, on: db)
          }
          return (value: result.value, region: region, relationships: relationships)
        }
      }
      // From here to the caller's assignment of the region nothing suspends: a commit is never
      // matched against a region older than the rows this fetch read.
      var rowFilter: RowFilter?
      if let requestedFilter, let relationships = fetched.relationships {
        let table = database.service(ChangeTracker.self)?.canonicalName(requestedFilter.table) ?? requestedFilter.table
        // The filter is sound only while the value depends on no other row of the table.
        if relationships.tables[table] == nil {
          rowFilter = RowFilter(table: table, rowIDs: requestedFilter.rowIDs)
        }
      }
      var isTerminated = false
      if let isDuplicate, let previous = last.value, isDuplicate(previous, fetched.value) {
        // Suppressed; `last` stays.
      } else {
        last.value = fetched.value
        yields.increment()
        created?.yieldCount += 1
        if case .terminated = continuation.yield(fetched.value) {
          isTerminated = true
        }
      }
      return (fetched.region, rowFilter, isTerminated)
    }
    created.register(
      Observer(
        id: id,
        refetch: refetch,
        finish: { continuation.finish(throwing: $0) },
        warningSink: warningSink,
        yields: yields
      )
    )
  }

  /// The unregistration of one subscription (§6.1 rule 5). Looks the service up without
  /// creating it: a database on which nothing is observed stays without services.
  static func unregister(_ id: UUID, on database: Database) {
    database.service(ObservationService.self)?.unregister(id)
  }

  /// Enters the observer and starts its initial fetch task. Called by the registration task,
  /// in the same synchronous step that checked the task's cancellation (§6.1 rule 2).
  func register(_ observer: Observer) {
    observers[observer.id] = observer
    database?.service(ChangeTracker.self)?.activityChanged()
    startFetch(observer)
  }

  /// Removes the observer and cancels its fetch task. An unknown `id` is ignored.
  func unregister(_ id: UUID) {
    guard let observer = observers.removeValue(forKey: id) else {
      return
    }
    observer.task?.cancel()
    observer.task = nil
  }

  // MARK: Changes

  var isActive: Bool { !observers.isEmpty }

  /// The number of registered observers. Test support.
  var observerCount: Int { observers.count }

  /// The registered observer of a subscription. Test support.
  func observer(_ id: UUID) -> Observer? { observers[id] }

  /// Every registered observer. Test support.
  var registeredObservers: [Observer] { Array(observers.values) }

  func databaseDidChange(_ changes: CommittedChanges) {
    for observer in observers.values where Self.isAffected(observer, by: changes) {
      switch observer.state {
      case .idle:
        observer.state = .fetching
        startFetch(observer)
      case .fetching:
        observer.state = .fetchingAndDirty
      case .fetchingAndDirty:
        break
      }
    }
  }

  /// The marking rule (§6.3 rule 14). Names are compared with `==`: regions, filters and
  /// batches all hold the schema's spelling.
  private static func isAffected(_ observer: Observer, by changes: CommittedChanges) -> Bool {
    guard let region = observer.region, !changes.everything else {
      return true
    }
    for (table, rows) in changes.tables where region.tables[table] != nil {
      guard let filter = observer.rowFilter, filter.table == table, case .rows(let rowIDs) = rows else {
        return true
      }
      if !rowIDs.isDisjoint(with: filter.rowIDs) {
        return true
      }
    }
    return false
  }

  override func shutdown() {
    let ended = observers.values
    observers = [:]
    for observer in ended {
      observer.task?.cancel()
      observer.task = nil
      observer.finish(nil)
    }
  }

  // MARK: Fetching

  private func startFetch(_ observer: Observer) {
    fetchesInFlight += 1
    // Detached (§6.1 rule 4). It waits at the gate like any outside caller, so it starts after
    // the committing statement returned and the transaction scope closed.
    observer.task = Task.detached(priority: .userInitiated) { [self] in
      await runFetches(of: observer)
    }
  }

  /// Fetches until the observer is no longer dirty. At most one such task exists per
  /// observer, so at most one refetch is in flight for it and the pending work does not grow
  /// with the number of commits.
  private func runFetches(of observer: Observer) async {
    defer { fetchEnded() }
    while true {
      let result: Result<(region: DatabaseRegion, rowFilter: RowFilter?, isTerminated: Bool), any Error>
      do {
        result = .success(try await observer.refetch())
      } catch {
        result = .failure(error)
      }
      // One synchronous step from here on.
      guard observers[observer.id] === observer else {
        // Unregistered or shut down meanwhile: the result is dropped.
        return
      }
      switch result {
      case .failure(let error):
        observers[observer.id] = nil
        observer.task = nil
        // Cancellation and a closed database end the stream normally (§6.5 rule 23).
        observer.finish(error is CancellationError || isDatabaseClosed(error) ? nil : error)
        return
      case .success(let fetched):
        observer.region = fetched.region
        observer.rowFilter = fetched.rowFilter
        warnAboutWithoutRowID(in: fetched.region, of: observer)
        if fetched.isTerminated {
          // The second line of defence of §6.1 rule 5.
          observers[observer.id] = nil
          observer.task = nil
          return
        }
        if observer.state == .fetchingAndDirty {
          // Cleared before the next refetch starts, so a commit during it is not lost.
          observer.state = .fetching
          continue
        }
        observer.state = .idle
        observer.task = nil
        return
      }
    }
  }

  private func fetchEnded() {
    fetchesInFlight -= 1
    guard fetchesInFlight == 0 else {
      return
    }
    let waiters = idleWaiters
    idleWaiters = []
    for waiter in waiters {
      waiter.resume()
    }
  }

  /// Suspends until no fetch is in flight and nothing is marked. Test support (§11).
  func idle() async {
    guard fetchesInFlight > 0 else {
      return
    }
    await withCheckedContinuation { idleWaiters.append($0) }
  }

  // MARK: WITHOUT ROWID

  /// DEBUG: one warning per `WITHOUT ROWID` table and database (§6.9 rule 37). The update
  /// hook does not report such a table. Without a configured schema Loom cannot tell.
  private func warnAboutWithoutRowID(in region: DatabaseRegion, of observer: Observer) {
    #if DEBUG
    if withoutRowIDTables == nil {
      let tables = database?.configuration?.migrator?.schema.tables ?? []
      withoutRowIDTables = tables.filter { $0.schema.withoutRowID }.map { $0.tableName }
    }
    guard let withoutRowIDTables, !withoutRowIDTables.isEmpty else {
      return
    }
    for table in withoutRowIDTables {
      let folded = SQLName.folded(table)
      guard !warnedTables.contains(folded),
        region.tables.keys.contains(where: { SQLName.folded($0) == folded })
      else {
        continue
      }
      warnedTables.insert(folded)
      LoomLog.$sink.withValue(observer.warningSink) {
        LoomLog.warning(
          "observing \"\(table)\", a WITHOUT ROWID table: changes are not detected; call notifyChanges(tables:)"
        )
      }
    }
    #endif
  }
}
