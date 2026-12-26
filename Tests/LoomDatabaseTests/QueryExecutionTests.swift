import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `03-query-dsl.md` §11 `QueryExecutionTests`: an in-memory database with the migrated running schema and the
/// rows of `QrFixture` (three user files with the sizes 10, 5 and 30).
@DatabaseActor
@Suite struct QueryExecutionTests {
  static let parentSelect = #"SELECT \#(QrSQL.uf) FROM "user_file""#

  // MARK: fetch, fetchOne, fetchCount

  @Test func fetch() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let rows = fixture.rows

    let users = try await db.from(User.self).order(\.id).fetch()
    #expect(users == rows.users)
    #expect(try await db.from(User.self).where { $0.name == "grace" }.fetch() == [rows.users[1]])
    #expect(try await db.from(User.self).where { $0.name == "nobody" }.fetch().isEmpty)

    let large = try await db.from(UserFile.self).where { $0.size > 6 }.order(\.size, .desc).fetch()
    #expect(large.map(\.id) == [rows.userFiles[2].id, rows.userFiles[0].id])
    #expect(large.map(\.size) == [30, 10] && large.map(\.count) == [1, 2])
    #expect(large.map(\.userID) == [rows.users[1].id, rows.users[0].id])

    // A representation column converts in `read`: the entries come back as they were inserted.
    let entries = try await db.from(AuditEntry.self).order(\.id).fetch()
    #expect(entries.map(\.createdAt) == fixture.audit.map(\.createdAt))
    #expect(entries.map(\.createdAt).first == .some(nil))
    let recent = try await db.from(AuditEntry.self)
      .where { $0.createdAt == nil || $0.createdAt > TextDate(QrFixture.cutoff) }
      .order(\.id)
      .fetch()
    #expect(recent.map(\.id) == [fixture.audit[0].id, fixture.audit[2].id])

    // Whole records of a joined query are still `From` records.
    let onFirstFile: [UserFile] = try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .where { $1.path == "/a" }
      .order(\.size)
      .fetch()
    #expect(onFirstFile.map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
  }

  /// The first row; `nil` on an empty result; with `offset(2)` the third row; one row from a query with
  /// `limit(20)`.
  @Test func fetchOne() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let rows = fixture.rows
    let ordered = db.from(User.self).order(\.id)

    #expect(try await ordered.fetchOne() == rows.users[0])
    #expect(try await db.from(User.self).order(\.id, .desc).fetchOne() == rows.users[2])
    #expect(try await db.from(User.self).where { $0.name == "nobody" }.fetchOne() == nil)
    #expect(try await ordered.offset(2).fetchOne() == rows.users[2])
    #expect(try await ordered.offset(3).fetchOne() == nil)
    // The limit of the query is replaced, the offset kept.
    let limited = ordered.limit(20)
    #expect(try await limited.fetchOne() == rows.users[0])
    #expect(try await limited.offset(1).fetchOne() == rows.users[1])
    #expect(try await ordered.limit(0).fetchOne() == rows.users[0])
    // The query value is unchanged: it still returns its twenty rows at most.
    #expect(try await limited.fetch() == rows.users)

    // A projection returns the value, and a NULL value is a row: `.some(nil)`, not `nil`.
    #expect(try await db.from(UserFile.self).select(\.size).order(\.size).fetchOne() == 5)
    let sum: Int?? = try await db.from(UserFile.self).select { $0.size.sum() }.where { $0.size < 0 }.fetchOne()
    #expect(sum == .some(nil))
    let pair = try await db.from(UserFile.self).select(\.size, \.count).order(\.size, .desc).fetchOne()
    #expect(pair?.0 == 30 && pair?.1 == 1)

    // A record gets its relationships loaded, as with `fetch`.
    let largest = try #require(try await db.from(UserFile.self).order(\.size, .desc).fetchOne())
    #expect(largest.id == rows.userFiles[2].id)
    #expect(largest.file == rows.files[0])
    #expect(largest.attributes == [rows.attributes[2]])
    let bare = try #require(try await db.from(UserFile.self).excludingRelationships().order(\.size).fetchOne())
    #expect(bare.size == 5 && bare.file == nil && bare.attributes.isEmpty)
  }

  @Test func fetchCount() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }

    #expect(try await db.from(UserFile.self).fetchCount() == 3)
    #expect(try await db.from(User.self).fetchCount() == 3)
    #expect(try await db.from(Attributes.self).where { $0.key == "color" }.fetchCount() == 2)
    #expect(try await db.from(UserFile.self).where { $0.size > 5 }.fetchCount() == 2)
    #expect(try await db.from(UserFile.self).where { $0.size > 1024 }.fetchCount() == 0)
    #expect(try await db.from(Group.self).fetchCount() == 0)
    #expect(try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.fetchCount() == 3)
    let unmatched = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.where { $1.id == nil }
    #expect(try await unmatched.fetchCount() == 1)
    // A view counts like a table.
    #expect(try await db.from(CustomerEvent.self).fetchCount() == 3)
    // Counting decodes no row and loads nothing: one statement.
    let (count, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).order(\.size).fetchCount()
    }
    #expect(count == 3)
    #expect(recording == [#"SELECT COUNT(*) FROM "user_file""#])
  }

  // MARK: Paging, distinct, groups

  /// Paging with bound `limit` and `offset`.
  @Test func paging() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let sizes = db.from(UserFile.self).select(\.size).order(\.size)

    var pages: [[Int]] = []
    for page in 0..<3 {
      pages.append(try await sizes.limit(2).offset(page * 2).fetch())
    }
    #expect(pages == [[5, 10], [30], []])
    var singles: [Int] = []
    for offset in 0..<4 {
      singles += try await sizes.limit(1).offset(offset).fetch()
    }
    #expect(singles == [5, 10, 30])
    #expect(try await sizes.limit(0).fetch().isEmpty)
    #expect(try await sizes.limit(100).fetch() == [5, 10, 30])
    #expect(try await sizes.offset(1).fetch() == [10, 30])
    #expect(try await sizes.offset(3).fetch().isEmpty)

    // Whole records page the same way, each page with its relationships.
    let records = db.from(UserFile.self).order(\.size, .desc)
    let second = try await records.limit(1).offset(1).fetch()
    #expect(second.map(\.id) == [fixture.rows.userFiles[0].id])
    #expect(second.first?.attributes == Array(fixture.rows.attributes[0...1]))
    #expect(try await records.limit(2).offset(2).fetch().map(\.size) == [5])
    #expect(try await records.limit(2).offset(2).fetchCount() == 1)
  }

  @Test func distinct() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let rows = fixture.rows

    let owners = db.from(UserFile.self).select(\.userID).order(\.userID)
    #expect(try await owners.fetch() == [rows.users[0].id, rows.users[0].id, rows.users[1].id])
    #expect(try await owners.distinct().fetch() == [rows.users[0].id, rows.users[1].id])
    #expect(try await owners.distinct().fetchCount() == 2)

    let keys = db.from(Attributes.self).select(\.key).order(\.key)
    #expect(try await keys.fetch() == ["color", "color", "shape"])
    #expect(try await keys.distinct().fetch() == ["color", "shape"])
    // Distinct over tuples compares the whole tuple.
    let pairs = try await db.from(Attributes.self).select(\.key, \.value).distinct().order(\.value).fetch()
    #expect(pairs.map(\.0) == ["color", "color", "shape"] && pairs.map(\.1) == ["blue", "red", "round"])
    // Whole records are distinct by their key already.
    #expect(try await db.from(UserFile.self).distinct().fetch().count == 3)
  }

  /// `group` and `having` with tuple rows.
  @Test func groupAndHavingTuples() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let rows = fixture.rows
    let perUser = db.from(UserFile.self).select { ($0.userID, $0.size.sum(), $0.count.max(), $0.id.count()) }
      .group { [$0.userID] }
      .order { [$0.userID.asc()] }

    let all: [(User.ID, Int?, Int?, Int)] = try await perUser.fetch()
    #expect(all.count == 2)
    #expect(all[0].0 == rows.users[0].id && all[0].1 == 15 && all[0].2 == 4 && all[0].3 == 2)
    #expect(all[1].0 == rows.users[1].id && all[1].1 == 30 && all[1].2 == 1 && all[1].3 == 1)

    let heavy = try await perUser.having { $0.size.sum() > 20 }.fetch()
    #expect(heavy.count == 1)
    #expect(heavy.first?.0 == rows.users[1].id && heavy.first?.1 == 30)
    #expect(try await perUser.having { $0.size.sum() > 100 }.fetch().isEmpty)
    #expect(try await perUser.having { $0.size.sum() > 10 }.having { $0.id.count() > 1 }.fetch().count == 1)

    // A group over a joined table.
    let perFile = try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .select { ($1.path, $0.size.sum()) }
      .group { [$1.path] }
      .having { userFile, _ in userFile.size.sum() >= 5 }
      .order { [$1.path.asc()] }
      .fetch()
    #expect(perFile.map(\.0) == ["/a", "/b"] && perFile.map(\.1) == [40, 5])

    // An aggregate without `group` is one row, also over no row.
    #expect(try await db.from(UserFile.self).select { $0.size.sum() }.fetch() == [45])
    #expect(try await db.from(UserFile.self).select { $0.size.sum() }.where { $0.size < 0 }.fetch() == [nil])
    // A left-joined group: the user without a file has a NULL sum.
    let sums = try await db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
      .select { ($0.name, $1.size.max()) }
      .group { user, _ in [user.id] }
      .order { user, _ in [user.id.asc()] }
      .fetch()
    #expect(sums.map(\.0) == ["ada", "grace", "edsger"] && sums.map(\.1) == [10, 30, nil])
  }

  // MARK: Relationships (requirement 9, §6.3 rule 19)

  /// Record fetches load relationships, projections do not, and `excludingRelationships()` opts out.
  @Test func relationshipLoading() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let rows = fixture.rows

    let loaded = try await db.from(UserFile.self).order(\.size).fetch()
    #expect(loaded.map(\.file) == [rows.files[1], rows.files[0], rows.files[0]])
    #expect(loaded.map(\.attributes) == [[], Array(rows.attributes[0...1]), [rows.attributes[2]]])

    // A join keeps the rows whole `From` records, so it keeps the loading.
    let joined = try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .where { $1.path == "/b" }
      .fetch()
    #expect(joined.map(\.file) == [rows.files[1]])

    let excluded = try await db.from(UserFile.self).excludingRelationships().order(\.size).fetch()
    #expect(excluded.map(\.size) == [5, 10, 30])
    #expect(excluded.allSatisfy { $0.file == nil && $0.attributes.isEmpty })
    // The opt-out survives later clauses and joins.
    let later = try await db.from(UserFile.self).excludingRelationships().where { $0.size > 6 }
      .join(File.self) { $0.fileID == $1.id }
      .fetch()
    #expect(later.count == 2 && later.allSatisfy { $0.file == nil && $0.attributes.isEmpty })

    // Projections: one statement each, and the records of `selectAll()` are plain rows.
    let (sizes, sizeRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).select(\.size).order(\.size).fetch()
    }
    #expect(sizes == [5, 10, 30])
    #expect(sizeRecording.count == 1)
    let (pairs, pairRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.selectAll().order(\.size).fetch()
    }
    #expect(pairRecording.count == 1)
    #expect(pairs.map(\.1) == [rows.files[1], rows.files[0], rows.files[0]])
    #expect(pairs.allSatisfy { $0.0.file == nil && $0.0.attributes.isEmpty })
    // `excludingRelationships()` has no effect on a projection.
    #expect(try await db.from(UserFile.self).excludingRelationships().select(\.size).order(\.size).fetch() == sizes)
  }

  /// §6.3 rule 19 through the recording: a deferred transaction around a loading fetch outside a transaction,
  /// nothing around it inside one, and a lone SELECT when there is nothing to load.
  @Test func transactionRule() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let loading = [
      Self.parentSelect + #" ORDER BY "user_file"."size" ASC"#, QrSQL.fileLoad(2), QrSQL.attributesLoad(4),
    ]

    // Outside a transaction.
    let (_, outside) = try await db.recordingExecutedSQL { try await db.from(UserFile.self).order(\.size).fetch() }
    #expect(outside.map(normalizedSQL) == ["BEGIN DEFERRED TRANSACTION"] + loading + ["COMMIT TRANSACTION"])
    #expect(!db.isInTransaction)
    let (_, one) = try await db.recordingExecutedSQL { try await db.from(UserFile.self).order(\.size).fetchOne() }
    #expect(
      one.map(normalizedSQL)
        == [
          "BEGIN DEFERRED TRANSACTION", loading[0] + " LIMIT 1", QrSQL.fileLoad(1), QrSQL.attributesLoad(1),
          "COMMIT TRANSACTION",
        ]
    )

    // Inside `write {}`: the recording of the fetch call alone.
    let inWrite = try await db.write { db in
      #expect(db.isInTransaction)
      return try await db.recordingExecutedSQL { try await db.from(UserFile.self).order(\.size).fetch() }.1
    }
    #expect(inWrite.map(normalizedSQL) == loading)
    #expect(!inWrite.contains { $0.hasPrefix("SAVEPOINT ") })
    #expect(!inWrite.contains { $0.hasPrefix("BEGIN") })
    let inRead = try await db.read { db in
      try await db.recordingExecutedSQL { try await db.from(UserFile.self).order(\.size).fetch() }.1
    }
    #expect(inRead.map(normalizedSQL) == loading)
    let inTransaction = try await db.transaction { db in
      try await db.recordingExecutedSQL { try await db.from(UserFile.self).order(\.size).fetchOne() }.1
    }
    #expect(SpSupport.transactionStatements(inTransaction).isEmpty)
    #expect(inTransaction.count == 3)

    // Nothing to load: the SELECT and nothing else.
    let (_, users) = try await db.recordingExecutedSQL { try await db.from(User.self).fetch() }
    #expect(users.map(normalizedSQL) == [#"SELECT \#(QrSQL.user) FROM "user""#])
    let (_, excluded) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).excludingRelationships().fetch()
    }
    #expect(excluded.map(normalizedSQL) == [Self.parentSelect])
    let (_, projected) = try await db.recordingExecutedSQL { try await db.from(UserFile.self).select(\.id).fetch() }
    #expect(projected.map(normalizedSQL) == [#"SELECT "user_file"."id" FROM "user_file""#])
    let (_, firstUser) = try await db.recordingExecutedSQL { try await db.from(User.self).fetchOne() }
    #expect(firstUser.map(normalizedSQL) == [#"SELECT \#(QrSQL.user) FROM "user" LIMIT 1"#])
  }

  // MARK: Requirement 18

  /// `fetchCount()` equals `fetch().count` for every query of the rendering test.
  @Test func fetchCountEqualsFetchCount() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    #expect(try await db.from(UserFile.self).fetchCount() == 3)

    let catalogue = fixture.catalogue
    #expect(catalogue.count == 49)
    for testCase in catalogue {
      let (fetched, counted) = try await QrFixture.counts(testCase.query)
      #expect(fetched == testCase.rows, "fetch: \(testCase.name)")
      #expect(counted == fetched, "fetchCount: \(testCase.name)")
    }

    // The cases the plan names, with their numbers over the three seeded rows.
    let sum = db.from(UserFile.self).select { $0.size.sum() }
    // An aggregate projection without `group`: 1, where the short form would say 3.
    #expect(try await sum.fetchCount() == 1)
    #expect(try await sum.fetch() == [45])
    // The same with a `where` that matches nothing: 1, not 0.
    #expect(try await sum.where { $0.size < 0 }.fetchCount() == 1)
    #expect(try await sum.where { $0.size < 0 }.fetch() == [nil])
    // With a `having` that is false, and with one that is true.
    #expect(try await sum.having { $0.size.sum() > 1000 }.fetchCount() == 0)
    #expect(try await sum.having { $0.size.sum() > 1000 }.fetch().isEmpty)
    #expect(try await sum.having { $0.size.sum() > 10 }.fetchCount() == 1)
    // `group` with `having`.
    let grouped = db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }
    #expect(try await grouped.fetchCount() == 2)
    #expect(try await grouped.having { $0.size.sum() > 20 }.fetchCount() == 1)
    #expect(try await grouped.having { $0.size.sum() > 20 }.fetch().count == 1)
    // `limit(2)`.
    #expect(try await db.from(UserFile.self).limit(2).fetchCount() == 2)
    #expect(try await db.from(UserFile.self).limit(2).fetch().count == 2)
    #expect(try await db.from(UserFile.self).limit(5).fetchCount() == 3)
    #expect(try await db.from(UserFile.self).offset(1).fetchCount() == 2)
    // A self-join `selectAll()` with `distinct()`.
    let pairs = db.from(Attributes.self)
      .join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }
      .selectAll()
      .distinct()
    #expect(try await pairs.fetchCount() == 2)
    let fetchedPairs: [(Attributes, Attributes)] = try await pairs.order { first, _ in [first.id.asc()] }.fetch()
    #expect(fetchedPairs.map(\.0) == Array(fixture.rows.attributes[0...1]))
    #expect(fetchedPairs.map(\.1) == [fixture.rows.attributes[1], fixture.rows.attributes[0]])
  }

  /// §6.2 rule 10, §8: `having` without `group` on whole records is rejected by SQLite, from `fetch` and from
  /// `fetchCount`.
  @Test func havingWithoutGroupThrowsFromBoth() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let message = "HAVING clause on a non-aggregate query"

    // `User` has no relationship: the SELECT runs alone.
    let users = db.from(User.self).having { $0.name == "ada" }
    let fetched = await Support.error { _ = try await users.fetch() }
    #expect((fetched as? LoomError)?.sqlite == .error)
    #expect((fetched as? LoomError)?.message.contains(message) == true)
    let counted = await Support.error { _ = try await users.fetchCount() }
    #expect((counted as? LoomError)?.sqlite == .error)
    #expect((counted as? LoomError)?.message.contains(message) == true)
    let one = await Support.error { _ = try await users.fetchOne() }
    #expect((one as? LoomError)?.message.contains(message) == true)

    // `UserFile` loads relationships: the failed SELECT leaves no transaction open.
    let userFiles = db.from(UserFile.self).having { $0.size > 1 }
    let (loading, recording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await userFiles.fetch() }
    }
    #expect((loading as? LoomError)?.message.contains(message) == true)
    #expect(recording == ["BEGIN DEFERRED TRANSACTION", "ROLLBACK TRANSACTION"])
    #expect(!db.isInTransaction)
    let countedFiles = await Support.error { _ = try await userFiles.fetchCount() }
    #expect((countedFiles as? LoomError)?.message.contains(message) == true)
    // The database is as usable as before.
    #expect(try await db.from(UserFile.self).fetchCount() == 3)

    // §6.2 rule 10, the one difference: the short count leaves the ordering terms out, so a mistake in one of them
    // fails `fetch` and not `fetchCount`.
    let misordered = db.from(User.self).order { [$0.id.count().asc()] }
    let misuse = await Support.error { _ = try await misordered.fetch() }
    #expect((misuse as? LoomError)?.message.contains("misuse of aggregate") == true)
    #expect(try await misordered.fetchCount() == 3)
  }

  // MARK: Unbound queries (§6.7)

  /// Requirement 10 and §6.7 rules 36 and 37.
  @Test func unboundAndReboundQueries() async throws {
    let fixture = try await QrFixture.open()
    let db = fixture.db
    defer { db.close() }
    let other = try await SpSupport.open()
    defer { other.close() }
    _ = try await other.insert(User.Draft(name: "linus"))

    let unbound = User.all().order(\.id)
    #expect(unbound.database == nil)
    #expect(await Support.error { _ = try await unbound.fetch() } as? LoomORMError == .unboundQuery)
    #expect(await Support.error { _ = try await unbound.fetchOne() } as? LoomORMError == .unboundQuery)
    #expect(await Support.error { _ = try await unbound.fetchCount() } as? LoomORMError == .unboundQuery)
    #expect(await Support.error { _ = try await unbound.select(\.name).fetch() } as? LoomORMError == .unboundQuery)
    // `statement()` never needs a database.
    #expect(QrFixture.sql(unbound) == #"SELECT \#(QrSQL.user) FROM "user" ORDER BY "user"."id" ASC"#)

    #expect(try await unbound.fetch(on: db) == fixture.rows.users)
    #expect(try await unbound.fetchOne(on: db) == fixture.rows.users[0])
    #expect(try await unbound.fetchCount(on: db) == 3)
    #expect(try await unbound.fetch(on: other).map(\.name) == ["linus"])
    // `on:` binds for that call only.
    #expect(unbound.database == nil)

    // A bound query executed with `on:` uses the argument.
    let bound = db.from(User.self).order(\.id)
    #expect(bound.database === db)
    #expect(try await bound.fetch(on: other).map(\.name) == ["linus"])
    #expect(try await bound.fetchOne(on: other)?.name == "linus")
    #expect(try await bound.fetchCount(on: other) == 1)
    #expect(try await bound.fetch() == fixture.rows.users)
    // An unbound record fetch loads its relationships on the database it is given.
    let userFiles = try await UserFile.all().order(\.size).fetch(on: db)
    #expect(userFiles.map(\.file) == [fixture.rows.files[1], fixture.rows.files[0], fixture.rows.files[0]])
  }
}
