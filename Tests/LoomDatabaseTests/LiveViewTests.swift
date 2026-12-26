import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveViewTests` (§6.8 rule 30; `07-observation.md` §6.13).
@DatabaseActor
@Suite struct LiveViewTests {
  /// "A live object of an identified view refreshes when a base table changes and is marked deleted when the
  /// view stops yielding its row."
  @Test func aLiveObjectOfAViewFollowsItsBaseTable() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let users = try await db.insert(contentsOf: [LeUser.Draft(name: "ada"), LeUser.Draft(name: "bob")])
    let live = try #require(try await db.live(LeUserView.self, id: users[0].id))
    await LiveSupport.idle(db)
    #expect(await live.value == LeUserView(id: users[0].id, name: "ada"))
    let state = try #require(LiveSupport.state(LeUserView.self, on: db))
    // The view's own name is in no batch; its base table is in the region.
    #expect(state.region?.tables["le_user"] != nil)
    #expect(state.idsByRowID.isEmpty)
    var iterations = LiveSupport.iterationCount(db)

    /// Runs one write and expects one iteration of one pass for it.
    func afterOneRefresh(_ write: @DatabaseActor () async throws -> Void) async throws {
      try await write()
      await LiveSupport.idle(db)
      #expect(LiveSupport.iterationCount(db) == iterations + 1)
      iterations += 1
    }

    try await afterOneRefresh { _ = try await db.update(LeUser.self, id: users[0].id) { $0.name = .set("lovelace") } }
    #expect(await live.value.name == "lovelace")
    #expect(await !live.isDeleted)

    // Any row of the base table marks the view's objects; an equal snapshot is not assigned.
    try await afterOneRefresh { _ = try await db.update(LeUser.self, id: users[1].id) { $0.name = .set("bobby") } }
    #expect(await live.value.name == "lovelace")

    // The base row stays, and the view stops yielding it.
    try await afterOneRefresh { _ = try await db.update(LeUser.self, id: users[0].id) { $0.name = .set("hidden") } }
    #expect(await live.isDeleted)
    #expect(await live.value.name == "lovelace")
    #expect(try await db.find(LeUser.self, id: users[0].id)?.name == "hidden")

    // It yields the row again.
    try await afterOneRefresh { _ = try await db.update(LeUser.self, id: users[0].id) { $0.name = .set("ada") } }
    #expect(await !live.isDeleted)
    #expect(await live.value.name == "ada")

    // The base row is deleted.
    try await afterOneRefresh { _ = try await db.delete(LeUser.self, id: users[0].id) }
    #expect(await live.isDeleted)
    #expect(await live.value.name == "ada")
  }

  /// "A live object of an identified view that reads an FTS5 table refreshes after an insert into that table (the
  /// type's region contains the shadow tables, `07` §6.13)."
  @Test func aLiveObjectOfAViewOverAnFTS5TableFollowsItsShadowTables() async throws {
    let db = try await Support.memory()
    defer { db.close() }
    for statement in LeSupport.ftsDDL {
      try await db.exec(raw: statement)
    }
    try await db.exec(raw: #"INSERT INTO "le_note_fts" (body) VALUES ('hello world')"#)

    let live = try #require(try await db.live(LeNoteMatches.self, id: 1))
    await LiveSupport.idle(db)
    #expect(await live.value == LeNoteMatches(id: 1, matches: 1))
    let state = try #require(LiveSupport.state(LeNoteMatches.self, on: db))
    let region = try #require(state.region)
    // The view itself, the virtual table, and the shadow tables its writes are reported for.
    #expect(
      Set(region.tables.keys) == [
        "le_v_note_matches", "le_note_fts", "le_note_fts_config", "le_note_fts_content", "le_note_fts_data",
        "le_note_fts_docsize", "le_note_fts_idx",
      ]
    )
    var iterations = LiveSupport.iterationCount(db)

    try await db.exec(raw: #"INSERT INTO "le_note_fts" (body) VALUES ('hello again')"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await live.value.matches == 2)
    iterations += 1

    // A row that does not match refreshes the object as well, with an equal snapshot.
    try await db.exec(raw: #"INSERT INTO "le_note_fts" (body) VALUES ('goodbye')"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await live.value.matches == 2)
    iterations += 1

    try await db.exec(raw: #"DELETE FROM "le_note_fts" WHERE rowid = 1"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await live.value.matches == 1)
    #expect(await !live.isDeleted)
  }
}
