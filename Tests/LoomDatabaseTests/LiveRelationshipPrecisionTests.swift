import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveRelationshipPrecisionTests` (§6.8 rule 32): the rowid lookup of rule 11 is used
/// only while no relationship load of the type has read the type's own table.
@DatabaseActor
@Suite struct LiveRelationshipPrecisionTests {
  /// "`Node` (`Int` key, `parentID: Node.ID?`, `children: [Node]`) with root 1 and child 5:
  /// `live(Node.self, id: 1)` shows the new children after an update of row 5, after an insert of a second child
  /// and after a delete of row 5, and the type's `relationshipsReadOwnTable` is `true` after the creating fetch."
  @Test func aToManyToTheTypeItselfIsRefreshedAtTableLevel() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    try await db.exec(
      raw: #"INSERT INTO "le_node" ("id", "parent_id", "name") VALUES (1, NULL, 'root'), (5, 1, 'child')"#
    )
    let root = try #require(try await db.live(LeNode.self, id: 1))
    let state = try #require(LiveSupport.state(LeNode.self, on: db))
    // After the creating fetch, before any pass.
    #expect(state.relationshipsReadOwnTable)
    #expect(state.region?.tables.keys.sorted() == ["le_node"])
    await LiveSupport.idle(db)
    #expect(await root.value.children.map(\.name) == ["child"])
    #expect(state.idsByRowID == [1: 1])
    var iterations = LiveSupport.iterationCount(db)

    /// Runs one statement and expects one iteration of one pass for it.
    func afterOneRefresh(_ sql: String) async throws {
      try await db.exec(raw: sql)
      // The batch names a rowid without an entry; the whole type is marked all the same.
      await LiveSupport.idle(db)
      #expect(LiveSupport.iterationCount(db) == iterations + 1)
      iterations += 1
    }

    try await afterOneRefresh(#"UPDATE "le_node" SET "name" = 'renamed' WHERE "id" = 5"#)
    #expect(await root.value.children.map(\.name) == ["renamed"])

    try await afterOneRefresh(#"INSERT INTO "le_node" ("id", "parent_id", "name") VALUES (6, 1, 'second')"#)
    #expect(await root.value.children.map(\.id) == [5, 6])

    try await afterOneRefresh(#"DELETE FROM "le_node" WHERE "id" = 5"#)
    #expect(await root.value.children.map(\.name) == ["second"])
    #expect(await root.value.name == "root")
    #expect(await !root.isDeleted)
    #expect(state.relationshipsReadOwnTable)
  }

  /// "`Order` (`Int` key, `items: [OrderItem]` in another table): updating order 2 runs no refresh for the live
  /// order 1, and the flag stays `false`."
  @Test func aToManyToAnotherTableKeepsRowidPrecision() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let orders = try await db.insert(contentsOf: [LeOrder.Draft(note: "one"), LeOrder.Draft(note: "two")])
    let item = try await db.insert(LeOrderItem.Draft(orderID: orders[0].id, label: "a"))
    _ = try await db.insert(LeOrderItem.Draft(orderID: orders[1].id, label: "b"))
    let live = try #require(try await db.live(LeOrder.self, id: orders[0].id))
    let state = try #require(LiveSupport.state(LeOrder.self, on: db))
    #expect(!state.relationshipsReadOwnTable)
    #expect(state.region?.tables.keys.sorted() == ["le_order", "le_order_item"])
    await LiveSupport.idle(db)
    #expect(await live.value.items == [item])

    // Order 2: the statement itself and nothing else.
    var iterations = LiveSupport.iterationCount(db)
    let passes = LiveSupport.passCount(db)
    let statements = ObsSupport.statementCount(db)
    try await db.exec(raw: #"UPDATE "le_order" SET "note" = 'changed' WHERE "id" = 2"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations)
    #expect(LiveSupport.passCount(db) == passes)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(state.dirty.isEmpty)
    #expect(!state.allDirty)
    #expect(!state.relationshipsReadOwnTable)

    // Order 1 itself, and a row of the relationship table, do refresh it.
    try await db.exec(raw: #"UPDATE "le_order" SET "note" = 'first' WHERE "id" = 1"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await live.value.note == "first")
    iterations += 1
    try await db.exec(raw: #"UPDATE "le_order_item" SET "label" = 'z' WHERE "id" = 1"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await live.value.items.map(\.label) == ["z"])
    #expect(!state.relationshipsReadOwnTable)
  }
}
