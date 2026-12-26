import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What the live-object suites share (`08-live-objects.md` §11).
@DatabaseActor
enum LiveSupport {
  /// Suspends until no refresh pass of `db`'s registry is running. A commit, a `notifyChanges` and
  /// a registration start their pass before the call that caused them returns, so after such a
  /// call and `idle` every refresh it caused has been applied.
  static func idle(_ db: Database) async {
    await db.service(LiveRegistry.self)?.idle()
  }

  /// The iterations of refresh passes `db`'s registry has begun so far.
  static func iterationCount(_ db: Database) -> Int {
    db.service(LiveRegistry.self)?.iterationCount ?? 0
  }

  /// The refresh passes `db`'s registry has started so far.
  static func passCount(_ db: Database) -> Int {
    db.service(LiveRegistry.self)?.passCount ?? 0
  }

  /// The registry's state for `T`; `nil` before the type was made live.
  static func state<T: Identified>(_ type: T.Type, on db: Database) -> LiveRegistry.TypeState<T>? {
    db.service(LiveRegistry.self)?.existingState(T.self)
  }

  /// Runs `body` and returns the statements every task stepped on `db` meanwhile, LoomCore's own
  /// transaction statements included, after the refresh passes `body` caused have ended.
  static func recordingAllTasks(
    on db: Database,
    _ body: @DatabaseActor () async throws -> Void
  ) async throws -> [String] {
    let (_, statements) = try await db.recordingExecutedSQL(allTasks: true) {
      try await body()
      await idle(db)
    }
    return statements
  }
}
