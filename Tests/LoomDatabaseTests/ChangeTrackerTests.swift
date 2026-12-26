import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `07-observation.md` §11, `ChangeTrackerTests`: installation, the change buffer and its frames. The commit cases,
/// names and table kinds are in `ChangeTrackerTests+Commit.swift`, polling and ownership in
/// `ChangeTrackerTests+Polling.swift`.
///
/// Live objects (`db.live(…)`, `LiveRegistry`) belong to Phase 6: the live-object half of a case is in
/// `ChangeTrackerLiveTests`, and where a case here needs a second consumer beside `ObservationService` it uses
/// `CtBatchRecorder`.
@DatabaseActor
@Suite struct ChangeTrackerTests {
  // MARK: Installation

  /// Requirement 20: nothing is installed before the first subscription, and `close()` removes it.
  @Test func lazyInstallation() async throws {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    _ = try await db.update(User.self, id: user.id) { $0.name = .set("lovelace") }
    #expect(try await db.find(User.self, id: user.id)?.name == "lovelace")
    #expect(try await db.from(User.self).fetchCount() == 1)
    try await db.write { db in
      _ = try await db.delete(User.self, id: user.id)
    }
    #expect(!db.isChangeTrackingInstalled)
    #expect(db.service(ChangeTracker.self) == nil)

    // Creating the observation registers nothing; `makeAsyncIterator()` does, without a `next()`.
    let observation = db.from(User.self).observe()
    try await CtSupport.sleep(.milliseconds(20))
    #expect(!db.isChangeTrackingInstalled)
    do {
      let iterator = observation.makeAsyncIterator()
      try await ObsSupport.eventually { db.isChangeTrackingInstalled }
      _ = iterator
    }
    #expect(db.service(ChangeTracker.self) != nil)
    #expect(db.service(ObservationService.self) != nil)

    // The dropped iterator unregisters; tracking stays until `close()`.
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
    #expect(db.isChangeTrackingInstalled)
    db.close()
    #expect(!db.isChangeTrackingInstalled)
  }

  /// Requirement 20, `07` §6.10 rule 41: without tracking no row is reported and `DELETE` without `WHERE` keeps the
  /// truncate optimisation; with tracking the same statement deletes row by row and reports every row.
  ///
  /// `user_file` never truncates on a database with `foreign_keys` on, because it has foreign keys; the plan is
  /// therefore read for a table without one.
  @Test func noTrackingNoCost() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let counter = db.getService(CtRowCounter.self)
    try await db.exec(raw: #"CREATE TABLE "ct_plain" ("id" INTEGER PRIMARY KEY, "v" TEXT)"#)
    let fill = #"INSERT INTO "ct_plain" ("v") VALUES ('a'), ('b'), ('c')"#
    try await db.exec(raw: fill)
    _ = try await CtSupport.insertRunningRow(on: db)
    try await db.exec(raw: #"DELETE FROM "attributes""#)

    #expect(!db.isChangeTrackingInstalled)
    #expect(try await CtSupport.opcodes(#"DELETE FROM "ct_plain""#, on: db).contains("Clear"))
    try await db.exec(raw: #"DELETE FROM "user_file""#)
    try await db.exec(raw: #"DELETE FROM "ct_plain""#)
    #expect(try await Support.count("user_file", on: db) == 0)
    #expect(try await Support.count("ct_plain", on: db) == 0)
    #expect(counter.changes.isEmpty)

    // The contrast: once the tracker exists, every registered service hears of every row.
    try await db.exec(raw: fill)
    _ = CtSupport.tracker(db)
    #expect(db.isChangeTrackingInstalled)
    #expect(try await !CtSupport.opcodes(#"DELETE FROM "ct_plain""#, on: db).contains("Clear"))
    try await db.exec(raw: #"DELETE FROM "ct_plain""#)
    #expect(counter.changes.map(\.table) == ["ct_plain", "ct_plain", "ct_plain"])
    #expect(counter.changes.allSatisfy { $0.operation == .delete })
    #expect(Set(counter.changes.map(\.rowID)) == [1, 2, 3])
  }

  /// `07` §3.4: row changes are buffered once per database, however many observers there are. The half with a
  /// live object is `ChangeTrackerLiveTests.oneBufferForAnObserverAndALiveObject`; here a second observer and a
  /// recording consumer stand in for it.
  @Test func oneBuffer() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let recorder = CtSupport.recorder(on: db)
    let rows = Collector(db.from(User.self).observe())
    let count = Collector(db.observe { db in try await db.from(User.self).fetchCount() })
    try await rows.values(atLeast: 1)
    try await count.values(atLeast: 1)
    await ObsSupport.settle(db)
    let tracker = CtSupport.tracker(db)

    let before = tracker.recordedRowChanges
    let created = try await db.write { db in
      try await db.insert(contentsOf: ["a", "b", "c"].map { User.Draft(name: $0) })
    }
    #expect(tracker.recordedRowChanges == before + 3)
    _ = try await db.update(User.self, id: created[0].id) { $0.name = .set("z") }
    #expect(tracker.recordedRowChanges == before + 4)
    _ = try await db.delete(User.self, id: created[1].id)
    #expect(tracker.recordedRowChanges == before + 5)

    // One batch per commit, whatever the number of consumers.
    let ids = Set(created.map { Int64($0.id.rawValue) })
    #expect(
      recorder.tableBatches == [
        ["user": .rows(ids)], ["user": .rows([Int64(created[0].id.rawValue)])],
        ["user": .rows([Int64(created[1].id.rawValue)])],
      ]
    )
    #expect(try await count.values(atLeast: 2).last == 2)
  }

  // MARK: The buffer

  /// Requirement 21, `07` §6.2 rule 7: a frame holds up to `rowLimit` rowids per table and then "whole table".
  @Test func bound() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let recorder = CtSupport.recorder(on: db)
    let tracker = CtSupport.tracker(db)
    let limit = ChangeBuffer.rowLimit

    try await db.write { db in
      try await CtSupport.insertUsers(limit, on: db)
      #expect(tracker.buffer.frames.count == 1)
      guard case .rows(let rows) = tracker.buffer.frames[0]["user"] else {
        Issue.record("\(limit) rows collapsed the entry")
        return
      }
      #expect(rows.count == limit)
    }
    #expect(recorder.tableBatches == [["user": .rows(Set(1...Int64(limit)))]])
    #expect(tracker.buffer.frames == [[:]])

    try await db.write { db in
      try await CtSupport.insertUsers(limit + 1, on: db)
      // One entry for the table, and no rowid behind it.
      #expect(tracker.buffer.frames == [["user": .all]])
      try await CtSupport.insertUsers(limit, on: db)
      #expect(tracker.buffer.frames == [["user": .all]])
    }
    #expect(recorder.tableBatches.last == ["user": .all])

    // The cap also holds for the union of two scopes: `limit` rows outside, one inside.
    try await db.write { db in
      try await CtSupport.insertUsers(limit, on: db)
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "one more"))
        #expect(tracker.buffer.frames.count == 2)
      }
      #expect(tracker.buffer.frames == [["user": .all]])
    }
    #expect(recorder.tableBatches.count == 3)
    #expect(recorder.tableBatches.last == ["user": .all])
  }

  /// `07` §3.4, `ChangeBuffer` on its own: recording and the row limit.
  @Test func changeBufferRecords() {
    var buffer = ChangeBuffer()
    #expect(buffer.frames == [[:]])
    #expect(buffer.takeAll().isEmpty)

    buffer.record(table: "a", rowID: 1)
    buffer.record(table: "a", rowID: 1)
    buffer.record(table: "a", rowID: 2)
    buffer.record(table: "b", rowID: 7)
    #expect(buffer.frames == [["a": .rows([1, 2]), "b": .rows([7])]])

    for rowID in 1...Int64(ChangeBuffer.rowLimit) {
      buffer.record(table: "a", rowID: rowID)
    }
    #expect(buffer.frames[0]["a"] == .rows(Set(1...Int64(ChangeBuffer.rowLimit))))
    // A rowid that is already there adds nothing; the one past the limit collapses the entry.
    buffer.record(table: "a", rowID: 1)
    #expect(buffer.frames[0]["a"] == .rows(Set(1...Int64(ChangeBuffer.rowLimit))))
    buffer.record(table: "a", rowID: Int64(ChangeBuffer.rowLimit) + 1)
    #expect(buffer.frames[0]["a"] == .all)
    buffer.record(table: "a", rowID: 5_000)
    #expect(buffer.frames == [["a": .all, "b": .rows([7])]])

    let taken = buffer.takeAll()
    #expect(taken.tables == ["a": .all, "b": .rows([7])])
    #expect(!taken.everything)
    #expect(!taken.isEmpty)
    #expect(taken.rows(in: "a") == .all)
    #expect(taken.rows(in: "b") == .rows([7]))
    #expect(taken.rows(in: "c") == nil)
    #expect(buffer.frames == [[:]])

    let everything = CommittedChanges(everything: true)
    #expect(!everything.isEmpty)
    #expect(everything.rows(in: "anything") == .all)
    #expect(CommittedChanges().isEmpty)
  }

  /// `07` §3.4, `ChangeBuffer` on its own: frames, and `.all` absorbing `.rows` on merge and on collapse.
  @Test func changeBufferFrames() {
    var buffer = ChangeBuffer()
    buffer.record(table: "a", rowID: 1)
    buffer.push()
    buffer.record(table: "a", rowID: 2)
    buffer.record(table: "b", rowID: 3)
    #expect(buffer.frames == [["a": .rows([1])], ["a": .rows([2]), "b": .rows([3])]])

    // Release: the top frame is united into its parent.
    buffer.mergeTop()
    #expect(buffer.frames == [["a": .rows([1, 2]), "b": .rows([3])]])
    // With one frame there is nothing to merge.
    buffer.mergeTop()
    #expect(buffer.frames == [["a": .rows([1, 2]), "b": .rows([3])]])

    // Rollback: the top frame goes, the parent stays.
    buffer.push()
    buffer.record(table: "c", rowID: 9)
    buffer.record(table: "a", rowID: 4)
    buffer.dropTop()
    #expect(buffer.frames == [["a": .rows([1, 2]), "b": .rows([3])]])

    // `.all` absorbs `.rows` on merge, whichever side holds it.
    buffer.push()
    for rowID in 0...Int64(ChangeBuffer.rowLimit) {
      buffer.record(table: "a", rowID: 100 + rowID)
      buffer.record(table: "d", rowID: rowID)
    }
    #expect(buffer.frames[1] == ["a": .all, "d": .all])
    buffer.push()
    buffer.record(table: "d", rowID: 1)
    buffer.mergeTop()
    #expect(buffer.frames[1] == ["a": .all, "d": .all])
    buffer.mergeTop()
    #expect(buffer.frames == [["a": .all, "b": .rows([3]), "d": .all]])

    // Collapse: all frames become one that holds their union, and `.all` absorbs there too.
    buffer.push()
    buffer.record(table: "a", rowID: 1)
    buffer.record(table: "b", rowID: 4)
    buffer.push()
    buffer.record(table: "e", rowID: 5)
    #expect(buffer.frames.count == 3)
    buffer.collapse()
    #expect(buffer.frames == [["a": .all, "b": .rows([3, 4]), "d": .all, "e": .rows([5])]])
    buffer.collapse()
    #expect(buffer.frames.count == 1)

    // `takeAll` unites every frame and resets; `reset` drops every frame.
    buffer.push()
    buffer.record(table: "f", rowID: 6)
    let taken = buffer.takeAll()
    #expect(taken.tables == ["a": .all, "b": .rows([3, 4]), "d": .all, "e": .rows([5]), "f": .rows([6])])
    #expect(buffer.frames == [[:]])
    buffer.record(table: "a", rowID: 1)
    buffer.push()
    buffer.record(table: "b", rowID: 2)
    buffer.reset()
    #expect(buffer.frames == [[:]])
    // Dropping the only frame empties it.
    buffer.record(table: "a", rowID: 1)
    buffer.dropTop()
    #expect(buffer.frames == [[:]])

    // Two sets that pass the limit together become `.all`.
    #expect(ChangedRows.rows([1]).union(.rows([2])) == .rows([1, 2]))
    #expect(ChangedRows.rows([1]).union(.all) == .all)
    #expect(ChangedRows.all.union(.rows([1])) == .all)
    let full = ChangedRows.rows(Set(1...Int64(ChangeBuffer.rowLimit)))
    #expect(full.union(.rows([1])) == full)
    #expect(full.union(.rows([0])) == .all)
  }

  // MARK: Frames out of step

  /// `07` §6.2 rule 8, by direct calls: a callback whose depth does not fit collapses the frames and does nothing
  /// else.
  @Test func framesOutOfStepByDirectCalls() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let tracker = CtSupport.tracker(db)
    tracker.rowDidChange(CtSupport.change("user", 1))
    #expect(tracker.buffer.frames == [["user": .rows([1])]])

    // A release of a scope whose begin the tracker never saw.
    tracker.savepointDidRelease(depth: 2)
    #expect(tracker.buffer.frames == [["user": .rows([1])]])
    // A begin that skips a depth pushes nothing.
    tracker.savepointDidBegin(depth: 3)
    #expect(tracker.buffer.frames == [["user": .rows([1])]])

    tracker.savepointDidBegin(depth: 2)
    #expect(tracker.buffer.frames == [["user": .rows([1])], [:]])
    tracker.rowDidChange(CtSupport.change("user", 2))
    // A rollback of a deeper scope drops nothing: one frame that holds both rows.
    tracker.savepointDidRollback(depth: 3)
    #expect(tracker.buffer.frames == [["user": .rows([1, 2])]])
    // And a rollback at depth 1, which no scope has, keeps them as well.
    tracker.savepointDidRollback(depth: 1)
    #expect(tracker.buffer.frames == [["user": .rows([1, 2])]])
    tracker.savepointDidRelease(depth: 1)
    #expect(tracker.buffer.frames == [["user": .rows([1, 2])]])

    // In step, for contrast: a rollback drops its frame, a release merges it.
    tracker.savepointDidBegin(depth: 2)
    tracker.rowDidChange(CtSupport.change("user", 3))
    tracker.savepointDidBegin(depth: 3)
    tracker.rowDidChange(CtSupport.change("file", 4))
    tracker.savepointDidRollback(depth: 3)
    #expect(tracker.buffer.frames == [["user": .rows([1, 2])], ["user": .rows([3])]])
    tracker.savepointDidRelease(depth: 2)
    #expect(tracker.buffer.frames == [["user": .rows([1, 2, 3])]])

    tracker.connectionDidRollback()
    #expect(tracker.buffer.frames == [[:]])
  }

  /// `07` §6.1 rule 6 and §6.2 rule 8, end to end: the tracker is created inside a nested `write {}` that then
  /// throws, and the outer `write {}` commits. The spec creates it with the first `live(…)`, which is
  /// `ChangeTrackerLiveTests.theFirstLiveCallInsideANestedScopeThatThrows`; here the tracker is created directly,
  /// and in the second half by an observer that subscribes inside the nested scope.
  @Test func trackerCreatedInsideANestedScope() async throws {
    struct Failure: Error {}

    let db = try await ObsSupport.open()
    defer { db.close() }
    var recorder: CtBatchRecorder?
    let kept = try await db.write { db in
      _ = try await db.insert(User.Draft(name: "before"))
      await #expect(throws: Failure.self) {
        try await db.write { db in
          recorder = CtSupport.recorder(on: db)
          // One frame, whatever the depth of the scope that is open.
          #expect(CtSupport.tracker(db).buffer.frames == [[:]])
          _ = try await db.insert(User.Draft(name: "undone"))
          throw Failure()
        }
      }
      // The rollback of a scope whose begin the tracker never saw: collapsed, not dropped.
      #expect(CtSupport.tracker(db).buffer.frames.count == 1)
      return try await db.insert(User.Draft(name: "kept"))
    }
    let batch = try #require(recorder?.tableBatches.first)
    #expect(recorder?.batches.count == 1)
    guard case .rows(let rows) = batch["user"] else {
      Issue.record("unexpected batch \(batch)")
      return
    }
    // The outer scope's change is delivered; the undone row may be named too (over-notification).
    #expect(rows.contains(Int64(kept.id.rawValue)))
    #expect(batch.count == 1)
    #expect(try await db.from(User.self).order(\.id).fetch().map(\.name) == ["before", "kept"])

    // The same with a subscription as the first use of a database.
    let other = try await ObsSupport.open()
    defer { other.close() }
    var names: Collector<[String]>?
    try await other.write { db in
      await #expect(throws: Failure.self) {
        try await db.write { db in
          names = Collector(db.observe { db in try await db.from(User.self).order(\.id).fetch().map(\.name) })
          // The registration needs the actor, not the gate.
          try await ObsSupport.eventually { db.isChangeTrackingInstalled }
          _ = try await db.insert(User.Draft(name: "undone"))
          throw Failure()
        }
      }
      _ = try await db.insert(User.Draft(name: "kept"))
    }
    #expect(try await names?.values(atLeast: 1).last == ["kept"])
    _ = try await other.insert(User.Draft(name: "later"))
    #expect(try await names?.values(atLeast: 2).last == ["kept", "later"])
  }

  /// `07` §6.2 rule 7: changes outside `main` are ignored.
  @Test func temporaryTableIgnored() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let recorder = CtSupport.recorder(on: db)
    let tracker = CtSupport.tracker(db)
    let counter = db.getService(CtRowCounter.self)
    try await db.exec(raw: #"CREATE TEMP TABLE "ct_temp" ("id" INTEGER PRIMARY KEY, "v" TEXT)"#)

    let before = tracker.recordedRowChanges
    try await db.exec(raw: #"INSERT INTO "ct_temp" ("v") VALUES ('a'), ('b')"#)
    try await db.write { db in
      try await db.exec(raw: #"UPDATE "ct_temp" SET "v" = 'c' WHERE "id" = 1"#)
      #expect(tracker.buffer.frames == [[:]])
      try await db.exec(raw: #"DELETE FROM "ct_temp" WHERE "id" = 2"#)
    }
    // LoomCore reported the four changes, under `temp`; the tracker recorded none of them.
    #expect(counter.changes.count == 4)
    #expect(counter.changes.allSatisfy { $0.database == "temp" && $0.table == "ct_temp" })
    #expect(tracker.recordedRowChanges == before)
    #expect(recorder.batches.isEmpty)

    // By direct calls, for `temp` and for an attached schema.
    tracker.rowDidChange(CtSupport.change("user", 1, database: "temp"))
    tracker.rowDidChange(CtSupport.change("user", 1, database: "aux"))
    #expect(tracker.buffer.frames == [[:]])
    #expect(tracker.recordedRowChanges == before)

    // The same transaction shape on a table of `main` is delivered.
    try await db.write { db in
      try await db.exec(raw: #"INSERT INTO "ct_temp" ("v") VALUES ('d')"#)
      _ = try await db.insert(User.Draft(name: "ada"))
    }
    #expect(recorder.tableBatches == [["user": .rows([1])]])
  }
}
