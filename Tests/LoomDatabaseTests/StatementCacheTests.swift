import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `03-query-dsl.md` §11 `StatementCacheTests` and the query cases of `10-database-and-configuration.md` §11
/// `StatementCacheTests`: every execution of a query runs inside `cached {}`, and the raw `db.fetch(_:as:)` does
/// not. The counters are LoomCore's `statementStatistics`, which count its own cache and not the re-compilation
/// SQLite performs on its own (`03` §6.2 rule 9).
@DatabaseActor
@Suite struct StatementCacheTests {
  /// What `body` added to the counters.
  private func added(
    on db: Database,
    _ body: @DatabaseActor () async throws -> Void
  ) async rethrows -> (prepares: Int, cacheHits: Int) {
    let before = db.statementStatistics
    try await body()
    let after = db.statementStatistics
    return (after.prepares - before.prepares, after.cacheHits - before.cacheHits)
  }

  /// `03` §11: executing the same query shape with different values prepares once.
  @Test func sameShapeWithDifferentValuesPreparesOnce() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }

    var counts: [Int] = []
    let fetches = try await added(on: db) {
      for name in ["ada", "grace", "nobody", "edsger"] {
        counts.append(try await db.from(User.self).where { $0.name == name }.fetch().count)
      }
    }
    #expect(counts == [1, 1, 0, 1])
    #expect(fetches.prepares == 1 && fetches.cacheHits == 3)

    // A projection, a count and the two bulk writes are cached the same way (requirement 8).
    var sizes: [[Int]] = []
    let projections = try await added(on: db) {
      for size in [6, 20] {
        sizes.append(try await db.from(UserFile.self).select(\.size).where { $0.size > size }.order(\.size).fetch())
      }
    }
    #expect(sizes == [[10, 30], [30]])
    #expect(projections.prepares == 1 && projections.cacheHits == 1)
    let countStatements = try await added(on: db) {
      for size in [6, 20, 100] {
        _ = try await db.from(UserFile.self).where { $0.size > size }.fetchCount()
      }
    }
    #expect(countStatements.prepares == 1 && countStatements.cacheHits == 2)
    let updates = try await added(on: db) {
      for size in [6, 20] {
        _ = try await db.from(UserFile.self).where { $0.size > size }.update(\.count, to: size)
      }
    }
    #expect(updates.prepares == 1 && updates.cacheHits == 1)
    let deletes = try await added(on: db) {
      for key in ["x", "y", "z"] {
        _ = try await db.from(Attributes.self).where { $0.key == key }.delete()
      }
    }
    #expect(deletes.prepares == 1 && deletes.cacheHits == 2)

    // Another shape is another entry: an `in(array:)` list has one `?` per element (§6.2 rule 12).
    let lists = try await added(on: db) {
      for sizes in [[5], [5, 10], [10, 30]] {
        _ = try await db.from(UserFile.self).select(\.id).where { $0.size.in(array: sizes) }.fetch()
      }
    }
    #expect(lists.prepares == 2 && lists.cacheHits == 1)
  }

  /// `03` §11: paging `limit(20).offset(n)` through ten values of `n` adds one to `prepares`. `10` §11: two fetches
  /// that differ only in the count given to `limit(_:)` share one cache entry.
  @Test func pagingSharesOneCacheEntry() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let users = db.from(User.self).order(\.id)

    let paging = try await added(on: db) {
      for page in 0..<10 {
        _ = try await users.limit(20).offset(page * 20).fetch()
      }
    }
    #expect(paging.prepares == 1 && paging.cacheHits == 9)

    var first: [User] = []
    var second: [User] = []
    let limitOne = try await added(on: db) { first = try await users.limit(1).fetch() }
    let limitTwo = try await added(on: db) { second = try await users.limit(2).fetch() }
    #expect(first == [fixture.rows.users[0]] && second == Array(fixture.rows.users[0...1]))
    #expect(limitOne.prepares == 1 && limitOne.cacheHits == 0)
    #expect(limitTwo.prepares == 0 && limitTwo.cacheHits == 1)
  }

  /// `03` §11: `fetchOne` of one query shape adds one to `prepares` however often it runs.
  @Test func fetchOnePreparesOnce() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let users = db.from(User.self).order(\.id)

    let repeated = try await added(on: db) {
      for _ in 0..<5 {
        _ = try await users.fetchOne()
      }
    }
    #expect(repeated.prepares == 1 && repeated.cacheHits == 4)
    // The literal limit makes the text independent of the query's own limit.
    let limited = try await added(on: db) {
      for limit in [1, 5, 20] {
        _ = try await users.limit(limit).fetchOne()
      }
    }
    #expect(limited.prepares == 0 && limited.cacheHits == 3)
    // With an offset it is one more text, whatever the offset.
    let skipping = try await added(on: db) {
      for offset in 0..<4 {
        _ = try await users.offset(offset).fetchOne()
      }
    }
    #expect(skipping.prepares == 1 && skipping.cacheHits == 3)
  }

  /// `03` §11: a relationship-loading fetch outside a transaction adds its SELECT and its loading statements to
  /// `prepares`, and nothing for the transaction statements around them.
  @Test func relationshipFetchCountsItsOwnStatements() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let userFiles = db.from(UserFile.self).order(\.size)

    var recording: [String] = []
    let first = try await added(on: db) {
      recording = try await db.recordingExecutedSQL { try await userFiles.fetch() }.1
    }
    // Five statements stepped, three of them Loom's.
    #expect(recording.count == 5)
    #expect(SpSupport.transactionStatements(recording) == ["BEGIN DEFERRED TRANSACTION", "COMMIT TRANSACTION"])
    #expect(first.prepares == 3 && first.cacheHits == 0)

    let second = try await added(on: db) { _ = try await userFiles.fetch() }
    #expect(second.prepares == 0 && second.cacheHits == 3)
  }

  /// `03` §11, `10` §11: `db.fetch(stmt, as:)` called three times adds three to `prepares` and nothing to
  /// `cacheHits`; the same three calls inside `db.cached {}` add one and two.
  @Test func rawFetchIsCachedOnlyInsideCached() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let minimum = 6
    let statement: SQLStatement = """
      SELECT \(UserFile.selectList, mode: .raw) FROM \(UserFile.tableName, mode: .raw)
      WHERE \(UserFile.columns.size > minimum) ORDER BY "size"
      """

    var rows: [UserFile] = []
    let uncached = try await added(on: db) {
      for _ in 0..<3 {
        rows = try await db.fetch(statement, as: UserFile.self)
      }
    }
    #expect(rows.map(\.size) == [10, 30])
    #expect(uncached.prepares == 3 && uncached.cacheHits == 0)

    let cached = try await added(on: db) {
      try await db.cached {
        for _ in 0..<3 {
          rows = try await db.fetch(statement, as: UserFile.self)
        }
      }
    }
    #expect(rows.map(\.size) == [10, 30])
    #expect(cached.prepares == 1 && cached.cacheHits == 2)

    // The tuple overload follows the same rule.
    let tuples: SQLStatement = #"SELECT "name", "id" FROM "user" ORDER BY "id""#
    var names: [String] = []
    let uncachedTuples = try await added(on: db) {
      for _ in 0..<3 {
        names = try await db.fetch(tuples, as: (String, Int).self).map(\.0)
      }
    }
    #expect(names == ["ada", "grace", "edsger"])
    #expect(uncachedTuples.prepares == 3 && uncachedTuples.cacheHits == 0)
    let cachedTuples = try await added(on: db) {
      try await db.cached {
        for _ in 0..<3 {
          _ = try await db.fetch(tuples, as: (String, Int).self)
        }
      }
    }
    #expect(cachedTuples.prepares == 1 && cachedTuples.cacheHits == 2)
    // A scope that is already open caches the raw statement like any other (`03` §3.7): `write {}` inside
    // `cached {}`.
    let inWrite = try await added(on: db) {
      try await db.cached {
        try await db.write { db in
          _ = try await db.fetch(tuples, as: (String, Int).self)
          _ = try await db.fetch(tuples, as: (String, Int).self)
        }
      }
    }
    #expect(inWrite.prepares == 0 && inWrite.cacheHits == 2)
  }

  /// `10` §11: after one round of `find`, `insert`, `update`, `delete`, a `Query` fetch and a fetch that loads a
  /// relationship, a second identical round adds nothing to `prepares`.
  @Test func secondRoundPreparesNothing() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    // `Group` has no seeded row, so none of its statements is in the cache yet.
    let known = Group.ID(rawValue: 1)

    func round() async throws -> [String] {
      try await db.recordingExecutedSQL {
        _ = try await db.find(Group.self, id: known)
        var group = try await db.insert(Group.Draft(name: "temporary"))
        group.name = "renamed"
        group = try await db.update(group)
        #expect(try await db.delete(group))
        _ = try await db.from(User.self).where { $0.name == "ada" }.fetch()
        _ = try await db.from(UserFile.self).order(\.size).fetch()
      }.1
    }

    var firstRecording: [String] = []
    let first = try await added(on: db) { firstRecording = try await round() }
    // Four CRUD statements, one query, and the three statements of the loading fetch.
    #expect(first.prepares == 8)
    var secondRecording: [String] = []
    let second = try await added(on: db) { secondRecording = try await round() }
    #expect(second.prepares == 0)
    #expect(second.cacheHits == 8)
    // The relationship fetch opens its deferred transaction in both rounds; those statements are not counted.
    #expect(secondRecording == firstRecording)
    #expect(
      SpSupport.transactionStatements(secondRecording) == ["BEGIN DEFERRED TRANSACTION", "COMMIT TRANSACTION"]
    )
    #expect(secondRecording.count == 10)
  }
}
