import Foundation
import Loom
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

/// The `Query` halves of the cases of `01-models-and-macros.md` §11 and `02-identifiers.md` §11 that
/// `13-roadmap.md` §2 puts in Phase 4. The by-key halves are in `IdentifierWriteTests`, `ModelWriteTests` and
/// `DatabaseWriteTests`, and the Phase 1 halves, on bare column expressions, in `Tests/LoomTests`.
@DatabaseActor
@Suite struct ModelQueryTests {
  private func represented(seenAt: Date, token: UUID = UUID(), leftAt: Date? = nil) -> Represented.Draft {
    Represented.Draft(
      token: token,
      optionalToken: nil,
      seenAt: seenAt,
      leftAt: leftAt,
      createdAt: Date(timeIntervalSince1970: 86_400),
      payload: ["k": "v"],
      number: 7,
      ratio: 0.5
    )
  }

  // MARK: `02` §11 EntityIDTests

  /// `typedComparisonTypeChecks`: `where { $0.userID == user.id }` renders `"user_file"."user_id" = ?` and binds
  /// `Int`.
  @Test func typedComparisonTypeChecks() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let user = rows.users[0]

    let query = db.from(UserFile.self).where { $0.userID == user.id }
    let statement = query.statement()
    #expect(
      normalizedSQL(statement.sql) == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE ("user_file"."user_id" = ?)"#
    )
    // One binder, and what it binds is an integer: the raw value of the id.
    #expect(statement.binders.count == 1)
    let bound = try await db.query(SQLStatement(sql: "SELECT typeof(?), ?", binders: statement.binders * 2)) {
      stmt,
      index,
      _ in
      (try String.column(of: stmt, at: &index), try Int.column(of: stmt, at: &index))
    }
    #expect(bound.map(\.0) == ["integer"])
    #expect(bound.map(\.1) == [user.id.rawValue])

    let files = try await query.order(\.size).fetch()
    #expect(files.map(\.id) == [rows.userFiles[1].id, rows.userFiles[0].id])
    #expect(try await query.fetchCount() == 2)
    #expect(try await db.from(UserFile.self).where { $0.userID == rows.users[2].id }.fetch().isEmpty)
    // A UUID-backed id binds a blob.
    let onFile = db.from(UserFile.self).where { $0.fileID == rows.files[1].id }
    let blob = try await db.query(SQLStatement(sql: "SELECT typeof(?)", binders: onFile.statement().binders)) {
      stmt,
      index,
      _ in
      try String.column(of: stmt, at: &index)
    }
    #expect(blob == ["blob"])
    #expect(try await onFile.fetch().map(\.id) == [rows.userFiles[1].id])
    // `$0.userID == file.id` does not compile: the ids are different types (`CompileFailTests`).
  }

  // MARK: `02` §11 FindByIDsTests

  /// `sharesStatementWithRelationshipBatch` (`02` §6.7 rule 6): `find(File.self, ids:)` with two ids, then a
  /// `UserFile` fetch whose rows reference two files. The recording holds the same `SELECT … FROM "file" WHERE
  /// "file"."id" IN (?, ?)` text twice and `statementStatistics` shows one prepare for it.
  @Test func sharesStatementWithRelationshipBatch() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let user = rows.users[0]
    let text = #"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN (?, ?)"#

    let before = db.statementStatistics.prepares
    let (files, first) = try await db.recordingExecutedSQL {
      try await db.find(File.self, ids: [rows.files[0].id, rows.files[1].id])
    }
    #expect(files == rows.files)
    #expect(first == [text])
    #expect(db.statementStatistics.prepares - before == 1)

    // ada's two user files reference the two files.
    let (userFiles, second) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.userID == user.id }.order(\.size).fetch()
    }
    #expect(userFiles.map(\.file) == [rows.files[1], rows.files[0]])
    #expect((first + second).filter { $0 == text }.count == 2)
    // The deferred transaction, the query's SELECT, the `file` batch and the `attributes` batch.
    #expect(second.count == 5)
    #expect(second.first == "BEGIN DEFERRED TRANSACTION")
    #expect(second.last == "COMMIT TRANSACTION")
    #expect(
      normalizedSQL(second[1])
        == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE ("user_file"."user_id" = ?) "#
        + #"ORDER BY "user_file"."size" ASC"#
    )
    // The query's SELECT and the `attributes` batch are new; the `file` text is not prepared again.
    #expect(db.statementStatistics.prepares - before == 3)
  }

  // MARK: `01` §11 RepresentationTests, "comparisons in `where`"

  /// `TextDate` stores text and compares as text.
  @Test func textDateComparesInWhere() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let row = try await db.insert(represented(seenAt: Date(timeIntervalSince1970: 1)))
    let column = #""represented"."created_at""#

    let since = db.from(Represented.self).where { $0.createdAt >= TextDate(Date(timeIntervalSince1970: 0)) }
    #expect(normalizedSQL(since.statement().sql).hasSuffix(#" FROM "represented" WHERE (\#(column) >= ?)"#))
    #expect(try await since.fetch() == [row])
    #expect(try await since.fetchCount() == 1)
    let later = db.from(Represented.self).where { $0.createdAt > TextDate(Date(timeIntervalSince1970: 86_400)) }
    #expect(try await later.fetch().isEmpty)
    let equal = db.from(Represented.self).where { $0.createdAt == TextDate(Date(timeIntervalSince1970: 86_400)) }
    #expect(try await equal.fetchOne() == row)
    // What is bound is the text SQLite's own functions produce.
    let bound = try await db.query(
      SQLStatement(sql: "SELECT typeof(?) || ':' || ?", binders: equal.statement().binders * 2)
    ) {
      stmt,
      index,
      _ in
      try String.column(of: stmt, at: &index)
    }
    #expect(bound == ["text:1970-01-02 00:00:00.000"])
  }

  /// `UUIDText`: a row whose text was written in lower case by raw SQL reads as the same `UUID` and is not
  /// matched by `$0.token == UUIDText(id)`.
  @Test func uuidTextLowerCaseReadsButIsNotMatchedInWhere() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let token = try #require(UUID(uuidString: "0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9"))
    let row = try await db.insert(represented(seenAt: Date(timeIntervalSince1970: 1), token: token))

    let matching = db.from(Represented.self).where { $0.token == UUIDText(token) }
    #expect(normalizedSQL(matching.statement().sql).hasSuffix(#" WHERE ("represented"."token" = ?)"#))
    #expect(try await matching.fetch() == [row])

    try await db.exec(raw: #"UPDATE "represented" SET "token" = lower("token")"#)
    #expect(try await db.from(Represented.self).fetch().map(\.token) == [token])
    #expect(try await db.from(Represented.self).select(\.token).fetch() == [UUIDText(token)])
    #expect(try await matching.fetch().isEmpty)
    #expect(try await matching.fetchCount() == 0)

    try await db.exec(raw: #"UPDATE "represented" SET "token" = upper("token")"#)
    #expect(try await matching.fetchCount() == 1)
    // The optional column: NULL is found with `== nil`, not with a value.
    let withoutOptional = db.from(Represented.self).where { $0.optionalToken == nil }
    #expect(try await withoutOptional.fetchCount() == 1)
    #expect(try await db.from(Represented.self).where { $0.optionalToken == UUIDText(token) }.fetchCount() == 0)
  }

  /// `EpochMilliseconds`: `$0.seenAt > EpochMilliseconds(cutoff)` compares integers; a row inserted with a date
  /// that has a sub-millisecond part is returned with the rounded date.
  @Test func epochMillisecondsComparesIntegersInWhere() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let inserted = try await db.insert(
      represented(seenAt: Date(timeIntervalSince1970: 1.2346), leftAt: Date(timeIntervalSince1970: 3))
    )
    #expect(inserted.seenAt == Date(timeIntervalSince1970: 1.235))
    let fetched = try await db.from(Represented.self).fetch()
    #expect(fetched == [inserted])
    #expect(fetched.first?.seenAt == Date(timeIntervalSince1970: 1.235))

    let cutoff = Date(timeIntervalSince1970: 1.2)
    let after = db.from(Represented.self).where { $0.seenAt > EpochMilliseconds(cutoff) }
    #expect(normalizedSQL(after.statement().sql).hasSuffix(#" WHERE ("represented"."seen_at" > ?)"#))
    #expect(try await after.fetchCount() == 1)
    let bound = try await db.query(
      SQLStatement(sql: "SELECT typeof(?) || ':' || ?", binders: after.statement().binders * 2)
    ) {
      stmt,
      index,
      _ in
      try String.column(of: stmt, at: &index)
    }
    #expect(bound == ["integer:1200"])
    // 1235 is not greater than 1235; as text or as a real number of seconds it would compare differently.
    let same = EpochMilliseconds(milliseconds: 1235)
    #expect(try await db.from(Represented.self).where { $0.seenAt > same }.fetchCount() == 0)
    #expect(try await db.from(Represented.self).where { $0.seenAt >= same }.fetchCount() == 1)
    #expect(try await db.from(Represented.self).where { $0.seenAt == same }.fetch() == [inserted])
    // 1234 < 1235 as integers and "1234" > "12340" as text would not be asked here: 900 < 1235 but "900" > "1235".
    #expect(
      try await db.from(Represented.self).where { $0.seenAt > EpochMilliseconds(milliseconds: 900) }.fetchCount() == 1
    )
    // The optional column, against a value and in a projection.
    let left = db.from(Represented.self).where { $0.leftAt < EpochMilliseconds(Date(timeIntervalSince1970: 4)) }
    #expect(try await left.select(\.leftAt).fetch() == [EpochMilliseconds(milliseconds: 3000)])
    #expect(try await db.from(Represented.self).where { $0.leftAt == nil }.fetchCount() == 0)
  }

  // MARK: `01` §11 JSONRepresentationTests

  /// A row whose JSON text was overwritten with `not json` by raw SQL makes `fetch` throw `DecodingError`,
  /// unwrapped.
  @Test func overwrittenJSONMakesFetchThrowDecodingErrorUnwrapped() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let entry = try await db.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "a"))
    #expect(try await db.from(AuditEntry.self).fetch().map(\.payload) == [["k": "v"]])
    #expect(try await db.from(AuditEntry.self).select(\.payload).fetch().map(\.value) == [["k": "v"]])

    try await db.exec(raw: #"UPDATE "audit_log" SET "payload" = 'not json'"#)
    let fetched = await Support.error { _ = try await db.from(AuditEntry.self).fetch() }
    #expect(fetched is DecodingError)
    let one = await Support.error { _ = try await db.from(AuditEntry.self).where { $0.id == entry.id }.fetchOne() }
    #expect(one is DecodingError)
    // A projection of the column decodes the representation and fails the same way; one in a tuple too.
    let projected = await Support.error { _ = try await db.from(AuditEntry.self).select(\.payload).fetch() }
    #expect(projected is DecodingError)
    let tuple = await Support.error { _ = try await db.from(AuditEntry.self).select(\.actor, \.payload).fetch() }
    #expect(tuple is DecodingError)
    // What decodes no JSON does not fail.
    #expect(try await db.from(AuditEntry.self).fetchCount() == 1)
    #expect(try await db.from(AuditEntry.self).select(\.actor).fetch() == ["a"])
  }

  // MARK: `01` §11 InitialValueTests

  /// A row inserted from an instance with `isSelected == true` is fetched with `false`.
  @Test func transientsTakeTheirDefaultAfterAFetch() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let selected = InitialValues(id: 5, count: 2, tags: ["t"], note: "n", kind: "a", isSelected: true, cache: 9)
    _ = try await db.insert(selected)
    _ = try await db.insert(InitialValues.Draft(note: nil, kind: "b"))

    let fetched = try await db.from(InitialValues.self).order(\.id).fetch()
    #expect(fetched.count == 2)
    #expect(fetched.first == InitialValues(id: 5, count: 2, tags: ["t"], note: "n", kind: "a"))
    #expect(fetched.first?.isSelected == false)
    #expect(fetched.first?.cache == nil)
    #expect(fetched.first != selected)
    let one = try await db.from(InitialValues.self).where { $0.kind == "b" }.fetchOne()
    #expect(one?.count == 0)
    #expect(one?.tags == [])
    #expect(one?.note == nil)
    #expect(one?.isSelected == false)
  }

  // MARK: `10` §11 StatementCacheTests, the `Query` fetch of the round (`DatabaseWriteTests`)

  /// A second identical round of fetches, one of them loading relationships, adds nothing to `prepares`; the
  /// transaction statements around the relationship-loading fetch are not statements of the cache.
  @Test func aSecondIdenticalRoundOfFetchesAddsNothingToPrepares() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let round = { (minimum: Int, user: User) in
      let files = try await db.from(UserFile.self).where { $0.size > minimum }.order(\.size).fetch()
      let one = try await db.from(UserFile.self).where { $0.userID == user.id }.order(\.size).fetchOne()
      let count = try await db.from(UserFile.self).where { $0.size > minimum }.fetchCount()
      let names = try await db.from(User.self).select(\.name).where { $0.id == user.id }.fetch()
      return (files.count, one?.file, count, names)
    }

    let start = db.statementStatistics
    let first = try await round(0, rows.users[0])
    #expect(first.0 == 3 && first.1 == rows.files[1] && first.2 == 3 && first.3 == ["ada"])
    let afterFirst = db.statementStatistics
    #expect(afterFirst.prepares > start.prepares)

    // The same shapes with other values. Both rounds load the relationships of three rows and of one row, so the
    // `IN` lists of the relationship batches have the same sizes.
    let (second, recording) = try await db.recordingExecutedSQL { try await round(1, rows.users[1]) }
    #expect(second.0 == 3 && second.1 == rows.files[0] && second.2 == 3 && second.3 == ["grace"])
    let afterSecond = db.statementStatistics
    #expect(afterSecond.prepares == afterFirst.prepares)
    let transactionStatements = SpSupport.transactionStatements(recording)
    #expect(transactionStatements.filter { $0 == "BEGIN DEFERRED TRANSACTION" }.count == 2)
    #expect(afterSecond.cacheHits - afterFirst.cacheHits == recording.count - transactionStatements.count)
  }
}

extension Array {
  /// The array repeated `count` times: the binders of a one-parameter statement, for a probe with `count` parameters.
  fileprivate static func * (lhs: [Element], count: Int) -> [Element] {
    (0..<count).flatMap { _ in lhs }
  }
}
