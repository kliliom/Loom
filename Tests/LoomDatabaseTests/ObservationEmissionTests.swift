import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What is observed: the first half of `ObservationServiceTests` (`07-observation.md` §11). This file holds the
/// cases over Loom's own writes; `+RawSQL` the raw statements, virtual tables and schema changes; `+Precision` the
/// `WITHOUT ROWID` case and `observe(_:id:)`.
///
/// "Emits nothing" and "runs no refetch" are asserted exactly, through `ObSupport.delta`: the statements executed
/// and the values produced between two idle states of the service.
@DatabaseActor
@Suite struct ObservationEmissionTests {
  // MARK: Initial value

  @Test func initialEmitOfAnEmptyTable() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let users = Collector(db.from(User.self).observe())
    #expect(try await users.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 1)
  }

  @Test func initialEmitOfExistingRows() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))
    let users = Collector(db.from(User.self).order(\.id).observe())
    #expect(try await users.values(atLeast: 1) == [[ada, bob]])
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 1)
  }

  // MARK: Single writes

  @Test func insertUpdateAndDeleteEachEmitOnce() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let users = Collector(db.from(User.self).order(\.id).observe())
    try await users.values(atLeast: 1)

    // Each write is one statement and its refetch another.
    var ada: User?
    #expect(
      try await ObSupport.delta(db) { ada = try await db.insert(User.Draft(name: "ada")) }
        == ObDelta(statements: 2, yields: 1)
    )
    let inserted = try #require(ada)
    #expect(try await users.values(atLeast: 2).last == [inserted])

    let updated = try await ObSupport.delta(db) {
      _ = try await db.update(User.self, id: inserted.id) { $0.name = .set("lovelace") }
    }
    #expect(updated == ObDelta(statements: 2, yields: 1))
    #expect(try await users.values(atLeast: 3).last?.map(\.name) == ["lovelace"])

    let deleted = try await ObSupport.delta(db) { _ = try await db.delete(User.self, id: inserted.id) }
    #expect(deleted == ObDelta(statements: 2, yields: 1))
    #expect(try await users.values(atLeast: 4).last == [])
    #expect(users.count == 4)
  }

  /// RelationalSwift "sends multiple events".
  @Test func sequentialAutocommitWritesEmitOneEach() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).order(\.id).fetch().map(\.name) })
    try await names.values(atLeast: 1)

    var expected: [[String]] = [[]]
    for index in 1...5 {
      let delta = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(name: "u\(index)")) }
      #expect(delta == ObDelta(statements: 2, yields: 1))
      expected.append((1...index).map { "u\($0)" })
      // The consumer has read this value before the next write replaces it in the buffer.
      try await names.values(atLeast: index + 1)
    }
    #expect(names.values == expected)
  }

  @Test func autocommitWriteOutsideAnyTransactionEmits() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).fetch().map(\.name) })
    try await names.values(atLeast: 1)

    #expect(!db.isInTransaction)
    let (delta, recording) = try await db.recordingExecutedSQL {
      try await ObSupport.delta(db) { try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('raw')"#) }
    }
    // No transaction statement of LoomCore's surrounds the write.
    #expect(recording == [#"INSERT INTO "user" ("name") VALUES ('raw')"#])
    #expect(delta == ObDelta(statements: 2, yields: 1))
    #expect(try await names.values(atLeast: 2).last == ["raw"])
  }

  // MARK: Regions

  @Test func changeOutsideTheRegionRunsNoRefetch() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let userFiles = Collector(db.from(UserFile.self).observe())
    try await userFiles.values(atLeast: 1)

    // The statistics grow by the insert only.
    let delta = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(name: "ada")) }
    #expect(delta == ObDelta(statements: 1, yields: 0))
    #expect(userFiles.values == [[]])
  }

  @Test func joinedFetchEmitsOnAChangeOfTheJoinedTable() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let rows = try await ObSupport.insertUserFile(on: db)
    let pairs = Collector(db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.selectAll().observe())
    #expect(try await pairs.values(atLeast: 1).last?.map(\.1.path) == ["a.txt"])

    let delta = try await ObSupport.delta(db) {
      _ = try await db.update(File.self, id: rows.file.id) { $0.path = .set("b.txt") }
    }
    #expect(delta.yields == 1)
    let last = try await pairs.values(atLeast: 2).last
    #expect(last?.map(\.1.path) == ["b.txt"])
    #expect(last?.map(\.0.id) == [rows.userFile.id])

    // A table the join does not read.
    let outside = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(name: "bob")) }
    #expect(outside == ObDelta(statements: 1, yields: 0))
  }

  @Test func aggregateFetchEmitsWhenTheCountChanges() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    let counts = Collector(db.observe { db in try await db.from(User.self).fetchCount() })
    #expect(try await counts.values(atLeast: 1) == [1])

    let inserted = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(name: "bob")) }
    #expect(inserted == ObDelta(statements: 2, yields: 1))
    #expect(try await counts.values(atLeast: 2) == [1, 2])

    // An update refetches, and the equal count is not delivered.
    let updated = try await ObSupport.delta(db) {
      _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    }
    #expect(updated == ObDelta(statements: 2, yields: 0))
    #expect(counts.values == [1, 2])
  }

  // MARK: Views

  @Test func viewFetchEmitsWhenItsBaseTableChanges() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let rows = try await ObSupport.insertUserFile(on: db)
    let attribute = try await db.insert(Attributes.Draft(userFileID: rows.userFile.id, key: "colour", value: "red"))
    let events = Collector(db.from(CustomerEvent.self).observe())
    #expect(try await events.values(atLeast: 1).last?.map(\.name) == ["colour"])

    let delta = try await ObSupport.delta(db) {
      _ = try await db.update(Attributes.self, id: attribute.id) { $0.key = .set("shade") }
    }
    #expect(delta == ObDelta(statements: 2, yields: 1))
    #expect(try await events.values(atLeast: 2).last?.map(\.name) == ["shade"])

    // No row change is ever reported under the view's name; `notifyChanges` reaches it.
    let notified = await ObSupport.delta(db) { db.notifyChanges(tables: ["v_custom_data"]) }
    #expect(notified == ObDelta(statements: 1, yields: 0))
  }

  /// §6.9 rule 36: for a count and an `EXISTS` SQLite flattens the view and reports reads of the base table only, so
  /// the view's name reaches the region as the accessor of those reads; a view over the view contributes every level.
  @Test func notifyChangesReachesEveryReadThroughAView() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let count = Collector(db.observe { db in try await db.from(CustomerEvent.self).fetchCount() })
    let exists = Collector(
      db.observe { db in
        try await ObSupport.integers(#"SELECT EXISTS (SELECT 1 FROM "v_custom_data")"#, on: db)
      }
    )
    let nested = Collector(db.from(ObEventName.self).observe())
    #expect(try await count.values(atLeast: 1) == [0])
    #expect(try await exists.values(atLeast: 1) == [[0]])
    #expect(try await nested.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)

    for observer in ObSupport.observers(db) {
      #expect(observer.region?.tables["v_custom_data"] == [])
      #expect(observer.region?.tables["attributes"] != nil)
    }
    #expect(ObSupport.observers(db).filter { $0.region?.tables["ob_v_event_name"] == [] }.count == 1)

    // One refetch each, one statement per refetch; the values are unchanged.
    let notified = await ObSupport.delta(db) { db.notifyChanges(tables: ["v_custom_data"]) }
    #expect(notified == ObDelta(statements: 3, yields: 0))

    // The outer view's name reaches the one observer that reads through it.
    let outer = await ObSupport.delta(db) { db.notifyChanges(tables: ["ob_v_event_name"]) }
    #expect(outer == ObDelta(statements: 1, yields: 0))

    // A row change of the base table reaches all three, and all three values change.
    let rows = try await ObSupport.insertUserFile(on: db)
    let inserted = try await ObSupport.delta(db) {
      _ = try await db.insert(Attributes.Draft(userFileID: rows.userFile.id, key: "colour", value: "red"))
    }
    #expect(inserted == ObDelta(statements: 4, yields: 3))
    #expect(try await count.values(atLeast: 2).last == 1)
    #expect(try await exists.values(atLeast: 2).last == [1])
    #expect(try await nested.values(atLeast: 2).last?.map(\.name) == ["colour"])
  }

  // MARK: Foreign-key actions

  @Test func cascadingDeleteEmitsForAnObserverOfTheChildOnly() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let parent = try await db.insert(ObParent.Draft(name: "p"))
    let child = try await db.insert(ObChild.Draft(parentID: parent.id, label: "c"))
    let children = Collector(db.from(ObChild.self).observe())
    #expect(try await children.values(atLeast: 1) == [[child]])
    await ObsSupport.settle(db)
    #expect(ObSupport.observers(db).first?.region?.tables.keys.sorted() == ["ob_child"])

    let delta = try await ObSupport.delta(db) { _ = try await db.delete(ObParent.self, id: parent.id) }
    #expect(delta == ObDelta(statements: 2, yields: 1))
    #expect(try await children.values(atLeast: 2).last == [])
  }

  @Test func setNullActionEmitsForAnObserverOfTheChildOnly() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let keeper = try await db.insert(ObKeeper.Draft(name: "k"))
    let ward = try await db.insert(ObWard.Draft(keeperID: keeper.id, label: "w"))
    let wards = Collector(db.from(ObWard.self).observe())
    #expect(try await wards.values(atLeast: 1) == [[ward]])
    await ObsSupport.settle(db)
    #expect(ObSupport.observers(db).first?.region?.tables.keys.sorted() == ["ob_ward"])

    let delta = try await ObSupport.delta(db) { _ = try await db.delete(ObKeeper.self, id: keeper.id) }
    #expect(delta == ObDelta(statements: 2, yields: 1))
    let last = try await wards.values(atLeast: 2).last
    #expect(last?.map(\.id) == [ward.id])
    #expect(last?.map(\.keeperID) == [nil])
  }
}
