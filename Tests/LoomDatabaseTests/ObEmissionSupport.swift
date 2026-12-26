import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What a write cost and produced, measured between two idle states of the observation service.
struct ObDelta: Equatable, Sendable {
  /// Statements executed (`prepares + cacheHits`): the write's own and those of every refetch it caused.
  var statements: Int
  /// Values yielded to the streams of all observers of the database.
  var yields: Int
}

struct ObFailure: Error {}

/// A counter that any isolation can read and advance.
final class ObCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = 0

  func increment() { lock.withLock { stored += 1 } }
  var value: Int { lock.withLock { stored } }
}

/// A gate a fetch closure awaits (`07-observation.md` §11, "a fetch that awaits a test gate"). Open at first; while
/// it is closed every task that passes is held until `open()`.
final class ObGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isClosed = false
  private var arrivals = 0
  private var held: [CheckedContinuation<Void, Never>] = []

  func close() { lock.withLock { isClosed = true } }

  func open() {
    let released = lock.withLock {
      isClosed = false
      defer { held = [] }
      return held
    }
    for continuation in released {
      continuation.resume()
    }
  }

  /// The number of tasks the gate has held so far.
  var arrivalCount: Int { lock.withLock { arrivals } }

  func pass() async {
    await withCheckedContinuation { continuation in
      let passes = lock.withLock {
        guard isClosed else {
          return true
        }
        arrivals += 1
        held.append(continuation)
        return false
      }
      if passes {
        continuation.resume()
      }
    }
  }
}

/// What the files of `ObservationEmissionTests` share.
@DatabaseActor
enum ObSupport {
  static let schema = Schema(
    tables: [
      User.self, File.self, UserFile.self, Attributes.self, ObParent.self, ObChild.self, ObKeeper.self, ObWard.self,
      ObAccount.self, ObNode.self, ObOrder.self, ObOrderItem.self, ObLedger.self,
    ],
    views: [CustomerEvent.self, ObEventName.self, ObUserView.self]
  )

  /// The running example and the `Ob` models, opened in memory.
  static func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  /// The hand-written table of `ObPlainAccount`.
  static let plainAccountDDL = """
    CREATE TABLE "ob_plain_account" (
      "id" INTEGER PRIMARY KEY,
      "email" TEXT NOT NULL UNIQUE ON CONFLICT REPLACE,
      "name" TEXT NOT NULL
    )
    """

  /// A hand-written child of `user` whose key is checked at commit.
  static let deferredChildDDL = """
    CREATE TABLE "ob_deferred_child" (
      "id" INTEGER PRIMARY KEY,
      "user_id" INTEGER NOT NULL REFERENCES "user" ("id") DEFERRABLE INITIALLY DEFERRED
    )
    """

  /// An FTS5 table, an external-content FTS5 table over `ob_note` kept by a trigger, an rtree, and an ordinary
  /// table that shares the FTS5 table's prefix (§6.13 rule 53).
  static let virtualTableDDL = [
    #"CREATE VIRTUAL TABLE "ob_note_fts" USING fts5(body)"#,
    #"CREATE TABLE "ob_note" ("id" INTEGER PRIMARY KEY, "body" TEXT NOT NULL)"#,
    #"CREATE VIRTUAL TABLE "ob_ext" USING fts5(body, content='ob_note', content_rowid='id')"#,
    """
    CREATE TRIGGER "ob_note_ai" AFTER INSERT ON "ob_note" BEGIN
      INSERT INTO "ob_ext" (rowid, body) VALUES (new."id", new."body");
    END
    """,
    #"CREATE VIRTUAL TABLE "ob_rt" USING rtree(id, min_x, max_x)"#,
    #"CREATE TABLE "ob_note_fts_log" ("id" INTEGER PRIMARY KEY, "line" TEXT NOT NULL)"#,
  ]

  /// `open()` with the tables of `virtualTableDDL`.
  static func openWithVirtualTables() async throws -> Database {
    let db = try await open()
    for statement in virtualTableDDL {
      try await db.exec(raw: statement)
    }
    return db
  }

  /// Runs `body` between two idle states of the service and returns what it cost. A commit marks its observers
  /// before the committing call returns, so the second idle state follows every refetch `body` caused. Call it
  /// after the first value of every observer arrived.
  static func delta(_ db: Database, _ body: @DatabaseActor () async throws -> Void) async rethrows -> ObDelta {
    await ObsSupport.settle(db)
    let statements = ObsSupport.statementCount(db)
    let yields = ObsSupport.yieldCount(db)
    try await body()
    await ObsSupport.settle(db)
    return ObDelta(
      statements: ObsSupport.statementCount(db) - statements,
      yields: ObsSupport.yieldCount(db) - yields
    )
  }

  /// The registered observers of `db`.
  static func observers(_ db: Database) -> [ObservationService.Observer] {
    db.service(ObservationService.self)?.registeredObservers ?? []
  }

  /// One user, one file and one `user_file` row that joins them.
  static func insertUserFile(
    size: Int = 10,
    on db: Database
  ) async throws -> (user: User, file: File, userFile: UserFile) {
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "a.txt"))
    let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: size, count: 1))
    return (user, file, userFile)
  }

  /// The first column of every row of a raw statement, as integers.
  static func integers(_ sql: String, on db: Database) async throws -> [Int] {
    try await db.query(raw: sql) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
  }

  /// The rowids of the rows of an FTS5 table that match `term`.
  static func matches(_ table: String, _ term: String, on db: Database) async throws -> [Int] {
    let name = quotedSQLIdentifier(table)
    return try await db.query(raw: "SELECT rowid FROM \(name) WHERE \(name) MATCH ?", binding: term) { stmt, index, _ in
      try Int.column(of: stmt, at: &index)
    }
  }

  /// `true` when every value is greater than the one before it.
  nonisolated static func isStrictlyIncreasing(_ values: [Int]) -> Bool {
    zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
  }
}
