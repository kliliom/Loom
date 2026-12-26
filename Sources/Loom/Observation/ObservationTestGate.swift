import Foundation
import LoomCore

/// A named point at which Loom's own background tasks can be held by a test
/// (`07-observation.md` §11).
///
/// Loom's tasks are detached, so the order in which two of them reach `DatabaseActor` is not
/// something a test controls from outside. A test installs a gate for a point and a database,
/// the task that reaches the point suspends there, and the test opens the gate when the state
/// it wants has been reached. Without an installed gate, passing a point is one lock and one
/// dictionary lookup and never suspends. Nothing outside the test targets installs one.
final class ObservationTestGate: @unchecked Sendable {
  enum Point: Hashable, Sendable {
    /// The registration task, before it calls into `DatabaseActor` (§6.1 rule 2).
    case registration
    /// The unregistration task, before it calls into `DatabaseActor` (§6.1 rule 5).
    case unregistration
    /// The polling task, before the reading of a tick (§6.8 rule 32).
    case pollingReading
    /// The task of a `@Fetch` / `@FetchOne`, after `next()` returned an element and before
    /// the element is delivered to the box (§6.11 rule 45).
    case wrapperDelivery
    /// A `live(…)` call, on `MainActor` after its first hop to `DatabaseActor` and before it
    /// constructs its objects (`08-live-objects.md` §11).
    case liveConstruction
    /// A refresh pass of `LiveRegistry`, before the transaction of an iteration.
    case liveIteration
    /// A refresh pass of `LiveRegistry`, after an iteration's fetches and before its
    /// `MainActor` hop.
    case liveApply
  }

  private struct Key: Hashable {
    var point: Point
    var database: ObjectIdentifier
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var installed: [Key: ObservationTestGate] = [:]

  private let key: Key
  private var isOpen = false
  private var arrivals = 0
  private var held: [CheckedContinuation<Void, Never>] = []
  private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

  private init(key: Key) {
    self.key = key
  }

  /// Installs a gate: every task that passes `point` for `database` from now on waits until
  /// `open()`. Replaces a gate installed earlier for the same point, which is opened.
  static func install(_ point: Point, on database: Database) -> ObservationTestGate {
    let key = Key(point: point, database: ObjectIdentifier(database))
    let gate = ObservationTestGate(key: key)
    let previous = lock.withLock { installed.updateValue(gate, forKey: key) }
    previous?.open()
    return gate
  }

  /// Called by the code under test.
  static func pass(_ point: Point, _ database: Database) async {
    let key = Key(point: point, database: ObjectIdentifier(database))
    guard let gate = lock.withLock({ installed[key] }) else {
      return
    }
    await gate.wait()
  }

  /// The number of tasks that have reached the gate so far.
  var arrivalCount: Int {
    Self.lock.withLock { arrivals }
  }

  /// Suspends until `count` tasks have reached the gate.
  func arrived(_ count: Int = 1) async {
    await withCheckedContinuation { continuation in
      let reached = Self.lock.withLock {
        if arrivals >= count {
          return true
        }
        arrivalWaiters.append((count, continuation))
        return false
      }
      if reached {
        continuation.resume()
      }
    }
  }

  /// Releases every task held at the gate and removes the gate; tasks that arrive later pass.
  func open() {
    let (released, waiting) = Self.lock.withLock {
      isOpen = true
      if Self.installed[key] === self {
        Self.installed[key] = nil
      }
      defer {
        held = []
        arrivalWaiters = []
      }
      return (held, arrivalWaiters.map(\.continuation))
    }
    for continuation in released + waiting {
      continuation.resume()
    }
  }

  private func wait() async {
    await withCheckedContinuation { continuation in
      let (passes, reached) = Self.lock.withLock {
        arrivals += 1
        let reached = arrivalWaiters.filter { $0.count <= arrivals }.map(\.continuation)
        arrivalWaiters.removeAll { $0.count <= arrivals }
        if isOpen {
          return (true, reached)
        }
        held.append(continuation)
        return (false, reached)
      }
      for waiter in reached {
        waiter.resume()
      }
      if passes {
        continuation.resume()
      }
    }
  }
}
