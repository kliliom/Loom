import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// A value any isolation can read and change.
final class LeBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) {
    stored = value
  }

  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }

  @discardableResult
  func update<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.withLock { body(&stored) }
  }
}

extension LeBox where Value == Int {
  /// Adds one and returns the new count.
  @discardableResult
  func increment() -> Int {
    update { count in
      count += 1
      return count
    }
  }
}

/// An error of a test type, thrown by a fetch hook. Its payload must appear in no log line.
struct LeHookFailure: Error {
  var secret: String
}

/// A consumer of the change tracker that reads something when a batch is delivered to it. Registered after
/// the registry, it runs after the registry has marked its entries for the batch.
@DatabaseActor
final class LeBatchProbe<Reading: Sendable>: ChangeConsumer {
  private let read: @DatabaseActor () -> Reading
  private(set) var readings: [Reading] = []

  init(_ read: @escaping @DatabaseActor () -> Reading) {
    self.read = read
  }

  func databaseDidChange(_ changes: CommittedChanges) {
    readings.append(read())
  }

  var isActive: Bool { false }
}

/// What the live-object suites of `LiveErrorTests`, `LiveMarkingTests`, `LiveReplaceTests`,
/// `LiveRelationshipPrecisionTests` and `LiveViewTests` share.
@DatabaseActor
enum LeSupport {
  /// The value no log line may repeat (`11-errors.md` §11, "No column values in texts").
  static let sentinel = "S3NTINEL-7f3a"
  /// The prefix of the registry's one warning (`08-live-objects.md` §6.3 rule 16).
  static let prefix = "live refresh failed: "

  static let schema = Schema(
    tables: [
      LeUser.self, LeUserFile.self, LeDoc.self, LeNode.self, LeOrder.self, LeOrderItem.self, LeAccount.self,
      LeUUIDAccount.self, LeKnob.self,
    ],
    views: [LeUserView.self, LeSlowView.self]
  )

  static func migrator() -> Migrator {
    Migrator(migrations: [], schema: schema)
  }

  /// The `Le` models, opened in memory.
  static func open() async throws -> Database {
    try await Support.memory(migrator())
  }

  /// An FTS5 table and the view of `LeNoteMatches` over it.
  static let ftsDDL = [
    #"CREATE VIRTUAL TABLE "le_note_fts" USING fts5(body)"#,
    """
    CREATE VIEW "le_v_note_matches" AS
    SELECT 1 AS "id", count(*) AS "matches" FROM "le_note_fts" WHERE "le_note_fts" MATCH 'hello'
    """,
  ]

  static func registry(_ db: Database, sourceLocation: SourceLocation = #_sourceLocation) throws -> LiveRegistry {
    try #require(db.service(LiveRegistry.self), sourceLocation: sourceLocation)
  }

  /// Runs `body` with `box` as the warning sink of its task. A `live(…)` call inside hands the sink to the
  /// registry, which keeps it for the passes that follow, so `box` collects their warnings as well.
  static func logging<T: Sendable>(
    to box: WarningBox,
    _ body: @DatabaseActor () async throws -> T
  ) async rethrows -> T {
    let sink: @Sendable (String) -> Void = { box.append($0) }
    return try await LoomLog.$sink.withValue(sink) {
      try await body()
    }
  }

  /// `true` when `type` is `T`.
  nonisolated static func isType<T: Identified>(_ type: any Identified.Type, _ expected: T.Type) -> Bool {
    ObjectIdentifier(type) == ObjectIdentifier(expected)
  }

  /// The number of `?` in a statement.
  nonisolated static func placeholderCount(_ sql: String) -> Int {
    sql.count { $0 == "?" }
  }
}
