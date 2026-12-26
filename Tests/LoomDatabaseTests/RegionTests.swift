import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `07-observation.md` §11, `RegionTests`: what `recordingReadRegion` returns for Loom's fetches.
///
/// Change tracking is installed by creating the `ChangeTracker` directly; no observer is needed to record.
@DatabaseActor
@Suite struct RegionTests {
  private static let userFileColumns: Set<String> = ["id", "user_id", "file_id", "size", "count"]
  private static let fileColumns: Set<String> = ["id", "path"]
  private static let attributesColumns: Set<String> = ["id", "user_file_id", "key", "value"]

  /// The running example with one row in each table and change tracking installed.
  private static func open() async throws -> (db: Database, userFile: UserFile) {
    let db = try await CtSupport.open()
    let userFile = try await CtSupport.insertRunningRow(on: db)
    _ = CtSupport.tracker(db)
    return (db, userFile)
  }

  private static func projection(_ db: Database) -> some QueryProtocol<UserFile, (Int, Int)> {
    db.from(UserFile.self).select(\.size, \.count).where { $0.size > 1024 }
  }

  // MARK: The fetches of §5

  @Test func findRecordsTheRowAndItsRelationships() async throws {
    let (db, userFile) = try await Self.open()
    defer { db.close() }
    let (found, region) = try await db.recordingReadRegion { try await db.find(UserFile.self, id: userFile.id) }
    #expect(found?.attributes.count == 1)
    #expect(found?.file != nil)
    #expect(
      region.tables == [
        "user_file": Self.userFileColumns, "file": Self.fileColumns, "attributes": Self.attributesColumns,
      ]
    )
  }

  @Test func observeByIDRecordsTheRowTable() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    let id = User.ID(rawValue: 7)
    let (found, region) = try await db.recordingReadRegion {
      try await db.findRecordingRelationships(User.self, ids: [id])
    }
    #expect(found.rows.isEmpty)
    #expect(found.relationships.isEmpty)
    #expect(region.tables == ["user": ["id", "name"]])

    // The observer of `observe(_:id:)` holds that region and the row filter of §5.
    let (_, statements) = try await db.recordingExecutedSQL(allTasks: true) {
      let observed = Collector(db.observe(User.self, id: id))
      #expect(try await observed.values(atLeast: 1) == [nil])
      await ObsSupport.settle(db)
      let observer = try #require(db.service(ObservationService.self)?.registeredObservers.first)
      #expect(observer.region?.tables == ["user": ["id", "name"]])
      #expect(observer.rowFilter == RowFilter(table: "user", rowIDs: [7]))
    }
    #expect(statements.contains(#"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (?)"#))
  }

  @Test func projectionRecordsItsColumns() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    let (rows, region) = try await db.recordingReadRegion { try await Self.projection(db).fetch() }
    #expect(rows.count == 1)
    #expect(region.tables == ["user_file": ["size", "count"]])
  }

  /// The view's own name is in the region as a whole-table entry beside its base table, for `fetch()` and for
  /// `fetchCount()`.
  @Test func viewRecordsItsNameAndItsBaseTable() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    let (events, fetched) = try await db.recordingReadRegion { try await db.from(CustomerEvent.self).fetch() }
    #expect(events.map(\.name) == ["k"])
    #expect(fetched.tables == ["v_custom_data": [], "attributes": ["key"]])

    let (count, counted) = try await db.recordingReadRegion { try await db.from(CustomerEvent.self).fetchCount() }
    #expect(count == 1)
    #expect(counted.tables == ["v_custom_data": [], "attributes": []])

    let change = Database.RowChange(operation: .update, database: "main", table: "attributes", rowID: 1)
    #expect(fetched.intersects(change))
    #expect(counted.intersects(change))
  }

  @Test func countRecordsTheWholeTable() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    let (count, region) = try await db.recordingReadRegion { try await db.from(UserFile.self).fetchCount() }
    #expect(count == 1)
    #expect(region.tables == ["user_file": []])
  }

  // MARK: Virtual tables

  /// FTS5 prepares statements of its own while a query steps, on its first execution; the completed regions are
  /// the same for every execution (§6.13 rule 52).
  @Test func fts5RegionsAreEqualOnceCompleted() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    try await db.exec(raw: #"CREATE VIRTUAL TABLE "note_fts" USING fts5(body)"#)
    try await db.exec(raw: #"INSERT INTO "note_fts" ("body") VALUES ('hello world'), ('other text')"#)
    let tracker = CtSupport.tracker(db)
    let sql = #"SELECT rowid FROM "note_fts" WHERE "note_fts" MATCH ?"#

    func match() async throws -> DatabaseRegion {
      let (rows, region) = try await db.recordingReadRegion {
        try await db.cached {
          try await db.query(raw: sql, binding: "hello") { stmt, _, _ in try Int64.column(of: stmt, at: 0) }
        }
      }
      #expect(rows == [1])
      return region
    }

    let first = try await match()
    let second = try await match()
    #expect(second.tables["note_fts"] == ["ROWID", "note_fts"])
    for (table, columns) in second.tables {
      let recorded = try #require(first.tables[table], "the first execution did not record \(table)")
      #expect(recorded.isEmpty || (!columns.isEmpty && columns.isSubset(of: recorded)))
    }
    let completed = try await tracker.complete(first, on: db)
    #expect(try await tracker.complete(second, on: db) == completed)
    #expect(
      completed.tables.keys.sorted() == [
        "note_fts", "note_fts_config", "note_fts_content", "note_fts_data", "note_fts_docsize", "note_fts_idx",
      ]
    )
  }

  // MARK: Relationship regions (§6.9 rule 34)

  @Test func relationshipRegionOfUserFile() async throws {
    let (db, userFile) = try await Self.open()
    defer { db.close() }
    let all: Set<String> = ["user_file", "file", "attributes"]

    // The second call is served from the statement cache throughout.
    for run in 1...2 {
      let before = db.statementStatistics
      let (found, enclosing) = try await db.recordingReadRegion {
        try await db.findRecordingRelationships(UserFile.self, ids: [userFile.id])
      }
      #expect(found.rows.first?.attributes.count == 1)
      #expect(found.relationships.tables == ["file": Self.fileColumns, "attributes": Self.attributesColumns])
      #expect(found.relationships.tables["user_file"] == nil)
      // The reads of the nested scope are part of the enclosing one.
      #expect(Set(enclosing.tables.keys) == all)
      #expect(enclosing.tables["user_file"] == Self.userFileColumns)
      #expect(enclosing.tables["file"] == Self.fileColumns)
      if run == 2 {
        #expect(db.statementStatistics.prepares == before.prepares)
        #expect(db.statementStatistics.cacheHits == before.cacheHits + 3)
      }
    }

    // A missing row has no relationship to load.
    let (missing, region) = try await db.recordingReadRegion {
      try await db.findRecordingRelationships(UserFile.self, ids: [UserFile.ID(rawValue: UUID())])
    }
    #expect(missing.rows.isEmpty)
    #expect(missing.relationships.isEmpty)
    #expect(Set(region.tables.keys) == ["user_file"])
    // No id at all runs no statement.
    let none = try await db.findRecordingRelationships(UserFile.self, ids: [])
    #expect(none.rows.isEmpty && none.relationships.isEmpty)
  }

  @Test func relationshipRegionOfASelfReference() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    let root = try await db.insert(CtNode.Draft(parentID: nil, name: "root"))
    let child = try await db.insert(CtNode.Draft(parentID: root.id, name: "child"))

    let found = try await db.findRecordingRelationships(CtNode.self, ids: [root.id])
    #expect(found.rows.first?.children == [child])
    #expect(found.relationships.tables == ["ct_node": ["id", "parent_id", "name"]])
    // A node without children still runs the statement that looks for them.
    let leaf = try await db.findRecordingRelationships(CtNode.self, ids: [child.id])
    #expect(leaf.rows.first?.children.isEmpty == true)
    #expect(leaf.relationships.tables["ct_node"] != nil)
    // A missing node does not.
    let missing = try await db.findRecordingRelationships(CtNode.self, ids: [CtNode.ID(rawValue: 99)])
    #expect(missing.rows.isEmpty)
    #expect(missing.relationships.isEmpty)

    // The observer of a node therefore has no row filter; the observer of a missing node has one.
    let observed = Collector(db.observe(CtNode.self, id: root.id))
    try await observed.values(atLeast: 1)
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))
    #expect(service.registeredObservers.first?.rowFilter == nil)
    #expect(service.registeredObservers.first?.region?.tables.keys.sorted() == ["ct_node"])
    observed.cancel()
    try await observed.end()
    try await ObsSupport.eventually { !service.isActive }

    let absent = Collector(db.observe(CtNode.self, id: CtNode.ID(rawValue: 99)))
    #expect(try await absent.values(atLeast: 1) == [nil])
    await ObsSupport.settle(db)
    #expect(service.registeredObservers.first?.rowFilter == RowFilter(table: "ct_node", rowIDs: [99]))
  }

  @Test func relationshipRegionWithoutAKeyToFollow() async throws {
    let (db, _) = try await Self.open()
    defer { db.close() }
    let node = try await db.insert(CtNode.Draft(parentID: nil, name: "root"))
    let loose = try await db.insert(CtLeaf.Draft(nodeID: nil))
    let bound = try await db.insert(CtLeaf.Draft(nodeID: node.id))

    // A row whose to-one key is NULL has nothing to follow: no statement, an empty region.
    let (without, enclosing) = try await db.recordingReadRegion {
      try await db.findRecordingRelationships(CtLeaf.self, ids: [loose.id])
    }
    #expect(without.rows.first?.node == nil)
    #expect(without.relationships.isEmpty)
    #expect(enclosing.tables == ["ct_leaf": ["id", "node_id"]])

    let with = try await db.findRecordingRelationships(CtLeaf.self, ids: [bound.id])
    #expect(with.rows.first?.node?.name == "root")
    #expect(with.relationships.tables == ["ct_node": ["id", "parent_id", "name"]])

    // A type without relationships records none.
    let user = try await db.insert(User.Draft(name: "bob"))
    let plain = try await db.findRecordingRelationships(User.self, ids: [user.id])
    #expect(plain.rows == [user])
    #expect(plain.relationships.isEmpty)
  }
}
