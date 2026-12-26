import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Counts `rowDidChange` beside Loom's own tracker (`withoutRowIDUnobservable`).
@DatabaseActor
private final class SxRowChangeCounter: Database.Service {
  var changes = 0
  override class var usesChangeTracking: Bool { true }
  override func rowDidChange(_ change: Database.RowChange) { changes += 1 }
}

/// The Phase 5 part of `02-identifiers.md` §11 (`13-roadmap.md` §2): `observeViewByID` of `IdentifiedViewTests`,
/// and `withoutRowIDUnobservable`, the one case of the foreign-key and rowid list that needs an observation.
@DatabaseActor
@Suite struct IdentifierObservationTests {
  // MARK: IdentifiedViewTests

  /// `observeViewByID`: a write to `user_file` re-emits `observe(FileUsage.self, id:)`. A keyed view is observed
  /// at table level through its base table (`07` §6.9 rules 35 and 36).
  @Test func observeViewByID() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let key = rows.files[0].id

    let observation: ValueObservation<FileUsage?> = db.observe(FileUsage.self, id: key)
    // The key of a view is not a rowid: no row filter is asked for.
    #expect(observation.rowFilter == nil)
    #expect(observation.isDuplicate != nil)
    let usage = Collector(observation)
    #expect(try await usage.values(atLeast: 1) == [FileUsage(id: key, totalSize: 50)])
    await ObsSupport.settle(db)

    // A write to the base table re-emits.
    let yields = ObsSupport.yieldCount(db)
    _ = try await db.update(UserFile.self, id: rows.userFiles[0].id) { $0.size = .set(20) }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await usage.values(atLeast: 2).last == FileUsage(id: key, totalSize: 70))

    // The fetch is `find(_:ids:)` with one key (`07` §3.4).
    let byKey =
      #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" IN (?)"#
    // A write to a row of the base table that belongs to another key: the view is refetched, because the
    // precision is the table, and the row it yields is equal.
    let other = try await SxObs.statements(on: db) {
      _ = try await db.update(UserFile.self, id: rows.userFiles[1].id) { $0.size = .set(6) }
    }
    #expect(other.filter { $0 == byKey }.count == 1)
    #expect(ObsSupport.yieldCount(db) == yields + 1)

    // A table the view does not read: no refetch.
    let outside = try await SxObs.statements(on: db) { _ = try await db.insert(User.Draft(name: "outside")) }
    #expect(outside == [User.insertSQL])
    let file = try await SxObs.statements(on: db) {
      try await db.exec(raw: #"UPDATE "file" SET "path" = "path""#)
    }
    #expect(file.count == 1)

    // The view's own name reaches the observer through `notifyChanges` (`07` requirement 17).
    let notified = try await SxObs.statements(on: db) { db.notifyChanges(in: FileUsage.self) }
    #expect(SxObs.work(notified) == [byKey])
    #expect(ObsSupport.yieldCount(db) == yields + 1)
  }

  /// The same for a key the view has no row for: `nil` first, the aggregated row once the base table has one.
  @Test func observeViewByIDEmitsNilWhileTheViewHasNoRow() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let unused = try await db.insert(File.Draft(path: "/unused"))

    let usage = Collector(db.observe(FileUsage.self, id: unused.id))
    #expect(try await usage.values(atLeast: 1) == [nil])
    _ = try await db.insert(UserFile.Draft(userID: rows.users[2].id, fileID: unused.id, size: 3, count: 3))
    #expect(try await usage.values(atLeast: 2).last == FileUsage(id: unused.id, totalSize: 9))
  }

  // MARK: withoutRowIDUnobservable

  /// `02` §11 `withoutRowIDUnobservable`, `07` §6.9 rule 37: the DEBUG warning is logged on the first observation
  /// of a `WITHOUT ROWID` table, `rowDidChange` never fires for its rows, and `notifyChanges` is what re-emits.
  @Test func withoutRowIDUnobservable() async throws {
    let db = try await ErSupport.migrated(Ledger.self, User.self)
    defer { db.close() }
    _ = try await db.insert(Ledger(id: 1, note: "a"))
    let counter = db.getService(SxRowChangeCounter.self)
    // An integer key of a `WITHOUT ROWID` table is not a rowid: no row filter.
    #expect(db.observe(Ledger.self, id: 1).rowFilter == nil)

    let observation = db.from(Ledger.self).order(\.id).observe()
    // The warning goes to the sink of the task that subscribed, so the iterator is made in the recorded body.
    let (first, warnings) = try await Support.recordingWarnings {
      var iterator = observation.makeAsyncIterator()
      return try await iterator.next()
    }
    #expect(first?.map(\.note) == ["a"])
    #if DEBUG
    #expect(
      warnings == [#"observing "ledger", a WITHOUT ROWID table: changes are not detected; call notifyChanges(tables:)"#]
    )
    #else
    #expect(warnings.isEmpty)
    #endif
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }

    let notes = Collector(db.from(Ledger.self).order(\.id).observe())
    #expect(try await notes.values(atLeast: 1).map { $0.map(\.note) } == [["a"]])
    await ObsSupport.settle(db)

    // The update hook reports a rowid table and not this one.
    _ = try await db.insert(User.Draft(name: "probe"))
    #expect(counter.changes == 1)
    counter.changes = 0
    let yields = ObsSupport.yieldCount(db)
    let written = try await SxObs.statements(on: db) {
      _ = try await db.insert(Ledger(id: 2, note: "b"))
      _ = try await db.update(Ledger(id: 1, note: "a2"))
      _ = try await db.delete(Ledger.self, id: 2)
    }
    #expect(counter.changes == 0)
    #expect(written.count == 3)
    #expect(ObsSupport.yieldCount(db) == yields)

    db.notifyChanges(in: Ledger.self)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await notes.values(atLeast: 2).last?.map(\.note) == ["a2"])

    // Once per table and database: a second subscription logs nothing.
    let (_, later) = try await Support.recordingWarnings {
      var iterator = observation.makeAsyncIterator()
      return try await iterator.next()
    }
    #expect(later.isEmpty)
  }
}
