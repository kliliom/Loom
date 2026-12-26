import Foundation
import Loom
import LoomCore
import LoomTesting
import Testing

/// `ProjectionTests` of `03-query-dsl.md` §11 (§3.3, §6.3 rules 16 to 18, §6.10 rule 46). Every result is assigned
/// to a constant with a written type, so a wrong row type fails the build. The suite uses nothing internal and no
/// `#if DEBUG`, so it runs unchanged in a release build (`.bin/release-tests ProjectionTests`).
@DatabaseActor
@Suite struct ProjectionTests {
  // MARK: A single selection is the element, not a tuple

  /// §3.3: `select(\.size)` is `Query<UserFile, Int>`; `fetch` returns `[Int]` and `fetchOne` `Int?`.
  @Test func singleKeyPathYieldsTheElement() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query<UserFile, Int> = db.from(UserFile.self).select(\.size)
    #expect(normalizedSQL(query.statement().sql) == #"SELECT "user_file"."size" FROM "user_file""#)
    let sizes: [Int] = try await query.order(\.size).fetch()
    #expect(sizes == [5, 10, 30])
    let largest: Int? = try await query.order(\.size, .desc).fetchOne()
    #expect(largest == 30)

    // A typed id and a text column: each the column's own value type.
    let users: [User.ID] = try await db.from(UserFile.self).select(\.userID).order(\.size).fetch()
    #expect(users == [rows.users[0].id, rows.users[0].id, rows.users[1].id])
    let names: Query<User, String> = db.from(User.self).select(\.name)
    let fetchedNames: [String] = try await names.order(\.id).fetch()
    #expect(fetchedNames == ["ada", "grace", "edsger"])

    // An optional column is the optional value, once: `String?`, not `String??`.
    _ = try await PqSupport.insertItems(on: db)
    let nicks: [String?] = try await db.from(PqItem.self).select(\.nick).order(\.id).fetch()
    #expect(nicks == ["x", nil, "z", nil, "x"])
    let firstNick: String?? = try await db.from(PqItem.self).select(\.nick).order(\.id).offset(1).fetchOne()
    #expect(firstNick == .some(nil))

    // After a join the row is still the element, and the key path selects a column of `From`.
    let joined: Query2<UserFile, File, Int> = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .select(\.size)
    let joinedSizes: [Int] = try await joined.order(\.size).fetch()
    #expect(joinedSizes == [5, 10, 30])
  }

  /// §3.3: `select { e }` is `Query<From, E.ExpressionValue>`.
  @Test func singleExpressionYieldsTheElement() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query<UserFile, Int> = db.from(UserFile.self).select { $0.size * $0.count }
    #expect(
      normalizedSQL(query.statement().sql) == #"SELECT ("user_file"."size" * "user_file"."count") FROM "user_file""#
    )
    let totals: [Int] = try await query.order(\.size).fetch()
    #expect(totals == [20, 20, 30])

    // A plain column through the closure form.
    let paths: [String] = try await db.from(File.self).select { $0.path }.order(\.path).fetch()
    #expect(paths == ["/a", "/b"])

    // A column of a joined table, and of a left-joined one: lifted to optional (§6.3 rule 17).
    let joined: Query2<UserFile, File, String> = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .select { $1.path }
    let joinedPaths: [String] = try await joined.order(\.size).fetch()
    #expect(joinedPaths == ["/b", "/a", "/a"])
    let lifted: Query2<User, UserFile?, Int?> = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }
      .select { $1.size }
    let liftedSizes: [Int?] = try await lifted.order { [$0.id.asc(), $1.size.asc()] }.fetch()
    #expect(liftedSizes == [5, 10, 30, nil])
    #expect(rows.users.count == 3)
  }

  // MARK: Tuples of mixed `Bindable` values

  /// §3.3, §6.3 rule 16: two or more key paths make the row the tuple of the column value types, decoded in order.
  @Test func mixedBindableTupleDecoding() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    _ = try await PqSupport.insertItems(on: db)

    let pairQuery: Query<UserFile, (Int, Int)> = db.from(UserFile.self).select(\.size, \.count)
    #expect(
      normalizedSQL(pairQuery.statement().sql) == #"SELECT "user_file"."size", "user_file"."count" FROM "user_file""#
    )
    let pairs: [(Int, Int)] = try await pairQuery.order(\.size).fetch()
    #expect(pairs.count == 3)
    #expect(pairs[0] == (5, 4))
    #expect(pairs[1] == (10, 2))
    #expect(pairs[2] == (30, 1))

    // A UUID id, an integer id, a UUID id and an integer.
    let keys: [(UserFile.ID, User.ID, File.ID, Int)] = try await db.from(UserFile.self)
      .select(\.id, \.userID, \.fileID, \.size)
      .order(\.size)
      .fetch()
    #expect(keys.count == 3)
    #expect(keys[0] == (rows.userFiles[1].id, rows.users[0].id, rows.files[1].id, 5))
    #expect(keys[2] == (rows.userFiles[2].id, rows.users[1].id, rows.files[0].id, 30))

    // Text, optional text, integer, optional integer and an application enum, in declaration order and not.
    let itemQuery: Query<PqItem, (PqKind, String, String?, Int?, Int, PqItem.ID)> = db.from(PqItem.self)
      .select(\.kind, \.name, \.nick, \.score, \.size, \.id)
    #expect(
      normalizedSQL(itemQuery.statement().sql)
        == #"SELECT "pq_item"."kind", "pq_item"."name", "pq_item"."nick", "pq_item"."score", "pq_item"."size", "#
        + #""pq_item"."id" FROM "pq_item""#
    )
    let items: [(PqKind, String, String?, Int?, Int, PqItem.ID)] = try await itemQuery.order(\.id).fetch()
    #expect(items.count == 5)
    #expect(items[0] == (.active, "a", "x", 5, 5, 1))
    #expect(items[1] == (.archived, "b", nil, nil, 10, 2))
    #expect(items[3] == (.archived, "d", nil, 10, 20, 4))
    let one: (PqKind, String, String?, Int?, Int, PqItem.ID)? = try await itemQuery.order(\.id, .desc).fetchOne()
    #expect(try #require(one) == (.active, "e", "x", 10, 10, 5))

    // After a join the key paths still select columns of `From`.
    let joined: [(Int, Int)] = try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .where { $1.path == "/a" }
      .select(\.size, \.count)
      .order(\.size)
      .fetch()
    #expect(joined.count == 2)
    #expect(joined[0] == (10, 2))
    #expect(joined[1] == (30, 1))
  }

  // MARK: Aggregates

  /// §6.3 rule 17: an aggregate has an optional value type and decodes NULL as `nil`; without `GROUP BY` it is one
  /// row, also when no row matches.
  @Test func aggregateOptionalResults() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let sumQuery: Query<UserFile, Int?> = db.from(UserFile.self).select { $0.size.sum() }
    #expect(normalizedSQL(sumQuery.statement().sql) == #"SELECT SUM("user_file"."size") FROM "user_file""#)
    let sums: [Int?] = try await sumQuery.fetch()
    #expect(sums == [45])
    let sum: Int?? = try await sumQuery.fetchOne()
    #expect(sum == .some(45))

    // No row matches: one row whose value is NULL, which is `[nil]` and not `[]`.
    let noSums: [Int?] = try await sumQuery.where { $0.size > 1000 }.fetch()
    #expect(noSums == [nil])
    let noSum: Int?? = try await sumQuery.where { $0.size > 1000 }.fetchOne()
    #expect(noSum != nil)
    #expect(noSum == .some(nil))

    let largest: [Int?] = try await db.from(UserFile.self).select { $0.size.max() }.fetch()
    #expect(largest == [30])
    let smallestOfNone: [Int?] = try await db.from(UserFile.self).select { $0.size.min() }
      .where { $0.size > 1000 }
      .fetch()
    #expect(smallestOfNone == [nil])
    let average: [Double?] = try await db.from(UserFile.self).select { $0.size.avg() }.fetch()
    #expect(average == [15])
    // `COUNT` is never NULL: its value type is not optional.
    let counted: [Int] = try await db.from(UserFile.self).select { $0.id.count() }.where { $0.size > 1000 }.fetch()
    #expect(counted == [0])

    // In a tuple, next to a non-optional value.
    let both: [(Int, Int?, Int?, Double?)] = try await db.from(UserFile.self)
      .select { ($0.id.count(), $0.size.sum(), $0.count.max(), $0.size.avg()) }
      .fetch()
    #expect(both.count == 1)
    #expect(both[0] == (3, 45, 4, 15))
    let none: [(Int, Int?, Int?, Double?)] = try await db.from(UserFile.self)
      .select { ($0.id.count(), $0.size.sum(), $0.count.max(), $0.size.avg()) }
      .where { $0.size > 1000 }
      .fetch()
    #expect(none.count == 1)
    #expect(none[0] == (0, nil, nil, nil))
  }

  // MARK: Representations

  /// §6.3 rule 18: a projection yields the column's value type, which for a property with a representation is the
  /// representation; `.value` converts it.
  @Test func representationColumnProjectsAsItsRepresentationType() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let day = Date(timeIntervalSince1970: 86_400)
    let first = try await db.insert(AuditEntry.Draft(createdAt: day, payload: ["k": "v"], actor: "a"))
    let second = try await db.insert(AuditEntry.Draft(createdAt: day, payload: [:], actor: "b"))
    try await db.exec(raw: #"UPDATE "audit_log" SET "created_at" = NULL WHERE "id" = \#(second.id.rawValue)"#)
    #expect(first.createdAt == day)

    // `@Column(as: TextDate.self) var createdAt: Date?` projects as `TextDate?`.
    let query: Query<AuditEntry, TextDate?> = db.from(AuditEntry.self).select(\.createdAt)
    #expect(normalizedSQL(query.statement().sql) == #"SELECT "audit_log"."created_at" FROM "audit_log""#)
    let dates: [TextDate?] = try await query.order(\.id).fetch()
    #expect(dates == [TextDate(day), nil])
    #expect(dates.map { $0?.value } == [day, nil])
    // The whole record converts in its generated `read`.
    let entries: [AuditEntry] = try await db.from(AuditEntry.self).order(\.id).fetch()
    #expect(entries.map(\.createdAt) == [day, nil])
    // The closure form yields the same type.
    let viaClosure: [TextDate?] = try await db.from(AuditEntry.self).select { $0.createdAt }.order(\.id).fetch()
    #expect(viaClosure == dates)
    // `JSON<[String: String]>` in a tuple with a plain column.
    let payloads: [(String, JSON<[String: String]>)] = try await db.from(AuditEntry.self)
      .select(\.actor, \.payload)
      .order(\.id)
      .fetch()
    #expect(payloads.map(\.0) == ["a", "b"])
    #expect(payloads.map(\.1.value) == [["k": "v"], [:]])

    // `UUIDText`, `EpochMilliseconds`, their optionals, and `JSON<Int>`.
    let token = try #require(UUID(uuidString: "0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9"))
    let row = try await db.insert(
      Represented.Draft(
        token: token,
        optionalToken: nil,
        seenAt: Date(timeIntervalSince1970: 1.2346),
        leftAt: Date(timeIntervalSince1970: 2),
        createdAt: day,
        payload: ["k": "v"],
        number: 7,
        ratio: 0.5
      )
    )
    let tokens: [UUIDText] = try await db.from(Represented.self).select(\.token).fetch()
    #expect(tokens == [UUIDText(token)])
    #expect(tokens.map(\.value) == [row.token])
    let seen: [EpochMilliseconds] = try await db.from(Represented.self).select(\.seenAt).fetch()
    #expect(seen == [EpochMilliseconds(milliseconds: 1235)])
    #expect(seen.map(\.value) == [row.seenAt])
    let created: [TextDate] = try await db.from(Represented.self).select(\.createdAt).fetch()
    #expect(created == [TextDate(day)])
    let mixed: [(UUIDText?, EpochMilliseconds?, JSON<Int>, JSON<Double>)] = try await db.from(Represented.self)
      .select(\.optionalToken, \.leftAt, \.number, \.ratio)
      .fetch()
    #expect(mixed.count == 1)
    #expect(mixed[0].0 == nil)
    #expect(mixed[0].1 == EpochMilliseconds(milliseconds: 2000))
    #expect(mixed[0].2.value == 7)
    #expect(mixed[0].3.value == 0.5)
  }

  // MARK: Expression tuples (§6.10 rule 46)

  /// Two selections: the two fixed parameters of the tuple `select`, with an empty pack.
  @Test func expressionTupleOfTwo() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query: Query<UserFile, (User.ID, Int?)> = db.from(UserFile.self)
      .select { ($0.userID, $0.size.sum()) }
      .group { [$0.userID] }
    #expect(
      normalizedSQL(query.statement().sql)
        == #"SELECT "user_file"."user_id", SUM("user_file"."size") FROM "user_file" GROUP BY "user_file"."user_id""#
    )
    let sums: [(User.ID, Int?)] = try await query.order(\.userID).fetch()
    #expect(sums.count == 2)
    #expect(sums[0] == (rows.users[0].id, 15))
    #expect(sums[1] == (rows.users[1].id, 30))

    // The row type the spec names for its probe: `(Int, String)`.
    let plain: [(Int, String)] = try await db.from(User.self).select { ($0.id.count(), $0.name) }
      .group { [$0.id] }
      .order(\.id)
      .fetch()
    #expect(plain.count == 3)
    #expect(plain[0] == (1, "ada"))
    #expect(plain[2] == (1, "edsger"))
    // A scalar function's value is optional, as an aggregate's is.
    let lengths: [(Int?, String)] = try await db.from(User.self).select { ($0.name.length(), $0.name) }
      .order(\.id)
      .fetch()
    #expect(lengths.count == 3)
    #expect(lengths[2] == (6, "edsger"))

    // Over two tables, the second left-joined: the second value is optional.
    let joined: [(String, Int?)] = try await db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .select { ($0.name, $1.size) }
      .order { [$0.id.asc(), $1.size.asc()] }
      .fetch()
    #expect(joined.count == 4)
    #expect(joined[0] == ("ada", 5))
    #expect(joined[3] == ("edsger", nil))
  }

  /// Three selections: one element in the pack. Optional values among them, NULL and not.
  @Test func expressionTupleOfThree() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    _ = try await PqSupport.insertItems(on: db)

    let query: Query<PqItem, (String, String?, Int?)> = db.from(PqItem.self).select { ($0.name, $0.nick, $0.score) }
    #expect(
      normalizedSQL(query.statement().sql)
        == #"SELECT "pq_item"."name", "pq_item"."nick", "pq_item"."score" FROM "pq_item""#
    )
    let rows: [(String, String?, Int?)] = try await query.order(\.id).fetch()
    #expect(rows.count == 5)
    #expect(rows[0] == ("a", "x", 5))
    #expect(rows[1] == ("b", nil, nil))
    #expect(rows[2] == ("c", "z", 20))
    #expect(rows[3] == ("d", nil, 10))
    let one: (String, String?, Int?)? = try await query.where { $0.score == nil }.fetchOne()
    #expect(try #require(one) == ("b", nil, nil))

    // Aggregates per group, the group key being NULL for one group.
    let grouped: [(String?, Int, Int?)] = try await db.from(PqItem.self)
      .select { ($0.nick, $0.id.count(), $0.rank.max()) }
      .group { [$0.nick] }
      .order { [$0.nick.asc()] }
      .fetch()
    #expect(grouped.count == 3)
    #expect(grouped[0] == (nil, 2, 8))
    #expect(grouped[1] == ("x", 2, 12))
    #expect(grouped[2] == ("z", 1, 20))
  }

  /// Six selections: four elements in the pack, among them an id, an enum, an arithmetic expression and two
  /// optional columns.
  @Test func expressionTupleOfSix() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    _ = try await PqSupport.insertItems(on: db)

    let query: Query<PqItem, (PqItem.ID, String, String?, Int, Int?, PqKind)> = db.from(PqItem.self)
      .select { ($0.id, $0.name, $0.nick, $0.size + $0.rank, $0.score, $0.kind) }
    #expect(
      normalizedSQL(query.statement().sql)
        == #"SELECT "pq_item"."id", "pq_item"."name", "pq_item"."nick", ("pq_item"."size" + "pq_item"."rank"), "#
        + #""pq_item"."score", "pq_item"."kind" FROM "pq_item""#
    )
    let rows: [(PqItem.ID, String, String?, Int, Int?, PqKind)] = try await query.order(\.id).fetch()
    #expect(rows.count == 5)
    #expect(rows[0] == (1, "a", "x", 10, 5, .active))
    #expect(rows[1] == (2, "b", nil, 13, nil, .archived))
    #expect(rows[2] == (3, "c", "z", 35, 20, .active))
    #expect(rows[3] == (4, "d", nil, 28, 10, .archived))
    #expect(rows[4] == (5, "e", "x", 22, 10, .active))
    let last: (PqItem.ID, String, String?, Int, Int?, PqKind)? = try await query.order(\.id, .desc).fetchOne()
    #expect(try #require(last) == (5, "e", "x", 22, 10, .active))

    // Six selections over three tables, the last left-joined, so its two values are optional.
    let db2 = try await PqSupport.open()
    defer { db2.close() }
    let running = try await SpSupport.insertRunningRows(on: db2)
    let joined: [(UserFile.ID, Int, String, File.ID, String?, String?)] = try await db2.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .leftJoin(Attributes.self) { $0.id == $2.userFileID }
      .select { ($0.id, $0.size, $1.path, $1.id, $2.key, $2.value) }
      .order { [$0.size.asc(), $2.key.asc()] }
      .fetch()
    #expect(joined.count == 4)
    #expect(joined[0] == (running.userFiles[1].id, 5, "/b", running.files[1].id, nil, nil))
    #expect(joined[1] == (running.userFiles[0].id, 10, "/a", running.files[0].id, "color", "red"))
    #expect(joined[2] == (running.userFiles[0].id, 10, "/a", running.files[0].id, "shape", "round"))
    #expect(joined[3] == (running.userFiles[2].id, 30, "/a", running.files[0].id, "color", "blue"))
  }

  /// The row type `03` §6.10 rule 46 names for its second probe, `(Int, String, Bool?, Int?)`, and five
  /// selections.
  @Test func expressionTuplesOfFourAndFive() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    _ = try await PqSupport.insertItems(on: db)

    let four: [(Int, String, Bool?, Int?)] = try await db.from(PqItem.self)
      .select { ($0.size, $0.name, $0.flag, $0.score) }
      .order(\.id)
      .fetch()
    #expect(four.count == 5)
    #expect(four[0] == (5, "a", true, 5))
    #expect(four[1] == (10, "b", nil, nil))
    #expect(four[2] == (15, "c", false, 20))

    let fiveQuery: Query<PqItem, (Int, Int, String, Int?, String?)> = db.from(PqItem.self)
      .select { ($0.rank, $0.size, $0.name, $0.score, $0.nick) }
    #expect(
      normalizedSQL(fiveQuery.statement().sql)
        == #"SELECT "pq_item"."rank", "pq_item"."size", "pq_item"."name", "pq_item"."score", "pq_item"."nick" "#
        + #"FROM "pq_item""#
    )
    let five: [(Int, Int, String, Int?, String?)] = try await fiveQuery.order(\.id).fetch()
    #expect(five.count == 5)
    #expect(five[1] == (3, 10, "b", nil, nil))
    #expect(five[2] == (20, 15, "c", 20, "z"))
  }

  // MARK: Row-type regression (§3.3, requirement 5)

  /// `q.select(\.id).where { … }.subquery` compiles in one expression: the row of a single selection is the value
  /// type itself, also at the end of a longer chain.
  ///
  /// The `observe` parts of this case (`select(\.size).where { … }.observe()` deduplicates, …) are in
  /// `QueryObservationTests`.
  @Test func singleSelectionKeepsItsRowTypeThroughLaterClauses() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let subquery: Subquery<User.ID> = db.from(User.self).select(\.id).where { $0.name.like("a%") }.subquery
    let files: [UserFile] = try await db.from(UserFile.self).where { $0.userID.in(subquery) }.order(\.size).fetch()
    #expect(files.map(\.id) == [rows.userFiles[1].id, rows.userFiles[0].id])

    // The same with more clauses after the `select`, with the closure form, and after a join.
    let longer: Subquery<User.ID> = db.from(User.self).select(\.id).where { $0.name.like("%a%") }
      .order(\.name)
      .limit(1)
      .offset(1)
      .subquery
    let second: [Int] = try await db.from(UserFile.self).select(\.size).where { $0.userID.in(longer) }.fetch()
    #expect(second == [30])
    let viaClosure: Subquery<Int?> = db.from(UserFile.self).select { $0.size.max() }.where { $0.count > 1 }.subquery
    let largest: [Int] = try await db.from(UserFile.self).select(\.size).where { $0.size.eq(viaClosure) }.fetch()
    #expect(largest == [10])
    let joined: Subquery<File.ID> = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
      .select { $1.id }
      .where { $1.path == "/b" }
      .subquery
    let onB: [Int] = try await db.from(UserFile.self).select(\.size).where { $0.fileID.in(joined) }.fetch()
    #expect(onB == [5])

    // The query type itself, with the clauses on either side of the `select`.
    let before: Query<UserFile, Int> = db.from(UserFile.self).where { $0.size > 5 }.select(\.size)
    let after: Query<UserFile, Int> = db.from(UserFile.self).select(\.size).where { $0.size > 5 }
    #expect(before.statement().sql == after.statement().sql)
    let count: Int = try await after.fetchCount()
    #expect(count == 2)
  }
}
