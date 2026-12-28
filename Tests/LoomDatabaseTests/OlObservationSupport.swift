import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

/// A gate of the tests' own: tasks that `wait()` suspend until `open()`. Not aware of cancellation,
/// so a task held here stays held until the test says otherwise.
final class OlGate: @unchecked Sendable {
  private let lock = NSLock()
  private var opened = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  var isOpen: Bool { lock.withLock { opened } }

  func wait() async {
    await withCheckedContinuation { continuation in
      let passes = lock.withLock {
        if opened {
          return true
        }
        waiters.append(continuation)
        return false
      }
      if passes {
        continuation.resume()
      }
    }
  }

  func open() {
    let released = lock.withLock {
      opened = true
      defer { waiters = [] }
      return waiters
    }
    for continuation in released {
      continuation.resume()
    }
  }
}

/// A counter that any isolation may advance.
final class OlCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  @discardableResult
  func increment() -> Int {
    lock.withLock {
      count += 1
      return count
    }
  }
}

/// A value that any isolation may read and replace.
final class OlBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

/// What a fetch closure captures so that a test can tell when Loom has let go of the observation:
/// the registration task, the observer and the fetch tasks all hold the closure.
final class OlToken: Sendable {}

/// A weak reference to an `OlToken`.
final class OlWeak: @unchecked Sendable {
  private let lock = NSLock()
  private weak var token: OlToken?

  init(_ token: OlToken) { self.token = token }

  var isReleased: Bool { lock.withLock { token == nil } }
}

struct OlFailure: Error, Equatable {}

struct OlTimeout: Error, CustomStringConvertible {
  var description: String
}

/// What one `next()` did.
enum OlOutcome<Value: Sendable>: Sendable {
  case returned(Value?)
  case threw(any Error)

  var unsupportedMessage: String? {
    if case .threw(let error) = self { return (error as? LoomORMError)?.unsupportedMessage }
    return nil
  }
}

/// Hands the first result it is given to the one task that waits for it.
private final class OlOnce<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Result<Value, any Error>?
  private var continuation: CheckedContinuation<Value, any Error>?

  func resolve(_ result: Result<Value, any Error>) {
    let waiting: CheckedContinuation<Value, any Error>? = lock.withLock {
      guard self.result == nil else {
        return nil
      }
      self.result = result
      defer { continuation = nil }
      return continuation
    }
    waiting?.resume(with: result)
  }

  func value() async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      let known: Result<Value, any Error>? = lock.withLock {
        if result == nil {
          self.continuation = continuation
        }
        return result
      }
      if let known {
        continuation.resume(with: known)
      }
    }
  }
}

/// A consumer that reads one value per permission, so that a test decides when it is busy
/// (`07-observation.md` §6.4 rule 21). The subscription starts with the consumer; the first read
/// waits for the first `allow()`.
final class OlSteppedConsumer<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Value] = []
  private var permits = 0
  private var started = 0
  private var stopped = false
  private var waiter: CheckedContinuation<Void, Never>?
  private var task: Task<Void, Never>?

  init(_ observation: ValueObservation<Value>) {
    task = Task.detached { [self] in
      var iterator = observation.makeAsyncIterator()
      while await permit() {
        guard let value = try? await iterator.next() else {
          return
        }
        lock.withLock { stored.append(value) }
      }
    }
  }

  var values: [Value] { lock.withLock { stored } }
  /// The number of reads the consumer has begun.
  var readsStarted: Int { lock.withLock { started } }

  /// Lets the consumer read one more value.
  func allow() {
    let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
      permits += 1
      defer { waiter = nil }
      return waiter
    }
    waiting?.resume()
  }

  /// Ends the consumer: its task is cancelled and no longer waits for a permission.
  func stop() {
    let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
      stopped = true
      defer { waiter = nil }
      return waiter
    }
    task?.cancel()
    waiting?.resume()
  }

  /// Suspends until `count` values were read; returns all values read so far.
  func values(atLeast count: Int, timeout: Duration = .seconds(60)) async throws -> [Value] {
    let deadline = ContinuousClock.now + timeout
    while true {
      let values = self.values
      if values.count >= count {
        return values
      }
      if ContinuousClock.now >= deadline {
        throw OlTimeout(description: "read \(values.count) values in \(timeout); expected \(count)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  /// Suspends until the consumer has begun its `count`th read and has had time to take what the
  /// stream held. The wait is a courtesy: the values a test expects afterwards do not depend on it.
  func reading(_ count: Int) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while readsStarted < count {
      if ContinuousClock.now >= deadline {
        throw OlTimeout(description: "the consumer did not begin read \(count)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
    try await Task.sleep(for: .milliseconds(30))
  }

  /// `false` when the consumer was stopped.
  private func permit() async -> Bool {
    while true {
      let state: Bool? = lock.withLock {
        if stopped {
          return false
        }
        if permits > 0 {
          permits -= 1
          started += 1
          return true
        }
        return nil
      }
      if let state {
        return state
      }
      await withCheckedContinuation { continuation in
        let resumes = lock.withLock {
          if stopped || permits > 0 {
            return true
          }
          waiter = continuation
          return false
        }
        if resumes {
          continuation.resume()
        }
      }
    }
  }
}

/// What the lifecycle tests share.
@DatabaseActor
enum OlSupport {
  /// `db.observe(fetch)`, deduplicating, together with a weak reference that is released when
  /// nothing of Loom holds the observation any more: no registration task that has yet to run,
  /// no observer, no fetch task. The caller has to let go of the observation itself first.
  static func tracked<V: Sendable & Equatable>(
    on db: Database,
    _ fetch: @escaping @DatabaseActor @Sendable (Database) async throws -> V
  ) -> (observation: ValueObservation<V>, released: OlWeak) {
    let token = OlToken()
    let observation: ValueObservation<V> = db.observe { db in
      defer { withExtendedLifetime(token) {} }
      return try await fetch(db)
    }
    return (observation, OlWeak(token))
  }

  /// Suspends until Loom has let go of a tracked observation.
  static func released(_ token: OlWeak, timeout: Duration = .seconds(60)) async throws {
    let deadline = ContinuousClock.now + timeout
    while !token.isReleased {
      if ContinuousClock.now >= deadline {
        throw OlTimeout(description: "Loom still holds the observation after \(timeout)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  /// Gives tasks that are on their way to `DatabaseActor` time to get there and run. A courtesy
  /// for tests that prefer one arrival order and are correct in either.
  static func letActorDrain() async throws {
    for _ in 0..<5 {
      try await Task.sleep(for: .milliseconds(10))
      await Task.detached(priority: .background) { await hop() }.value
    }
  }

  private static func hop() {}

  /// Runs `body` and throws `OlTimeout` when it has not returned in time, so that a test of a
  /// rule against deadlocks fails where it would otherwise hang. `body` is cancelled then, and
  /// the test goes on without it.
  static func withTimeout<T: Sendable>(
    _ timeout: Duration = .seconds(30),
    _ body: @escaping @DatabaseActor @Sendable () async throws -> T
  ) async throws -> T {
    let once = OlOnce<T>()
    let work = Task {
      do {
        once.resolve(.success(try await body()))
      } catch {
        once.resolve(.failure(error))
      }
    }
    let watchdog = Task.detached {
      do {
        try await Task.sleep(for: timeout)
      } catch {
        return
      }
      once.resolve(.failure(OlTimeout(description: "the body did not return in \(timeout)")))
      work.cancel()
    }
    defer { watchdog.cancel() }
    return try await once.value()
  }

  /// Creates an iterator in the calling task and reports what its first `next()` did, after
  /// `gate` opened.
  nonisolated static func firstOutcome<V: Sendable>(
    of observation: ValueObservation<V>,
    after gate: OlGate? = nil
  ) async -> OlOutcome<V> {
    await gate?.wait()
    var iterator = observation.makeAsyncIterator()
    do {
      return .returned(try await iterator.next())
    } catch {
      return .threw(error)
    }
  }

  /// The names of all users, by id.
  static func names(_ db: Database) async throws -> [String] {
    try await db.from(User.self).order(\.id).fetch().map(\.name)
  }
}
