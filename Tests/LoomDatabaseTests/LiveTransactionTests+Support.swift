import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Observation
import Testing

@testable import Loom

/// What a transaction body throws to roll back.
struct LtFailure: Error {}

/// What the fetch hook throws for a type that cannot be read.
struct LtFetchFailure: Error {}

/// The four `Database.live(…)` forms (`08-live-objects.md` §3).
enum LtForm: CaseIterable, Sendable {
  case id
  case ids
  case row
  case rows

  /// `true` for the forms that seed from a row and fetch nothing.
  var seeds: Bool { self == .row || self == .rows }
}

/// How task A's scope ends.
enum LtOutcome: CaseIterable, Sendable {
  case rollback
  case commit
}

/// The live object of `row.id`, asked for through `form`. The row forms seed from `row`.
@MainActor
func ltLive(_ db: Database, _ form: LtForm, _ row: User) async throws -> User.Live? {
  switch form {
  case .id: try await db.live(User.self, id: row.id)
  case .ids: try await db.live(User.self, ids: [row.id]).first
  case .row: try await db.live(row)
  case .rows: try await db.live([row]).first
  }
}

/// What `live(T.self, id:)` does, without the `.liveConstruction` test gate: for a task that has to register
/// while another call is held there.
@MainActor
func ltLiveBypassingGate(_ db: Database, id: User.ID) async throws -> User.Live? {
  let found = try await db.liveLookup(User.self, ids: [id], fetchingMissing: true)
  let created = found.rows.map { Live(value: $0, database: db) }
  let entered = try await db.liveRegister(created, fetchedAt: found.fetchedAt)
  return found.objects[id] ?? entered[id]
}

/// A value written by one task and read by another.
final class LtSlot<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func set(_ value: Value?) { lock.withLock { stored = value } }
  var value: Value? { lock.withLock { stored } }
  var isSet: Bool { lock.withLock { stored != nil } }
}

/// Counts from any isolation; `withObservationTracking` calls `onChange` from a `@Sendable` closure.
final class LtCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = 0

  func increment() { lock.withLock { stored += 1 } }
  var count: Int { lock.withLock { stored } }
}

/// A point at which one task waits until the test lets it go on.
final class LtGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isOpen = false
  private var hasArrived = false
  private var held: [CheckedContinuation<Void, Never>] = []

  /// Called by the task that is held: suspends until `open()`.
  func hold() async {
    await withCheckedContinuation { continuation in
      let passes = lock.withLock {
        hasArrived = true
        if isOpen {
          return true
        }
        held.append(continuation)
        return false
      }
      if passes {
        continuation.resume()
      }
    }
  }

  /// Suspends until a task has reached `hold()`. Throws when none does in time.
  func arrived(timeout: Duration = .seconds(30)) async throws {
    let deadline = ContinuousClock.now + timeout
    while !lock.withLock({ hasArrived }) {
      if ContinuousClock.now >= deadline {
        throw Collector<Int>.Timeout(description: "no task reached the gate in \(timeout)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  func open() {
    let released = lock.withLock {
      isOpen = true
      defer { held = [] }
      return held
    }
    for continuation in released {
      continuation.resume()
    }
  }
}

/// Task A of §6.10 rule 34: updates a row inside `write {}`, creates the row's live object there and holds the
/// scope open until `finish()`.
final class LtHolder: Sendable {
  /// The name A writes and does not commit before `finish()`.
  static let uncommittedName = "uncommitted"

  private let gate = LtGate()
  private let slot = LtSlot<User.Live>()
  private let task: Task<Void, any Error>

  /// - Parameter bypassingGate: A registers without passing `.liveConstruction`.
  init(_ db: Database, id: User.ID, outcome: LtOutcome, bypassingGate: Bool = false) {
    let gate = gate
    let slot = slot
    task = Task.detached {
      try await db.write { db in
        _ = try await db.update(User.self, id: id) { $0.name = .set(LtHolder.uncommittedName) }
        if bypassingGate {
          slot.set(try await ltLiveBypassingGate(db, id: id))
        } else {
          slot.set(try await db.live(User.self, id: id))
        }
        await gate.hold()
        if outcome == .rollback {
          throw LtFailure()
        }
      }
    }
  }

  /// Suspends until A has created its object and holds its scope open; returns the object.
  func object() async throws -> User.Live {
    try await gate.arrived()
    return try #require(slot.value)
  }

  /// Lets A's scope end and waits for it. Returns what the scope threw.
  @discardableResult
  func finish() async -> (any Error)? {
    gate.open()
    do {
      try await task.value
      return nil
    } catch {
      return error
    }
  }
}

/// What `task` ends with. A task that has not ended in time is cancelled, so that a caller the registry never
/// resumes fails its test with `CancellationError` and does not hang the run.
func ltResult<Value: Sendable>(
  of task: Task<Value, any Error>,
  timeout: Duration = .seconds(60)
) async -> Result<Value, any Error> {
  let watchdog = Task.detached {
    try await Task.sleep(for: timeout)
    task.cancel()
  }
  defer { watchdog.cancel() }
  return await task.result
}

/// Arms one `withObservationTracking` on `value`.
@MainActor
func ltTrackValue<T: Identified>(_ live: Live<T>, _ counter: LtCounter) {
  withObservationTracking {
    _ = live.value
  } onChange: {
    counter.increment()
  }
}

/// Arms one `withObservationTracking` on `isDeleted`.
@MainActor
func ltTrackDeleted<T: Identified>(_ live: Live<T>, _ counter: LtCounter) {
  withObservationTracking {
    _ = live.isDeleted
  } onChange: {
    counter.increment()
  }
}

/// Database-side facts the suites ask for.
@DatabaseActor
enum LtSupport {
  /// The callers suspended in `waitUntilVerified`.
  static func waiterCount(_ db: Database) -> Int {
    db.service(LiveRegistry.self)?.waiterCount ?? 0
  }

  /// Suspends until `count` callers wait for a verification. Throws when that does not happen in time.
  static func waiters(_ count: Int, on db: Database) async throws {
    try await ObsSupport.eventually(timeout: .seconds(30)) { waiterCount(db) == count }
  }

  /// `nil` when `id` has no entry.
  static func isVerified(_ id: User.ID, on db: Database) -> Bool? {
    LiveSupport.state(User.self, on: db)?.entries[id]?.isVerified
  }

  /// Suspends until a task of Loom is held at `gate`. Throws when none arrives in time.
  static func arrival(at gate: ObservationTestGate) async throws {
    try await ObsSupport.eventually(timeout: .seconds(30)) { gate.arrivalCount >= 1 }
  }

  static func isRefreshing(_ db: Database) -> Bool {
    db.service(LiveRegistry.self)?.isRefreshing ?? false
  }

  /// Sends the warnings of `db`'s refresh passes to the box it returns.
  static func recordWarnings(on db: Database) throws -> WarningBox {
    let box = WarningBox()
    try LiveRegistry.resolve(on: db).warningSink = { box.append($0) }
    return box
  }

  /// Makes every fetch of `User` by a refresh pass throw `LtFetchFailure`, or none when `fails` is `false`.
  static func setUserFetch(fails: Bool, on db: Database) throws {
    let registry = try LiveRegistry.resolve(on: db)
    guard fails else {
      registry.fetchHook = nil
      return
    }
    registry.fetchHook = { type in
      if ObjectIdentifier(type) == ObjectIdentifier(User.self) {
        throw LtFetchFailure()
      }
    }
  }
}
