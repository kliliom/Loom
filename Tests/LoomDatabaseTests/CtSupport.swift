import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// A second `ChangeConsumer` beside `ObservationService`: keeps every batch the tracker delivers. Never active, so
/// it does not keep polling alive.
@DatabaseActor
final class CtBatchRecorder: ChangeConsumer {
  private(set) var batches: [CommittedChanges] = []
  let isActive = false

  func databaseDidChange(_ changes: CommittedChanges) {
    batches.append(changes)
  }

  /// The batches polling reported (`CommittedChanges.everything`).
  var everythingCount: Int { batches.count { $0.everything } }
  /// The batches that name tables: commits and `notifyChanges`.
  var tableBatches: [[String: ChangedRows]] { batches.filter { !$0.everything }.map(\.tables) }
}

/// A service that does not opt in to change tracking and keeps the row changes LoomCore hands it.
final class CtRowCounter: Database.Service {
  var changes: [Database.RowChange] = []

  override func rowDidChange(_ change: Database.RowChange) {
    changes.append(change)
  }
}

/// A weak reference that can be returned from a function.
struct CtWeak<Object: AnyObject> {
  weak var object: Object?

  init(_ object: Object?) {
    self.object = object
  }
}

/// What `ChangeTrackerTests` and `RegionTests` share.
@DatabaseActor
enum CtSupport {
  /// The running example with `CtNode` and `CtLeaf`.
  static let schema = Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self, CtNode.self, CtLeaf.self],
    views: [CustomerEvent.self]
  )

  static func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  /// The tracker of `db`, created when there is none: this installs change tracking without an observer.
  static func tracker(_ db: Database) -> ChangeTracker {
    db.getService(ChangeTracker.self)
  }

  /// Adds a recording consumer to the tracker of `db`, which is created when there is none.
  static func recorder(on db: Database) -> CtBatchRecorder {
    let recorder = CtBatchRecorder()
    tracker(db).add(recorder)
    return recorder
  }

  static func sleep(_ duration: Duration) async throws {
    try await Task.sleep(for: duration)
  }

  /// Inserts `count` users with one statement.
  static func insertUsers(_ count: Int, on db: Database) async throws {
    try await db.exec(
      raw: """
        WITH RECURSIVE "c"("x") AS (SELECT 1 UNION ALL SELECT "x" + 1 FROM "c" WHERE "x" < \(count)) \
        INSERT INTO "user" ("name") SELECT 'u' || "x" FROM "c"
        """
    )
  }

  /// One row in each of `user`, `file`, `user_file` and `attributes`.
  static func insertRunningRow(on db: Database) async throws -> UserFile {
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 2048, count: 2))
    _ = try await db.insert(Attributes.Draft(userFileID: userFile.id, key: "k", value: "v"))
    return userFile
  }

  /// The opcodes of a statement's program (`EXPLAIN`).
  static func opcodes(_ sql: String, on db: Database) async throws -> [String] {
    try await db.query(raw: "EXPLAIN " + sql) { stmt, _, _ in try String.column(of: stmt, at: 1) }
  }

  static func change(
    _ table: String,
    _ rowID: Int64,
    database: String = "main"
  ) -> Database.RowChange {
    Database.RowChange(operation: .insert, database: database, table: table, rowID: rowID)
  }

  /// The virtual tables of `07` §11 "table kinds".
  static func createVirtualTables(on db: Database) async throws {
    try await db.exec(raw: #"CREATE VIRTUAL TABLE "note_fts" USING fts5(body)"#)
    try await db.exec(raw: #"CREATE TABLE "note" ("id" INTEGER PRIMARY KEY, "body" TEXT)"#)
    try await db.exec(raw: #"CREATE VIRTUAL TABLE "ext" USING fts5(body, content='note', content_rowid='id')"#)
    try await db.exec(raw: #"CREATE VIRTUAL TABLE "rt" USING rtree(id, minx, maxx)"#)
    try await db.exec(raw: #"CREATE TABLE "note_fts_log" ("id" INTEGER PRIMARY KEY, "text" TEXT)"#)
  }

  /// A polling database with one observer, which the caller holds through the collector only.
  static func observedDatabase() async throws -> (
    collector: Collector<[User]>, database: CtWeak<Database>, tracker: CtWeak<ChangeTracker>,
    service: CtWeak<ObservationService>
  ) {
    let db = try await ObsSupport.open(pollExternalChanges: .milliseconds(10))
    let collector = Collector(db.from(User.self).observe())
    try await collector.values(atLeast: 1)
    await ObsSupport.settle(db)
    return (
      collector, CtWeak(db), CtWeak(db.service(ChangeTracker.self)), CtWeak(db.service(ObservationService.self))
    )
  }
}
