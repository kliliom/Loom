import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 5 part of `05-relationships.md` §11 (`13-roadmap.md` §2): `observationReloads` **[observation]**.
/// `liveRefreshes` **[live]** is Phase 6 (`08-live-objects.md`): it is in `RelationshipLiveTests`.
///
/// The database is opened with `Database.openInMemory(configuration:)` and the running schema, as `05` §11 asks
/// of a marked case.
@DatabaseActor
@Suite struct RelationshipObservationTests {
  struct Rows {
    var user: User
    var files: [File]
    var parent: UserFile
    var sibling: UserFile
    var children: [Attributes]
    var siblingChild: Attributes
  }

  /// One user, two files, two `UserFile` rows; the first has two `Attributes` rows, the second one.
  static func seeded() async throws -> (db: Database, rows: Rows) {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let files = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
    let parent = try await db.insert(UserFile.Draft(userID: user.id, fileID: files[0].id, size: 10, count: 2))
    let sibling = try await db.insert(UserFile.Draft(userID: user.id, fileID: files[1].id, size: 5, count: 4))
    let children = try await db.insert(contentsOf: [
      Attributes.Draft(userFileID: parent.id, key: "color", value: "red"),
      Attributes.Draft(userFileID: parent.id, key: "shape", value: "round"),
    ])
    let siblingChild = try await db.insert(Attributes.Draft(userFileID: sibling.id, key: "color", value: "blue"))
    let rows = Rows(
      user: user,
      files: files,
      parent: parent,
      sibling: sibling,
      children: children,
      siblingChild: siblingChild
    )
    return (db, rows)
  }

  /// `observationReloads`: change a child row → the observation of the parent emits once with the new child.
  /// By key, for each kind of change of a to-many child and for the to-one target.
  @Test func observationReloads() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }

    let observed = Collector(db.observe(UserFile.self, id: rows.parent.id))
    let first = try #require(try await observed.values(atLeast: 1).first ?? nil)
    #expect(first.file == rows.files[0])
    #expect(first.attributes == rows.children)
    await ObsSupport.settle(db)
    var yields = ObsSupport.yieldCount(db)

    /// Runs one write and expects exactly one emission; returns the row emitted.
    func afterOneEmission(_ write: @DatabaseActor () async throws -> Void) async throws -> UserFile {
      try await write()
      await ObsSupport.settle(db)
      #expect(ObsSupport.yieldCount(db) == yields + 1)
      yields += 1
      let values = try await observed.values(atLeast: yields)
      #expect(values.count == yields)
      return try #require(values.last ?? nil)
    }
    #expect(yields == 1)

    // A child row is changed.
    let updated = try await afterOneEmission {
      _ = try await db.update(Attributes.self, id: rows.children[0].id) { $0.value = .set("green") }
    }
    #expect(updated.attributes.map(\.value) == ["green", "round"])
    #expect(updated.id == rows.parent.id)

    // A child row is added, and one is removed.
    let added = try await afterOneEmission {
      _ = try await db.insert(Attributes.Draft(userFileID: rows.parent.id, key: "size", value: "big"))
    }
    #expect(added.attributes.map(\.key) == ["color", "shape", "size"])
    let removed = try await afterOneEmission { _ = try await db.delete(Attributes.self, id: rows.children[1].id) }
    #expect(removed.attributes.map(\.key) == ["color", "size"])

    // The to-one target is changed.
    let renamed = try await afterOneEmission {
      _ = try await db.update(File.self, id: rows.files[0].id) { $0.path = .set("/renamed") }
    }
    #expect(renamed.file?.path == "/renamed")
    #expect(renamed.attributes == removed.attributes)

    // Several child rows in one transaction: one emission.
    let both = try await afterOneEmission {
      try await db.write { db in
        _ = try await db.update(Attributes.self, id: rows.children[0].id) { $0.value = .set("teal") }
        _ = try await db.insert(Attributes.Draft(userFileID: rows.parent.id, key: "tone", value: "dark"))
      }
    }
    #expect(both.attributes.map(\.value) == ["teal", "big", "dark"])

    // A child of another parent: the relationship tables are observed as whole tables, so the row is fetched
    // again, and it is equal with its children, so nothing is emitted.
    let recorded = try await SxObs.statements(on: db) {
      _ = try await db.update(Attributes.self, id: rows.siblingChild.id) { $0.value = .set("navy") }
    }
    #expect(recorded.filter { $0.contains(#"FROM "user_file""#) }.count == 1)
    #expect(ObsSupport.yieldCount(db) == yields)

    // A table no statement of the fetch reads: no refetch.
    let outside = try await SxObs.statements(on: db) { _ = try await db.insert(User.Draft(name: "bob")) }
    #expect(outside == [User.insertSQL])
    #expect(ObsSupport.yieldCount(db) == yields)
  }

  /// The same through a query: `fetch()` loads the relationships of its rows, so the child tables are in the
  /// region and the rows compare with their children (`05` §6.1 rule 3).
  @Test func queryObservationReloads() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }

    let observed = Collector(db.from(UserFile.self).order(\.size, .desc).observe())
    let first = try #require(try await observed.values(atLeast: 1).first)
    #expect(first.map(\.id) == [rows.parent.id, rows.sibling.id])
    #expect(first.map(\.attributes) == [rows.children, [rows.siblingChild]])
    await ObsSupport.settle(db)
    let yields = ObsSupport.yieldCount(db)

    _ = try await db.update(Attributes.self, id: rows.siblingChild.id) { $0.value = .set("navy") }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    let second = try #require(try await observed.values(atLeast: 2).last)
    #expect(second.map(\.attributes.count) == [2, 1])
    #expect(second[1].attributes.map(\.value) == ["navy"])
    #expect(second[0] == first[0])

    _ = try await db.update(File.self, id: rows.files[1].id) { $0.path = .set("/c") }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 2)
    #expect(try await observed.values(atLeast: 3).last?.map(\.file?.path) == ["/a", "/c"])
  }

  /// `05` requirement 14: `excludingRelationships()` loads nothing, so the child tables are not in the region of
  /// its observation and a change of a child row runs no refetch.
  @Test func excludingRelationshipsObservesTheParentTableOnly() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }

    let observed = Collector(db.from(UserFile.self).excludingRelationships().order(\.size).observe())
    let first = try #require(try await observed.values(atLeast: 1).first)
    #expect(first.allSatisfy { $0.file == nil && $0.attributes.isEmpty })
    await ObsSupport.settle(db)
    let yields = ObsSupport.yieldCount(db)

    let recorded = try await SxObs.statements(on: db) {
      _ = try await db.update(Attributes.self, id: rows.children[0].id) { $0.value = .set("green") }
      _ = try await db.update(File.self, id: rows.files[0].id) { $0.path = .set("/renamed") }
    }
    #expect(recorded.count == 2)
    #expect(!recorded.contains { $0.contains(#"FROM "user_file""#) })
    #expect(ObsSupport.yieldCount(db) == yields)

    _ = try await db.update(UserFile.self, id: rows.parent.id) { $0.size = .set(1) }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await observed.values(atLeast: 2).last?.map(\.id) == [rows.parent.id, rows.sibling.id])
  }
}
