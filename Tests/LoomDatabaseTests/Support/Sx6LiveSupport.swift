import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Observation
import Testing

@testable import Loom

/// A count that any isolation may raise: what the `onChange` of `withObservationTracking` writes to.
final class Sx6Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = 0

  func increment() { lock.withLock { stored += 1 } }
  var count: Int { lock.withLock { stored } }
}

/// The four forms of `Database.live(…)` (`08-live-objects.md` §3), for the cases that hold for each.
enum Sx6LiveForm: CaseIterable, Sendable {
  case id, ids, row, rows

  /// The live object of `user`, asked for in this form.
  func make(_ user: User, on db: Database) async throws -> User.Live? {
    switch self {
    case .id: return try await db.live(User.self, id: user.id)
    case .ids: return try await db.live(User.self, ids: [user.id]).first
    case .row: return try await db.live(user)
    case .rows: return try await db.live([user]).first
    }
  }
}

/// What the live-object halves of the spanning test plans share (`13-roadmap.md` §2).
enum Sx6Live {
  /// Reads `value` and `isDeleted` of `live` under `withObservationTracking`; `counter` is raised when either is
  /// assigned. The tracking is spent by the first assignment, so a count above one is not to be expected, and a
  /// case that wants to see a second assignment arms again.
  @MainActor
  static func track<T: Identified>(_ live: Live<T>, into counter: Sx6Counter) {
    withObservationTracking {
      _ = live.value
      _ = live.isDeleted
    } onChange: {
      counter.increment()
    }
  }

  /// Two `Database` instances on one file; the first polls for the commits of the second.
  @DatabaseActor
  static func openPair(pollExternalChanges: Duration?) async throws -> (first: Database, second: Database, url: URL) {
    let url = Support.temporaryURL()
    var configuration = Support.configuration(Support.runningMigrator())
    configuration.pollExternalChanges = pollExternalChanges
    let first = try await Database.open(url: url, configuration: configuration)
    let second = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    return (first, second, url)
  }
}
