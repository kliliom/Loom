import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `07-observation.md` §11, `RegionTests`: regions of cached statements (`12` §6.3 rules 20–22) and
/// `DatabaseRegion` itself.
extension RegionTests {
  private static func sizes(_ db: Database) -> some QueryProtocol<UserFile, (Int, Int)> {
    db.from(UserFile.self).select(\.size, \.count).where { $0.size > 1024 }
  }

  /// A cached statement served on the second run returns the same region without a further prepare.
  @Test func cachedStatementKeepsItsRegion() async throws {
    let db = try await CtSupport.open()
    defer { db.close() }
    _ = try await CtSupport.insertRunningRow(on: db)
    _ = CtSupport.tracker(db)

    let (_, first) = try await db.recordingReadRegion { try await Self.sizes(db).fetch() }
    let before = db.statementStatistics
    let (_, second) = try await db.recordingReadRegion { try await Self.sizes(db).fetch() }
    #expect(first.tables == ["user_file": ["size", "count"]])
    #expect(second == first)
    #expect(db.statementStatistics.prepares == before.prepares)
    #expect(db.statementStatistics.cacheHits == before.cacheHits + 1)

    // A nested scope gets the region of a cached statement too, and so does the scope around it.
    let (inner, outer) = try await db.recordingReadRegion {
      _ = try await db.from(User.self).fetch()
      return try await db.recordingReadRegion { try await Self.sizes(db).fetch() }.1
    }
    #expect(inner == first)
    #expect(outer.tables == ["user_file": ["size", "count"], "user": ["id", "name"]])
  }

  /// A statement cached before tracking was installed has no region; it obtains one on its first recorded use.
  @Test func statementCachedBeforeTrackingObtainsARegion() async throws {
    let db = try await CtSupport.open()
    defer { db.close() }
    _ = try await CtSupport.insertRunningRow(on: db)
    #expect(try await Self.sizes(db).fetch().count == 1)
    #expect(try await db.from(UserFile.self).fetchCount() == 1)
    #expect(!db.isChangeTrackingInstalled)
    // Without tracking there is nothing to record with.
    let refused = await Support.error { _ = try await db.recordingReadRegion { try await Self.sizes(db).fetch() } }
    #expect((refused as? LoomError)?.core == .unexpectedState)

    _ = CtSupport.tracker(db)
    let (rows, region) = try await db.recordingReadRegion { try await Self.sizes(db).fetch() }
    #expect(rows.count == 1)
    #expect(region.tables == ["user_file": ["size", "count"]])
    let (_, counted) = try await db.recordingReadRegion { try await db.from(UserFile.self).fetchCount() }
    #expect(counted.tables == ["user_file": []])

    // From then on it is an ordinary cached statement.
    let before = db.statementStatistics
    let (_, again) = try await db.recordingReadRegion { try await Self.sizes(db).fetch() }
    #expect(again == region)
    #expect(db.statementStatistics.prepares == before.prepares)
    #expect(db.statementStatistics.cacheHits == before.cacheHits + 1)
  }

  /// After a schema change SQLite re-prepares a cached statement inside its first step; the recorded region is the
  /// one of the re-prepared statement.
  @Test func schemaChangeRecordsTheRePreparedStatement() async throws {
    let db = try await CtSupport.open()
    defer { db.close() }
    _ = try await CtSupport.insertRunningRow(on: db)
    _ = CtSupport.tracker(db)
    let star = #"SELECT * FROM "user_file""#

    func everything() async throws -> DatabaseRegion {
      try await db.recordingReadRegion {
        try await db.cached { try await db.query(raw: star) { stmt, _, _ in try Int.column(of: stmt, at: 3) } }
      }.1
    }

    let columns: Set<String> = ["id", "user_id", "file_id", "size", "count"]
    #expect(try await everything().tables == ["user_file": columns])
    #expect(try await everything().tables == ["user_file": columns])
    let (_, projected) = try await db.recordingReadRegion { try await Self.sizes(db).fetch() }

    try await db.exec(raw: #"ALTER TABLE "user_file" ADD COLUMN "extra" TEXT"#)
    let before = db.statementStatistics
    // `*` now expands to one column more, and the region says so.
    #expect(try await everything().tables == ["user_file": columns.union(["extra"])])
    // A statement that names its columns reads what it read before, and its region is not lost.
    let (rows, after) = try await db.recordingReadRegion { try await Self.sizes(db).fetch() }
    #expect(rows.count == 1)
    #expect(after == projected)
    #expect(after.tables == ["user_file": ["size", "count"]])
    // Both came from the cache: the re-prepare is SQLite's own.
    #expect(db.statementStatistics.prepares == before.prepares)
    #expect(db.statementStatistics.cacheHits == before.cacheHits + 2)
    #expect(try await everything().tables == ["user_file": columns.union(["extra"])])
  }

  /// §6.9 rule 38: statements SQLite compiles again at every execution (`LIKE ?` on both measured libraries, a bound
  /// `LIMIT` on 3.54.0). The assertions hold whether or not the library re-prepares.
  @Test func statementsRePreparedAtEveryExecution() async throws {
    let db = try await CtSupport.open()
    defer { db.close() }
    _ = try await CtSupport.insertRunningRow(on: db)
    _ = CtSupport.tracker(db)

    func check(
      _ expected: [String: Set<String>],
      _ fetch: @DatabaseActor () async throws -> Int
    ) async throws {
      var regions: [DatabaseRegion] = []
      var statistics: [Database.StatementStatistics] = []
      for _ in 1...3 {
        let (count, region) = try await db.recordingReadRegion { try await fetch() }
        #expect(count == 1)
        regions.append(region)
        statistics.append(db.statementStatistics)
      }
      #expect(regions[0].tables == expected)
      #expect(regions[1] == regions[0])
      #expect(regions[2] == regions[0])
      // The second and the third fetch add no prepare of LoomCore's.
      #expect(statistics[2].prepares == statistics[0].prepares)
      #expect(statistics[2].cacheHits == statistics[0].cacheHits + 2)

      // One fetch outside every recording scope between two recorded ones.
      #expect(try await fetch() == 1)
      let (_, afterwards) = try await db.recordingReadRegion { try await fetch() }
      #expect(afterwards == regions[0])
      let (_, once) = try await db.recordingReadRegion { try await fetch() }
      #expect(once == regions[0])
    }

    try await check(["user": ["id", "name"]]) { try await db.from(User.self).limit(10).fetch().count }
    try await check(["file": ["id", "path"]]) {
      try await db.from(File.self).where { $0.path.like("/a%") }.fetch().count
    }
  }

  // MARK: DatabaseRegion

  @Test func regionUnionAndIntersection() {
    var region = DatabaseRegion(tables: ["user_file": ["size"]])
    #expect(!region.isEmpty)
    #expect(DatabaseRegion().isEmpty)

    // Column sets are merged.
    region.formUnion(DatabaseRegion(tables: ["user_file": ["count"], "file": ["path"]]))
    #expect(region.tables == ["user_file": ["size", "count"], "file": ["path"]])
    // A whole-table entry absorbs a column set, in either order.
    region.formUnion(DatabaseRegion(tables: ["user_file": []]))
    #expect(region.tables["user_file"] == [])
    region.formUnion(DatabaseRegion(tables: ["user_file": ["id"]]))
    #expect(region.tables["user_file"] == [])
    var whole = DatabaseRegion(tables: ["file": []])
    whole.formUnion(DatabaseRegion(tables: ["file": ["path"]]))
    #expect(whole.tables == ["file": []])
    var columns = DatabaseRegion(tables: ["file": ["path"]])
    columns.formUnion(DatabaseRegion(tables: ["file": []]))
    #expect(columns == whole)
    columns.formUnion(DatabaseRegion())
    #expect(columns == whole)

    func change(_ table: String, _ operation: Database.RowChange.Operation = .update) -> Database.RowChange {
      Database.RowChange(operation: operation, database: "main", table: table, rowID: 1)
    }
    #expect(region.intersects(change("user_file")))
    #expect(region.intersects(change("file", .insert)))
    #expect(region.intersects(change("file", .delete)))
    #expect(!region.intersects(change("user")))
    #expect(!region.intersects(change("User_File")))
    #expect(!DatabaseRegion().intersects(change("user_file")))
  }
}
