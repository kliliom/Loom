import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Iterates an observation in a detached task of its own and keeps what it delivered
/// (`07-observation.md` §11, the `collect(_:)` helper).
///
/// What a consumer has read lags behind what its observer produced. For "exactly n values were
/// produced" use `ObsSupport.settle` and `ObsSupport.yieldCount`; use the collector for the values
/// themselves and for the end of the sequence.
final class Collector<Value: Sendable>: @unchecked Sendable {
  struct Timeout: Error, CustomStringConvertible {
    var description: String
  }

  private let lock = NSLock()
  private var stored: [Value] = []
  private var ended = false
  private var failure: (any Error)?
  private var task: Task<Void, Never>?

  init(_ observation: ValueObservation<Value>) {
    // The subscription starts in the creating task, so that task's `LoomLog.sink` is the one the
    // observer's warnings go to; the values are read in a detached task.
    var iterator = observation.makeAsyncIterator()
    task = Task.detached { [weak self] in
      do {
        while let value = try await iterator.next() {
          guard let self else { return }
          self.lock.withLock { self.stored.append(value) }
        }
        self?.lock.withLock { self?.ended = true }
      } catch {
        self?.lock.withLock {
          self?.failure = error
          self?.ended = true
        }
      }
    }
  }

  deinit { task?.cancel() }

  /// The values read so far.
  var values: [Value] { lock.withLock { stored } }
  var count: Int { lock.withLock { stored.count } }
  /// `true` once the sequence ended, normally or with an error.
  var isFinished: Bool { lock.withLock { ended } }
  /// The error the sequence ended with.
  var error: (any Error)? { lock.withLock { failure } }

  /// Cancels the consuming task: the sequence ends and the observer is unregistered.
  func cancel() { task?.cancel() }

  /// Suspends until at least `count` values were read; returns all values read so far. Throws
  /// `Timeout` when that does not happen in time, or when the sequence ended before.
  @discardableResult
  func values(atLeast count: Int, timeout: Duration = .seconds(60)) async throws -> [Value] {
    let deadline = ContinuousClock.now + timeout
    while true {
      let (values, ended) = lock.withLock { (stored, self.ended) }
      if values.count >= count { return values }
      if ended {
        throw Timeout(description: "the sequence ended after \(values.count) values; expected \(count)")
      }
      if ContinuousClock.now >= deadline {
        throw Timeout(description: "read \(values.count) values in \(timeout); expected \(count)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  /// Suspends until the sequence ended; throws `Timeout` when it does not in time.
  func end(timeout: Duration = .seconds(60)) async throws {
    let deadline = ContinuousClock.now + timeout
    while !isFinished {
      if ContinuousClock.now >= deadline {
        throw Timeout(description: "the sequence did not end in \(timeout)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}

/// What the observation suites share.
@DatabaseActor
enum ObsSupport {
  /// The running example, opened in memory.
  static func open(pollExternalChanges: Duration? = nil) async throws -> Database {
    var configuration = Support.configuration(Support.runningMigrator())
    configuration.pollExternalChanges = pollExternalChanges
    return try await Database.openInMemory(configuration: configuration)
  }

  /// Suspends until no fetch of `db`'s observers is in flight and nothing is marked. A commit marks
  /// its observers before the committing call returns, so after a write and `settle` every refetch
  /// that write caused is done. A subscription whose registration task has not reached the actor yet
  /// is not waited for: await its first value first.
  static func settle(_ db: Database) async {
    await db.service(ObservationService.self)?.idle()
  }

  /// The values all observers of `db` produced so far (yields to their streams).
  static func yieldCount(_ db: Database) -> Int {
    db.service(ObservationService.self)?.yieldCount ?? 0
  }

  /// `prepares + cacheHits`: grows by one per statement executed, LoomCore's own transaction
  /// statements not counted.
  static func statementCount(_ db: Database) -> Int {
    let statistics = db.statementStatistics
    return statistics.prepares + statistics.cacheHits
  }

  /// `true` while `db` has a registered observer.
  static func isActive(_ db: Database) -> Bool {
    db.service(ObservationService.self)?.isActive ?? false
  }

  /// Suspends until `condition` holds; throws when it does not in time.
  static func eventually(
    timeout: Duration = .seconds(60),
    _ condition: @DatabaseActor () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while try await !condition() {
      if ContinuousClock.now >= deadline {
        throw Collector<Int>.Timeout(description: "condition not met in \(timeout)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}
