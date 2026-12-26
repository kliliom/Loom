import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 6 part of `05-relationships.md` §11 (`13-roadmap.md` §2): `liveRefreshes` **[live]**, the
/// live-object counterpart of `observationReloads` in `RelationshipObservationTests`, on the same rows.
///
/// The database is opened with `Database.openInMemory(configuration:)` and the running schema, as `05` §11 asks
/// of a marked case.
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct RelationshipLiveTests {
  /// `liveRefreshes`: change a child row → the live object of the parent is refreshed once and holds the new
  /// child (`08-live-objects.md` Requirement 3). For each kind of change of a to-many child and for the to-one
  /// target.
  @Test func liveRefreshes() async throws {
    let (db, rows) = try await RelationshipObservationTests.seeded()
    defer { db.close() }

    let live = try #require(try await db.live(UserFile.self, id: rows.parent.id))
    await LiveSupport.idle(db)
    // The object is created with its relationships loaded.
    #expect(await live.value.file == rows.files[0])
    #expect(await live.value.attributes == rows.children)
    // The relationship tables are in the region of the type, and none of the loads reads `user_file` itself.
    let state = try #require(LiveSupport.state(UserFile.self, on: db))
    #expect(Set(state.region?.tables.keys.map { $0 } ?? []) == ["user_file", "file", "attributes"])
    #expect(!state.relationshipsReadOwnTable)

    /// Runs one write and expects exactly one refresh that assigns; returns the row the object holds then.
    func afterOneRefresh(_ write: @DatabaseActor () async throws -> Void) async throws -> UserFile {
      let assignments = Sx6Counter()
      await Sx6Live.track(live, into: assignments)
      let passes = LiveSupport.passCount(db)
      let iterations = LiveSupport.iterationCount(db)
      try await write()
      await LiveSupport.idle(db)
      #expect(LiveSupport.passCount(db) == passes + 1)
      #expect(LiveSupport.iterationCount(db) == iterations + 1)
      #expect(assignments.count == 1)
      #expect(await live.isDeleted == false)
      let value = await live.value
      // What the object holds is what a fetch by key returns.
      #expect(try await db.find(UserFile.self, id: rows.parent.id) == value)
      return value
    }

    // A child row is changed.
    let updated = try await afterOneRefresh {
      _ = try await db.update(Attributes.self, id: rows.children[0].id) { $0.value = .set("green") }
    }
    #expect(updated.attributes.map(\.value) == ["green", "round"])
    #expect(updated.id == rows.parent.id)

    // A child row is added, and one is removed.
    let added = try await afterOneRefresh {
      _ = try await db.insert(Attributes.Draft(userFileID: rows.parent.id, key: "size", value: "big"))
    }
    #expect(added.attributes.map(\.key) == ["color", "shape", "size"])
    let removed = try await afterOneRefresh { _ = try await db.delete(Attributes.self, id: rows.children[1].id) }
    #expect(removed.attributes.map(\.key) == ["color", "size"])

    // The to-one target is changed.
    let renamed = try await afterOneRefresh {
      _ = try await db.update(File.self, id: rows.files[0].id) { $0.path = .set("/renamed") }
    }
    #expect(renamed.file?.path == "/renamed")
    #expect(renamed.attributes == removed.attributes)

    // The foreign key is changed: the object holds the other target.
    let moved = try await afterOneRefresh {
      _ = try await db.update(UserFile.self, id: rows.parent.id) { $0.fileID = .set(rows.files[1].id) }
    }
    #expect(moved.file == rows.files[1])

    // Several child rows in one transaction: one refresh.
    let both = try await afterOneRefresh {
      try await db.write { db in
        _ = try await db.update(Attributes.self, id: rows.children[0].id) { $0.value = .set("teal") }
        _ = try await db.insert(Attributes.Draft(userFileID: rows.parent.id, key: "tone", value: "dark"))
      }
    }
    #expect(both.attributes.map(\.value) == ["teal", "big", "dark"])

    // A child of another parent: a change of a relationship table marks the whole type, so the row is fetched
    // again with its children, and it is equal, so nothing is assigned (`08` §6.5 rule 21).
    let assignments = Sx6Counter()
    await Sx6Live.track(live, into: assignments)
    var recorded = try await LiveSupport.recordingAllTasks(on: db) {
      _ = try await db.update(Attributes.self, id: rows.siblingChild.id) { $0.value = .set("navy") }
    }
    #expect(recorded.filter { $0.contains(#"FROM "user_file""#) }.count == 1)
    #expect(recorded.filter { $0.contains(#"FROM "attributes""#) }.count == 1)
    #expect(assignments.count == 0)
    #expect(await live.value == both)

    // A table no statement of the fetch reads: no pass.
    let passes = LiveSupport.passCount(db)
    recorded = try await LiveSupport.recordingAllTasks(on: db) { _ = try await db.insert(User.Draft(name: "bob")) }
    #expect(recorded == [User.insertSQL])
    #expect(LiveSupport.passCount(db) == passes)
    #expect(assignments.count == 0)
  }

  /// Two parents live at once: a change of one parent's child fetches both in one statement with one batch per
  /// relationship (`08` Requirement 4), and assigns to the one whose children changed.
  @Test func aChildChangeRefreshesTheParentsOfTheTypeWithOneFetch() async throws {
    let (db, rows) = try await RelationshipObservationTests.seeded()
    defer { db.close() }

    let lives = try await db.live(UserFile.self, ids: [rows.parent.id, rows.sibling.id])
    await LiveSupport.idle(db)
    #expect(lives.map(\.id) == [rows.parent.id, rows.sibling.id])
    #expect(await lives[1].value.attributes == [rows.siblingChild])
    #expect(await lives[1].value.file == rows.files[1])
    let parentAssignments = Sx6Counter()
    let siblingAssignments = Sx6Counter()
    await Sx6Live.track(lives[0], into: parentAssignments)
    await Sx6Live.track(lives[1], into: siblingAssignments)

    let recorded = try await LiveSupport.recordingAllTasks(on: db) {
      _ = try await db.update(Attributes.self, id: rows.siblingChild.id) { $0.value = .set("navy") }
    }
    // The update, then the pass: one transaction with the row statement and the two relationship batches.
    #expect(recorded.count == 6)
    #expect(recorded.dropFirst().first == "BEGIN DEFERRED TRANSACTION")
    #expect(recorded.last == "COMMIT TRANSACTION")
    for text in [
      #"FROM "user_file" WHERE "user_file"."id" IN (?, ?)"#,
      #"FROM "file" WHERE "file"."id" IN (?, ?)"#,
      #"FROM "attributes" WHERE "attributes"."user_file_id" IN (?, ?)"#,
    ] {
      #expect(recorded.filter { $0.contains(text) }.count == 1, "\(text)")
    }

    #expect(siblingAssignments.count == 1)
    #expect(parentAssignments.count == 0)
    #expect(await lives[1].value.attributes.map(\.value) == ["navy"])
    #expect(await lives[0].value.attributes == rows.children)

    // The parent row is deleted: its object is marked and keeps its last children (`08` §6.4 rule 17). The
    // children go first, in the same transaction, because nothing cascades in the running schema.
    try await db.write { db in
      _ = try await db.delete(Attributes.self, ids: rows.children.map(\.id))
      _ = try await db.delete(UserFile.self, id: rows.parent.id)
    }
    await LiveSupport.idle(db)
    #expect(await lives[0].isDeleted)
    #expect(await lives[0].value.attributes == rows.children)
    #expect(await lives[1].isDeleted == false)
  }
}
