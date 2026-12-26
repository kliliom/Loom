import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `WITHOUT ROWID` tables and the precision of `observe(_:id:)` (`07-observation.md` §6.9).
extension ObservationEmissionTests {
  // MARK: WITHOUT ROWID (rule 37)

  @Test func withoutRowIDTableNeedsNotifyChangesAndWarnsOnce() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }

    // The subscribing task's sink is carried to the fetch task, so the iterators are made in the recorded body.
    let ((), warnings) = try await Support.recordingWarnings {
      var first = db.from(ObLedger.self).observe().makeAsyncIterator()
      #expect(try await first.next() == [])

      // The update hook does not report the table: no refetch.
      let written = try await ObSupport.delta(db) {
        try await db.exec(raw: #"INSERT INTO "ob_ledger" ("id", "note") VALUES (1, 'x')"#)
      }
      #expect(written == ObDelta(statements: 1, yields: 0))

      let notified = await ObSupport.delta(db) { db.notifyChanges(in: ObLedger.self) }
      #expect(notified == ObDelta(statements: 1, yields: 1))
      #expect(try await first.next()?.map(\.note) == ["x"])

      // A second observer of the table, and a second fetch of the first one, log nothing more.
      var second = db.observe { db in try await db.from(ObLedger.self).fetchCount() }.makeAsyncIterator()
      #expect(try await second.next() == 1)
      await ObsSupport.settle(db)
    }
    #if DEBUG
    #expect(
      warnings == [
        #"observing "ob_ledger", a WITHOUT ROWID table: changes are not detected; call notifyChanges(tables:)"#
      ]
    )
    #else
    #expect(warnings.isEmpty)
    #endif
  }

  // MARK: Rowid precision (rule 34)

  @Test func rowidKeyedObserverFollowsItsRowOnly() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))
    #expect(ada.id == 1)

    let observed = Collector(db.observe(User.self, id: ada.id))
    #expect(try await observed.values(atLeast: 1) == [ada])
    await ObsSupport.settle(db)
    #expect(ObSupport.observers(db).first?.rowFilter == RowFilter(table: "user", rowIDs: [1]))

    // Another row: no emission and no refetch.
    let other = try await ObSupport.delta(db) {
      _ = try await db.update(User.self, id: bob.id) { $0.name = .set("bobby") }
    }
    #expect(other == ObDelta(statements: 1, yields: 0))
    let inserted = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(name: "cy")) }
    #expect(inserted == ObDelta(statements: 1, yields: 0))

    let updated = try await ObSupport.delta(db) {
      _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    }
    #expect(updated == ObDelta(statements: 2, yields: 1))
    #expect(try await observed.values(atLeast: 2).last??.name == "lovelace")

    let deleted = try await ObSupport.delta(db) { _ = try await db.delete(User.self, id: ada.id) }
    #expect(deleted == ObDelta(statements: 2, yields: 1))
    #expect(try await observed.values(atLeast: 3).last == .some(nil))
    // A fetch that found no row keeps the filter.
    #expect(ObSupport.observers(db).first?.rowFilter == RowFilter(table: "user", rowIDs: [1]))

    let restored = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(id: ada.id, name: "ada")) }
    #expect(restored == ObDelta(statements: 2, yields: 1))
    #expect(try await observed.values(atLeast: 4).last == ada)

    // More rows than a frame keeps: the entry is "whole table" and matches every filter.
    try await db.exec(
      raw: """
        INSERT INTO "user" ("name")
        WITH RECURSIVE "n" ("x") AS (SELECT 1 UNION ALL SELECT "x" + 1 FROM "n" WHERE "x" < \(ChangeBuffer.rowLimit + 1))
        SELECT 'u' || "x" FROM "n"
        """
    )
    let many = try await ObSupport.delta(db) {
      try await db.write { db in
        try await db.exec(raw: #"UPDATE "user" SET "name" = "name" || '!' WHERE "id" > 3"#)
      }
    }
    #expect(many == ObDelta(statements: 2, yields: 0))

    // Exactly as many as it keeps: still row by row, and none of them is the observed one.
    let limit = try await ObSupport.delta(db) {
      try await db.write { db in
        try await db.exec(raw: #"UPDATE "user" SET "name" = "name" || '?' WHERE "id" > 4"#)
      }
    }
    #expect(limit == ObDelta(statements: 1, yields: 0))
    #expect(observed.count == 4)
  }

  /// A type whose relationship reads its own table is observed at table level.
  @Test func selfReferencingTypeIsObservedAtTableLevel() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let root = try await db.insert(ObNode.Draft(parentID: nil, name: "root"))
    let child = try await db.insert(ObNode.Draft(id: 5, parentID: root.id, name: "child"))
    #expect(root.id == 1)

    let observed = Collector(db.observe(ObNode.self, id: root.id))
    #expect(try await observed.values(atLeast: 1).last??.children.map(\.id) == [5])
    await ObsSupport.settle(db)
    let observer = try #require(ObSupport.observers(db).first)
    #expect(observer.rowFilter == nil)
    #expect(observer.region?.tables.keys.sorted() == ["ob_node"])

    let updated = try await ObSupport.delta(db) {
      _ = try await db.update(ObNode.self, id: child.id) { $0.name = .set("renamed") }
    }
    #expect(updated.yields == 1)
    #expect(try await observed.values(atLeast: 2).last??.children.map(\.name) == ["renamed"])

    let inserted = try await ObSupport.delta(db) {
      _ = try await db.insert(ObNode.Draft(parentID: root.id, name: "second"))
    }
    #expect(inserted.yields == 1)
    #expect(try await observed.values(atLeast: 3).last??.children.map(\.name) == ["renamed", "second"])

    let deleted = try await ObSupport.delta(db) { _ = try await db.delete(ObNode.self, id: child.id) }
    #expect(deleted.yields == 1)
    #expect(try await observed.values(atLeast: 4).last??.children.map(\.name) == ["second"])
    #expect(observer.rowFilter == nil)
  }

  /// A fetch whose relationship statements did not run does not depend on other rows: its filter is in force, and
  /// the change that gives the row a child is a change of the table, which the next fetch answers by dropping it.
  @Test func selfReferencingTypeWithoutARowKeepsItsFilter() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let observed = Collector(db.observe(ObNode.self, id: 1))
    #expect(try await observed.values(atLeast: 1) == [nil])
    await ObsSupport.settle(db)
    let observer = try #require(ObSupport.observers(db).first)
    #expect(observer.rowFilter == RowFilter(table: "ob_node", rowIDs: [1]))

    let other = try await ObSupport.delta(db) { _ = try await db.insert(ObNode.Draft(id: 9, parentID: nil, name: "x")) }
    #expect(other == ObDelta(statements: 1, yields: 0))

    let own = try await ObSupport.delta(db) {
      _ = try await db.insert(ObNode.Draft(id: 1, parentID: nil, name: "root"))
    }
    #expect(own.yields == 1)
    #expect(try await observed.values(atLeast: 2).last??.name == "root")
    #expect(observer.rowFilter == nil)
  }

  /// A type whose relationship reads another table keeps its filter; the other table stays table-level.
  @Test func typeWithChildrenInAnotherTableKeepsItsFilter() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let first = try await db.insert(ObOrder.Draft(note: "one"))
    let second = try await db.insert(ObOrder.Draft(note: "two"))
    _ = try await db.insert(ObOrderItem.Draft(orderID: first.id, label: "a"))
    #expect(first.id == 1)

    let observed = Collector(db.observe(ObOrder.self, id: first.id))
    #expect(try await observed.values(atLeast: 1).last??.items.map(\.label) == ["a"])
    await ObsSupport.settle(db)
    let observer = try #require(ObSupport.observers(db).first)
    #expect(observer.rowFilter == RowFilter(table: "ob_order", rowIDs: [1]))
    #expect(observer.region?.tables.keys.sorted() == ["ob_order", "ob_order_item"])

    // Another order: no refetch.
    let otherOrder = try await ObSupport.delta(db) {
      _ = try await db.update(ObOrder.self, id: second.id) { $0.note = .set("zwei") }
    }
    #expect(otherOrder == ObDelta(statements: 1, yields: 0))

    // An item of another order: the insert, then the row statement and the item batch; nothing is delivered.
    let otherItem = try await ObSupport.delta(db) {
      _ = try await db.insert(ObOrderItem.Draft(orderID: second.id, label: "b"))
    }
    #expect(otherItem == ObDelta(statements: 3, yields: 0))

    let ownItem = try await ObSupport.delta(db) {
      _ = try await db.insert(ObOrderItem.Draft(orderID: first.id, label: "c"))
    }
    #expect(ownItem == ObDelta(statements: 3, yields: 1))
    #expect(try await observed.values(atLeast: 2).last??.items.map(\.label) == ["a", "c"])
    #expect(observer.rowFilter == RowFilter(table: "ob_order", rowIDs: [1]))
  }

  // MARK: Table-level keys (rule 35)

  @Test func uuidKeyedObserverRefetchesOnAnyRowOfItsTable() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let rows = try await ObSupport.insertUserFile(on: db)
    let other = try await db.insert(UserFile.Draft(userID: rows.user.id, fileID: rows.file.id, size: 20, count: 2))
    _ = try await db.insert(Attributes.Draft(userFileID: rows.userFile.id, key: "colour", value: "red"))

    let observed = Collector(db.observe(UserFile.self, id: rows.userFile.id))
    let initial = try await observed.values(atLeast: 1).last
    #expect(initial??.file == rows.file)
    #expect(initial??.attributes.map(\.key) == ["colour"])
    await ObsSupport.settle(db)
    let observer = try #require(ObSupport.observers(db).first)
    #expect(observer.rowFilter == nil)
    #expect(observer.region?.tables.keys.sorted() == ["attributes", "file", "user_file"])

    let yields = ObsSupport.yieldCount(db)
    let ((), recording) = try await db.recordingExecutedSQL(allTasks: true) {
      _ = try await db.update(UserFile.self, id: other.id) { $0.size = .set(99) }
      await ObsSupport.settle(db)
    }
    // The equal row is not delivered.
    #expect(ObsSupport.yieldCount(db) == yields)
    #expect(observed.count == 1)

    // The update, then the refetch: the row statement and the two relationship batches of `07` §5.
    #expect(recording.count == 6)
    #expect(recording.first?.hasPrefix(#"UPDATE "user_file""#) == true)
    #expect(
      recording.dropFirst().map(normalizedSQL) == [
        "BEGIN DEFERRED TRANSACTION",
        #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "#
          + #""user_file"."count" FROM "user_file" WHERE "user_file"."id" IN (?)"#,
        #"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN (?)"#,
        #"SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value" "#
          + #"FROM "attributes" WHERE "attributes"."user_file_id" IN (?) ORDER BY "attributes"."id""#,
        "COMMIT TRANSACTION",
      ]
    )

    // The relationship tables are part of the region.
    let renamed = try await ObSupport.delta(db) {
      _ = try await db.update(File.self, id: rows.file.id) { $0.path = .set("b.txt") }
    }
    #expect(renamed == ObDelta(statements: 4, yields: 1))
    #expect(try await observed.values(atLeast: 2).last??.file?.path == "b.txt")
  }

  @Test func identifiedViewObserverRefetchesWhenABaseTableChanges() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))

    let observed = Collector(db.observe(ObUserView.self, id: ada.id))
    #expect(try await observed.values(atLeast: 1).last??.name == "ada")
    await ObsSupport.settle(db)
    let observer = try #require(ObSupport.observers(db).first)
    // A view has no rowid, whatever its key's type.
    #expect(observer.rowFilter == nil)
    #expect(observer.region?.tables.keys.sorted() == ["ob_v_user", "user"])

    let own = try await ObSupport.delta(db) {
      _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    }
    #expect(own == ObDelta(statements: 2, yields: 1))
    #expect(try await observed.values(atLeast: 2).last??.name == "lovelace")

    // Another row of the base table: a refetch, and the equal row is not delivered.
    let other = try await ObSupport.delta(db) {
      _ = try await db.update(User.self, id: bob.id) { $0.name = .set("bobby") }
    }
    #expect(other == ObDelta(statements: 2, yields: 0))

    let deleted = try await ObSupport.delta(db) { _ = try await db.delete(User.self, id: ada.id) }
    #expect(deleted == ObDelta(statements: 2, yields: 1))
    #expect(try await observed.values(atLeast: 3).last == .some(nil))
  }
}
