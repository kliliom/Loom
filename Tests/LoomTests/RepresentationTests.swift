import Foundation
import Loom
@_spi(Testing) import LoomCore
import Testing

/// `RepresentationTests` and `JSONRepresentationTests` (`01-models-and-macros.md` §3.4, §11).
/// Comparisons "in `where`" are checked on the typed column expressions and with raw
/// statements; `Query` is Phase 4.
@DatabaseActor
@Suite struct RepresentationTests {
  private static let uuid = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!

  private func draft(
    token: UUID = RepresentationTests.uuid,
    seenAt: Date = Date(timeIntervalSince1970: 1)
  ) -> Represented.Draft {
    Represented.Draft(
      token: token,
      optionalToken: nil,
      seenAt: seenAt,
      leftAt: nil,
      createdAt: Date(timeIntervalSince1970: 86_400),
      payload: ["k": "v"],
      number: 7,
      ratio: 0.5
    )
  }

  /// The single value of a one-column table `t` holding `literal`, read as `V`.
  private func read<V: Bindable>(_ type: V.Type, literal: String) async throws -> V {
    let db = try Database.openInMemory()
    let values = try await db.query(raw: "SELECT \(literal)") { stmt, index, _ in try V.column(of: stmt, at: &index) }
    return try #require(values.first)
  }

  private func readError<V: Bindable>(_ type: V.Type, literal: String) async -> LoomError? {
    await TestDatabase.error { _ = try await read(type, literal: literal) } as? LoomError
  }

  @Test func roundTripsThroughAColumn() async throws {
    let db = try await TestDatabase.open([Represented.self])
    var draft = draft()
    draft.optionalToken = UUID()
    draft.leftAt = Date(timeIntervalSince1970: 2.5)
    let row = try await TestDatabase.insert(draft, on: db)
    #expect(row.token == Self.uuid)
    #expect(row.optionalToken == draft.optionalToken)
    #expect(row.seenAt == Date(timeIntervalSince1970: 1))
    #expect(row.leftAt == Date(timeIntervalSince1970: 2.5))
    #expect(row.createdAt == Date(timeIntervalSince1970: 86_400))
    #expect(row.payload == ["k": "v"])
    #expect(row.number == 7)
    #expect(row.ratio == 0.5)
    #expect(try await TestDatabase.find(Represented.self, id: row.id, on: db) == row)
    let types = try await TestDatabase.strings(
      #"SELECT typeof("token") || ',' || typeof("optional_token") || ',' || typeof("seen_at") || ',' || typeof("left_at") || ',' || typeof("created_at") || ',' || typeof("payload") || ',' || typeof("number") FROM "represented""#,
      on: db
    )
    #expect(types == ["text,text,integer,integer,text,text,text"])

    // The update binder and a patch write the stored forms too.
    var changed = row
    changed.optionalToken = nil
    changed.leftAt = nil
    changed.seenAt = Date(timeIntervalSince1970: 3)
    #expect(try await TestDatabase.update(changed, on: db) == changed)
    var patch = Represented.Patch()
    patch.token = .set(Self.uuid)
    patch.leftAt = .set(nil)
    #expect(patch.assignments.map(\.column) == [#""token""#, #""left_at""#])
  }

  // MARK: TextDate

  @Test func textDateStoresTextAndComparesAsText() async throws {
    let db = try await TestDatabase.open([Represented.self])
    try await TestDatabase.insert(draft(), on: db)
    #expect(
      try await TestDatabase.strings(#"SELECT "created_at" FROM "represented""#, on: db) == ["1970-01-02 00:00:00.000"]
    )
    #expect(TextDate(Date(timeIntervalSince1970: 0)).value == Date(timeIntervalSince1970: 0))
    let predicate = Represented.columns.createdAt >= TextDate(Date(timeIntervalSince1970: 0))
    let statement: SQLStatement = "SELECT COUNT(*) FROM \"represented\" WHERE \(predicate)"
    #expect(statement.sql.contains(#""represented"."created_at" >= ?"#))
    #expect(try await db.query(statement) { stmt, index, _ in try Int.column(of: stmt, at: &index) } == [1])
  }

  // MARK: UUIDText

  @Test func uuidTextStoresUpperCaseText() async throws {
    let db = try await TestDatabase.open([Represented.self])
    try await TestDatabase.insert(draft(), on: db)
    #expect(
      try await TestDatabase.strings(#"SELECT typeof("token") || ':' || "token" FROM "represented""#, on: db)
        == ["text:00112233-4455-6677-8899-AABBCCDDEEFF"]
    )
    #expect(try UUIDText(Self.uuid).asSQLLiteral() == "'00112233-4455-6677-8899-AABBCCDDEEFF'")
    #expect(UUIDText.defaultSQLStorageType == "TEXT")
  }

  @Test func uuidTextLowerCaseReadsButIsNotMatched() async throws {
    let db = try await TestDatabase.open([Represented.self])
    let row = try await TestDatabase.insert(draft(), on: db)
    try await db.exec(raw: #"UPDATE "represented" SET "token" = lower("token")"#)
    #expect(try await TestDatabase.find(Represented.self, id: row.id, on: db)?.token == Self.uuid)

    let predicate = Represented.columns.token == UUIDText(Self.uuid)
    let statement: SQLStatement = "SELECT COUNT(*) FROM \"represented\" WHERE \(predicate)"
    #expect(statement.sql.contains(#""represented"."token" = ?"#))
    #expect(try await db.query(statement) { stmt, index, _ in try Int.column(of: stmt, at: &index) } == [0])
    try await db.exec(raw: #"UPDATE "represented" SET "token" = upper("token")"#)
    #expect(try await db.query(statement) { stmt, index, _ in try Int.column(of: stmt, at: &index) } == [1])
  }

  @Test func uuidTextRejectsTextThatIsNotAUUID() async throws {
    let bad = [
      "'not-a-uuid'", "'00112233445566778899AABBCCDDEEFF'", "'{00112233-4455-6677-8899-AABBCCDDEEFF}'",
      "'00112233-4455-6677-8899-AABBCCDDEEFF-X'",
    ]
    for literal in bad {
      let error = await readError(UUIDText.self, literal: literal)
      #expect(error?.core == .typeMappingFailed, "\(literal)")
      #expect(error?.message == "Column at index 0 holds text that is not a UUID string, cannot return UUIDText.")
    }
    #expect(await readError(UUIDText.self, literal: "X'00112233445566778899AABBCCDDEEFF'")?.core == .typeMappingFailed)
    #expect(await readError(UUIDText.self, literal: "42")?.core == .typeMappingFailed)
    #expect(await readError(UUIDText.self, literal: "NULL")?.core == .nullValue)
    #expect(try await read(UUIDText?.self, literal: "NULL") == nil)
    #expect(try await read(UUIDText.self, literal: "'00112233-4455-6677-8899-aabbccddeeff'").value == Self.uuid)
  }

  // MARK: EpochMilliseconds

  @Test func epochMillisecondsRounds() {
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: 1.2344)).milliseconds == 1234)
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: 1.2346)).milliseconds == 1235)
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: -0.0006)).milliseconds == -1)
  }

  @Test func epochMillisecondsSaturates() {
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: 1e300)).milliseconds == .max)
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: .infinity)).milliseconds == .max)
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: .nan)).milliseconds == .max)
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: -1e300)).milliseconds == .min)
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: -.infinity)).milliseconds == .min)
    // A not-a-number product is not negative, whatever its sign bit (`01` §3.4).
    #expect(EpochMilliseconds(Date(timeIntervalSince1970: -.nan)).milliseconds == .max)
    #expect(EpochMilliseconds(Date.distantPast).milliseconds == -62_135_769_600_000)
    #expect(EpochMilliseconds(Date.distantFuture).milliseconds == 64_092_211_200_000)
  }

  @Test func epochMillisecondsConvertsToDateAndBack() {
    var generator = SystemRandomNumberGenerator()
    // The range in which a `Double` of seconds still resolves one millisecond.
    let limit: Int64 = 1 << 50
    for _ in 0..<5000 {
      let value = Int64.random(in: -limit...limit, using: &generator)
      #expect(EpochMilliseconds(EpochMilliseconds(milliseconds: value).value).milliseconds == value)
    }
    for value in Int64(1_700_000_000_000)..<Int64(1_700_000_005_000) {
      #expect(EpochMilliseconds(EpochMilliseconds(milliseconds: value).value).milliseconds == value)
    }
    for value in Int64(-2500)..<Int64(2500) {
      #expect(EpochMilliseconds(EpochMilliseconds(milliseconds: value).value).milliseconds == value)
    }
  }

  @Test func epochMillisecondsOfTheSameMillisecondAreEqual() {
    let first = EpochMilliseconds(Date(timeIntervalSince1970: 10.0001))
    let second = EpochMilliseconds(Date(timeIntervalSince1970: 10.0004))
    #expect(first == second)
    #expect(first.hashValue == second.hashValue)
    #expect(Set([first, second]).count == 1)
    #expect(EpochMilliseconds(milliseconds: 1) < EpochMilliseconds(milliseconds: 2))
    #expect(try! EpochMilliseconds(milliseconds: -5).asSQLLiteral() == "-5")
    #expect(EpochMilliseconds.defaultSQLStorageType == "INTEGER")
  }

  @Test func epochMillisecondsReadsIntegersOnly() async throws {
    #expect(try await read(EpochMilliseconds.self, literal: "1500").value == Date(timeIntervalSince1970: 1.5))
    #expect(await readError(EpochMilliseconds.self, literal: "1.5")?.core == .typeMappingFailed)
    #expect(await readError(EpochMilliseconds.self, literal: "'1500'")?.core == .typeMappingFailed)
    #expect(await readError(EpochMilliseconds.self, literal: "NULL")?.core == .nullValue)
    #expect(try await read(EpochMilliseconds?.self, literal: "NULL") == nil)
  }

  @Test func epochMillisecondsComparesIntegersAndReturnsTheRoundedDate() async throws {
    let db = try await TestDatabase.open([Represented.self])
    let row = try await TestDatabase.insert(draft(seenAt: Date(timeIntervalSince1970: 1.2346)), on: db)
    #expect(row.seenAt == Date(timeIntervalSince1970: 1.235))
    #expect(try await TestDatabase.scalar(Int.self, #"SELECT "seen_at" FROM "represented""#, on: db) == 1235)

    let cutoff = Date(timeIntervalSince1970: 1.2)
    let predicate = Represented.columns.seenAt > EpochMilliseconds(cutoff)
    let statement: SQLStatement = "SELECT COUNT(*) FROM \"represented\" WHERE \(predicate)"
    #expect(statement.sql.contains(#""represented"."seen_at" > ?"#))
    #expect(try await db.query(statement) { stmt, index, _ in try Int.column(of: stmt, at: &index) } == [1])
    let later: SQLStatement =
      "SELECT COUNT(*) FROM \"represented\" WHERE \(Represented.columns.seenAt > EpochMilliseconds(milliseconds: 1235))"
    #expect(try await db.query(later) { stmt, index, _ in try Int.column(of: stmt, at: &index) } == [0])
  }
}

@DatabaseActor
@Suite struct JSONRepresentationTests {
  @Test func storesTheBareValue() async throws {
    let db = try await TestDatabase.open([Represented.self])
    try await TestDatabase.insert(
      Represented.Draft(
        token: UUID(),
        optionalToken: nil,
        seenAt: Date(),
        leftAt: nil,
        createdAt: Date(),
        payload: ["k": "v"],
        number: 7,
        ratio: 1.5
      ),
      on: db
    )
    #expect(try await TestDatabase.strings(#"SELECT "payload" FROM "represented""#, on: db) == [#"{"k":"v"}"#])
    #expect(try await TestDatabase.strings(#"SELECT "number" FROM "represented""#, on: db) == ["7"])
    #expect(try JSON(["k": "v"]).asSQLLiteral() == #"'{"k":"v"}'"#)
    #expect(try JSON(7).asSQLLiteral() == "'7'")
    #expect(JSON<Int>.defaultSQLStorageType == "TEXT")
    #expect(String(decoding: try JSONEncoder().encode(JSON(["k": "v"])), as: UTF8.self) == #"{"k":"v"}"#)
    #expect(try JSONDecoder().decode(JSON<Int>.self, from: Data("7".utf8)).value == 7)
  }

  @Test func equatableAndHashableFollowTheValue() {
    #expect(JSON(1) == JSON(1))
    #expect(JSON(1) != JSON(2))
    #expect(Set([JSON("a"), JSON("a"), JSON("b")]).count == 2)
  }

  @Test func textThatIsNotJSONThrowsDecodingErrorUnwrapped() async throws {
    let db = try await TestDatabase.open([Represented.self, AuditEntry.self])
    let entry = try await TestDatabase.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "a"), on: db)
    try await db.exec(raw: #"UPDATE "audit_log" SET "payload" = 'not json'"#)
    let error = await TestDatabase.error { _ = try await TestDatabase.find(AuditEntry.self, id: entry.id, on: db) }
    #expect(error is DecodingError)
  }

  @Test func nanThrowsEncodingErrorBeforeAnyStatementRuns() async throws {
    let db = try await TestDatabase.open([Represented.self])
    let draft = Represented.Draft(
      token: UUID(),
      optionalToken: nil,
      seenAt: Date(),
      leftAt: nil,
      createdAt: Date(),
      payload: [:],
      number: 1,
      ratio: .nan
    )
    let (error, recording) = await db.recordingExecutedSQL {
      await TestDatabase.error { try await TestDatabase.insert(draft, on: db) }
    }
    #expect(error is EncodingError)
    #expect(recording.isEmpty)
    #expect(try await TestDatabase.scalar(Int.self, #"SELECT COUNT(*) FROM "represented""#, on: db) == 0)
  }
}
