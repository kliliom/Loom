import Foundation
import LoomCore

/// Identity map of live objects for one `Database` (`08-live-objects.md` §3.1). Created by the
/// first `live(…)` call; its initializer registers it with `getService(ChangeTracker.self)`.
/// It overrides no hook and keeps no change buffer of its own.
///
/// The registry stores weak references to `MainActor` objects and never reads their state.
/// The refresh pass is the only writer of an object's `value` (§6.3 rule 14).
@DatabaseActor
final class LiveRegistry: Database.Service, ChangeConsumer {
  /// The type states, in the order in which their types were first used.
  private var states: [AnyTypeState] = []
  private var statesByType: [ObjectIdentifier: AnyTypeState] = [:]
  /// Incremented by every `databaseDidChange`. `register` compares it with the count its caller
  /// read before fetching, to notice a commit that landed in between.
  private(set) var changeCount: UInt64 = 0
  /// The running refresh pass; `nil` when none runs. Set when a pass is started (§6.3 rule 12).
  /// Cleared by the pass itself, in the actor step in which it decides to end (§6.3 rule 14),
  /// and by `shutdown()`.
  private var refreshTask: Task<Void, Never>?
  /// Callers suspended in `waitUntilVerified`; all are resumed after every iteration of a pass.
  private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
  /// The types the running pass, or the one that ran last, has left out (§6.3 rule 16).
  /// Emptied when a pass starts.
  private var leftOut: Set<ObjectIdentifier> = []
  /// The errors that left a type out of the running pass and are not logged yet. Kept here and
  /// not in an iteration's result, which an abandoned iteration never returns (§6.3 rule 16).
  private var unloggedFailures: [any Error] = []
  private var isShutDown = false
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []

  /// The warning sink of the last `live(…)` call that had one (a test seam, `LoomLog.sink`);
  /// the pass is detached and has none of its own.
  var warningSink: (@Sendable (String) -> Void)?
  /// Test support: runs inside an iteration's transaction before the fetch of each type; what
  /// it throws is handled like an error of that fetch.
  var fetchHook: (@DatabaseActor @Sendable (any Identified.Type) async throws -> Void)?
  /// Test support: the number of passes started and of iterations begun so far.
  private(set) var passCount = 0
  private(set) var iterationCount = 0

  required init(database: Database) {
    super.init(database: database)
    database.getService(ChangeTracker.self).add(self)
  }

  /// The registry of `database`, created when there is none. Every hop of a `live(…)` call
  /// resolves it again, so a `close()` between two hops is found by the later one (§6.1 rule 5).
  static func resolve(on database: Database) throws -> LiveRegistry {
    let registry: LiveRegistry
    if let existing = database.service(LiveRegistry.self) {
      registry = existing
    } else {
      registry = database.getService(LiveRegistry.self)
      guard database.isChangeTrackingInstalled else {
        // A closed connection is the one case in which creating the tracker installs nothing.
        database.shutdownService(LiveRegistry.self)
        database.shutdownService(ChangeTracker.self)
        throw LoomError.core(.databaseClosed, message: "Database connection closed.")
      }
    }
    if let sink = LoomLog.sink {
      registry.warningSink = sink
    }
    return registry
  }

  // MARK: Entries

  /// The state of `T`, created when the type is used for the first time.
  func state<T: Identified>(_ type: T.Type) -> TypeState<T> {
    let key = ObjectIdentifier(T.self)
    if let existing = statesByType[key] as? TypeState<T> {
      return existing
    }
    let created = TypeState<T>()
    states.append(created)
    statesByType[key] = created
    return created
  }

  /// The registered objects among `ids`, and which of them are unverified. An id without a
  /// live entry is absent from both.
  func lookup<T: Identified>(
    _ type: T.Type,
    ids: [T.ID]
  ) -> (objects: [T.ID: Live<T>], unverified: Set<T.ID>) {
    guard let state = statesByType[ObjectIdentifier(T.self)] as? TypeState<T> else {
      return ([:], [])
    }
    return state.lookup(ids)
  }

  /// Enters `objects` and returns the registered instance per id: the object itself, or an
  /// instance that was registered first. `unverified` holds the ids for which such an earlier
  /// instance was returned and is unverified. An entered object is unverified when `fetchedAt`
  /// is `nil` (the object was seeded, or its fetch ran inside a transaction scope), and dirty
  /// when `fetchedAt` is `nil` or differs from `changeCount`. One call schedules at most one
  /// refresh pass, for all of its objects.
  func register<T: Identified>(
    _ objects: [Live<T>],
    fetchedAt: UInt64?
  ) -> (objects: [T.ID: Live<T>], unverified: Set<T.ID>) {
    guard !objects.isEmpty else {
      return ([:], [])
    }
    let result = state(T.self).register(objects, fetchedAt: fetchedAt, changeCount: changeCount)
    database?.service(ChangeTracker.self)?.activityChanged()
    startPassIfNeeded()
    return result
  }

  /// Suspends until no live entry among `ids` is unverified. Starts a pass when none is
  /// running. Throws what the type's fetch threw, `LoomError.core(.databaseClosed)` after
  /// `shutdown()`, or `CancellationError` (§6.10 rule 34).
  func waitUntilVerified<T: Identified>(_ type: T.Type, ids: Set<T.ID>) async throws {
    let state = state(T.self)
    var hasWaited = false
    while true {
      try Task.checkCancellation()
      guard !isShutDown else {
        throw LoomError.core(.databaseClosed, message: "Database connection closed.")
      }
      let pending = state.unverified(among: ids)
      if pending.isEmpty {
        return
      }
      // A pass this call waited for left the type out: the caller gets that fetch's error.
      if hasWaited, leftOut.contains(state.typeID), let failure = state.failure {
        throw failure
      }
      if refreshTask == nil {
        // An unverified entry is always dirty; this keeps the wait from depending on it.
        state.dirty.formUnion(pending)
        startPassIfNeeded()
      }
      try await suspendUntilNextIteration()
      hasWaited = true
    }
  }

  private func suspendUntilNextIteration() async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { @DatabaseActor [weak self] in
        self?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
      }
    }
  }

  private func resumeWaiters() {
    let waiting = waiters
    waiters = [:]
    for continuation in waiting.values {
      continuation.resume()
    }
  }

  /// Completes both regions, unites `region` into the type's region, and sets
  /// `relationshipsReadOwnTable` when `relationships` names the type's table.
  func unite<T: Identified>(
    _ region: DatabaseRegion,
    relationships: DatabaseRegion,
    for type: T.Type,
    on database: Database
  ) async throws {
    try await state(T.self).unite(region, relationships: relationships, on: database)
  }

  // MARK: Changes

  func databaseDidChange(_ changes: CommittedChanges) {
    changeCount &+= 1
    for state in states {
      state.mark(for: changes)
    }
    startPassIfNeeded()
  }

  /// `true` while some type has a live entry.
  var isActive: Bool {
    states.contains { $0.hasLiveEntries }
  }

  override func shutdown() {
    isShutDown = true
    refreshTask?.cancel()
    refreshTask = nil
    states = []
    statesByType = [:]
    leftOut = []
    unloggedFailures = []
    let waiting = waiters
    waiters = [:]
    for continuation in waiting.values {
      continuation.resume(throwing: LoomError.core(.databaseClosed, message: "Database connection closed."))
    }
    resumeIdleWaiters()
  }

  // MARK: Refresh pass

  /// `true` for a type the next iteration has to fetch.
  private func needsRefresh(_ state: AnyTypeState) -> Bool {
    state.hasDirty && !leftOut.contains(state.typeID)
  }

  /// Starts a pass when something is dirty and none is running (§6.3 rule 12). A new pass
  /// tries every type again.
  private func startPassIfNeeded() {
    guard refreshTask == nil, !isShutDown, states.contains(where: { $0.hasDirty }) else {
      return
    }
    leftOut = []
    unloggedFailures = []
    passCount += 1
    let sink = warningSink
    // Detached (`07` §6.1 rule 4): the pass waits at LoomCore's gate until the committing scope
    // has closed, and runs outside every transaction scope, so what it reads is committed.
    refreshTask = Task.detached(priority: .userInitiated) { [self] in
      await runPass(warningSink: sink)
    }
  }

  /// The step in which a pass ends: the caller has found nothing left to fetch, and no
  /// suspension point lies between that test and this (§6.3 rule 14).
  private func endPass() {
    refreshTask = nil
    resumeWaiters()
    resumeIdleWaiters()
  }

  private typealias Iteration = (applies: [@MainActor @Sendable () -> Void], fetched: [AnyTypeState])

  /// Logs each failure that left a type out, once.
  private func logTypeFailures(to warningSink: (@Sendable (String) -> Void)?) {
    let failures = unloggedFailures
    unloggedFailures = []
    for failure in failures {
      Self.log(failure, to: warningSink)
    }
  }

  private func runPass(warningSink: (@Sendable (String) -> Void)?) async {
    var connectionFailures = 0
    while true {
      // One synchronous step: the end test and the clearing of the task.
      guard !isShutDown else {
        return
      }
      guard !Task.isCancelled, let database, states.contains(where: needsRefresh) else {
        endPass()
        return
      }
      iterationCount += 1
      await ObservationTestGate.pass(.liveIteration, database)

      let iteration: Iteration
      do {
        iteration = try await database.read { db in
          try await db.cached { try await self.fetchDirtyTypes(on: db) }
        }
      } catch {
        guard !isShutDown else {
          return
        }
        // Every type the iteration had taken gets back what it gave; nothing is applied.
        for state in states {
          state.restore()
        }
        if Task.isCancelled || Self.isClosing(error) {
          endPass()
          return
        }
        // A type the abandoned iteration left out stays left out, and is logged all the same.
        logTypeFailures(to: warningSink)
        connectionFailures += 1
        if connectionFailures > 3 {
          // The fourth failure in a row ends the pass.
          for state in states where needsRefresh(state) {
            state.failure = error
            leftOut.insert(state.typeID)
          }
          Self.log(error, to: warningSink)
          endPass()
          return
        }
        do {
          try await Task.sleep(for: .milliseconds(100))
        } catch {
          // Cancelled by `shutdown()`; the top of the loop ends the pass.
        }
        continue
      }
      guard !isShutDown else {
        return
      }
      connectionFailures = 0

      await ObservationTestGate.pass(.liveApply, database)
      guard !isShutDown else {
        return
      }
      let applies = iteration.applies
      await MainActor.run {
        for apply in applies {
          apply()
        }
      }
      // One synchronous step up to the end test at the top of the loop.
      guard !isShutDown else {
        return
      }
      for state in iteration.fetched {
        state.didApply()
        state.failure = nil
      }
      logTypeFailures(to: warningSink)
      resumeWaiters()
    }
  }

  /// The body of one iteration's transaction: the types are fetched one after another, and a
  /// failure whose cause is the type leaves that type out and lets the others go on.
  private func fetchDirtyTypes(on database: Database) async throws -> Iteration {
    var iteration: Iteration = ([], [])
    for state in states where needsRefresh(state) {
      do {
        if let fetchHook, let type = Self.recordType(of: state) {
          try await fetchHook(type)
        }
        iteration.applies.append(try await state.refresh(on: database))
        iteration.fetched.append(state)
      } catch {
        if Self.isClosing(error) || Self.isConnectionCause(error) {
          throw error
        }
        state.restore()
        state.failure = error
        leftOut.insert(state.typeID)
        unloggedFailures.append(error)
      }
    }
    return iteration
  }

  private static func recordType(of state: AnyTypeState) -> (any Identified.Type)? {
    (state as? any TypedState)?.recordType
  }

  /// The database is closing: the pass ends and nothing is logged.
  private static func isClosing(_ error: any Error) -> Bool {
    error is CancellationError || isDatabaseClosed(error)
  }

  /// A busy database, or a statement that `Database.interrupt()` hit although the pass's own
  /// task is not cancelled: the next attempt is likely to succeed.
  private static func isConnectionCause(_ error: any Error) -> Bool {
    if LoomORMError.isBusy(error) {
      return true
    }
    return (error as? LoomError)?.sqlite == .interrupt && !Task.isCancelled
  }

  /// The DEBUG warning for a failure that leaves types out. It never holds a column value.
  private static func log(_ error: any Error, to sink: (@Sendable (String) -> Void)?) {
    LoomLog.$sink.withValue(sink) {
      LoomLog.warning("live refresh failed: \(text(of: error))")
    }
  }

  /// The text the warning prints for `error` (`11-errors.md` §6.10): the description of a
  /// `LoomError` or a `LoomORMError`, the case and the number of coding-path components of a
  /// Foundation coding error, and the type name of any other error.
  static func text(of error: any Error) -> String {
    if let error = error as? LoomORMError {
      return error.description
    }
    if let error = error as? LoomError {
      return error.description
    }
    if error is DecodingError || error is EncodingError {
      return LoomORMError.text(ofUnderlying: error)
    }
    return String(describing: type(of: error))
  }

  // MARK: Test support

  /// Suspends until no refresh pass is running (§11).
  func idle() async {
    guard refreshTask != nil else {
      return
    }
    await withCheckedContinuation { idleWaiters.append($0) }
  }

  private func resumeIdleWaiters() {
    let waiting = idleWaiters
    idleWaiters = []
    for continuation in waiting {
      continuation.resume()
    }
  }

  /// `true` while a refresh pass exists.
  var isRefreshing: Bool { refreshTask != nil }

  /// The callers suspended in `waitUntilVerified` (§6.10 rule 34).
  var waiterCount: Int { waiters.count }

  /// `true` when a type the last pass did not leave out has something dirty and no pass runs:
  /// the state §6.3 rule 14 rules out.
  var hasStrandedWork: Bool {
    refreshTask == nil && states.contains(where: needsRefresh)
  }

  /// The state of `T` when the type has been used; does not create it.
  func existingState<T: Identified>(_ type: T.Type) -> TypeState<T>? {
    statesByType[ObjectIdentifier(T.self)] as? TypeState<T>
  }
}

/// Gives the type-erased state its record type back, for the test hook.
@DatabaseActor
private protocol TypedState {
  var recordType: any Identified.Type { get }
}

extension LiveRegistry.TypeState: TypedState {
  fileprivate var recordType: any Identified.Type { T.self }
}
