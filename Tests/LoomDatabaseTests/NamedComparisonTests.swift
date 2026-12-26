import Foundation
import Loom
import LoomCore
import LoomTesting
import Testing

/// `NamedComparisonTests` of `03-query-dsl.md` §11 (§3.6, requirement 17): each of `eq`, `neq`, `lt`, `gt`, `lte`,
/// `gte`, `and` and `or` renders the text of its operator and binds the same values, for the six operand pairs.
/// The bound values are compared through the rows both queries return.
///
/// The rows are those of `PqSupport.insertItems`, for the ids 1 to 5:
/// `size` 5, 10, 15, 20, 10; `rank` 5, 3, 20, 8, 12; `score` 5, NULL, 20, 10, 10; `nick` x, NULL, z, NULL, x.
/// Grouped by `nick` (NULL, x, z), `SUM(rank)` is 11, 17, 20 and `MAX(size)` is 20, 10, 15.
@DatabaseActor
@Suite struct NamedComparisonTests {
  private static let size = #""pq_item"."size""#
  private static let rank = #""pq_item"."rank""#
  private static let score = #""pq_item"."score""#
  private static let sumOfRank = #"SUM("pq_item"."rank")"#

  private func open() async throws -> Database {
    let db = try await PqSupport.open()
    _ = try await PqSupport.insertItems(on: db)
    return db
  }

  /// Two queries of one row type: the same text, the same number of binders, the same rows, and those rows the
  /// expected ones.
  private func expectSame<Named: QueryProtocol, Operators: QueryProtocol>(
    _ named: Named,
    _ operators: Operators,
    text: String,
    rows expected: [Named.Row],
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws where Named.Row == Operators.Row, Named.Row: Equatable {
    let namedStatement = named.statement()
    let operatorStatement = operators.statement()
    #expect(namedStatement.sql == operatorStatement.sql, sourceLocation: sourceLocation)
    #expect(
      normalizedSQL(namedStatement.sql) == normalizedSQL(operatorStatement.sql),
      sourceLocation: sourceLocation
    )
    #expect(normalizedSQL(namedStatement.sql) == text, sourceLocation: sourceLocation)
    #expect(namedStatement.binders.count == operatorStatement.binders.count, sourceLocation: sourceLocation)
    let namedRows = try await named.fetch()
    let operatorRows = try await operators.fetch()
    #expect(namedRows == operatorRows, sourceLocation: sourceLocation)
    #expect(namedRows == expected, sourceLocation: sourceLocation)
  }

  /// Two predicates over `PqItem`: the same `WHERE` text and the same ids.
  private func expectSame(
    _ named: Query<PqItem, PqItem>,
    _ operators: Query<PqItem, PqItem>,
    where predicate: String,
    ids: [PqItem.ID],
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try await expectSame(
      named.select(\.id).order(\.id),
      operators.select(\.id).order(\.id),
      text: #"SELECT "pq_item"."id" FROM "pq_item" WHERE \#(predicate) ORDER BY "pq_item"."id" ASC"#,
      rows: ids,
      sourceLocation: sourceLocation
    )
  }

  /// Two `HAVING` predicates over the items grouped by `nick`: the same text and the same groups.
  private func expectSame(
    _ named: Query<PqItem, String?>,
    _ operators: Query<PqItem, String?>,
    having predicate: String,
    nicks: [String?],
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try await expectSame(
      named.order(\.nick),
      operators.order(\.nick),
      text: #"SELECT "pq_item"."nick" FROM "pq_item" GROUP BY "pq_item"."nick" HAVING \#(predicate) "#
        + #"ORDER BY "pq_item"."nick" ASC"#,
      rows: nicks,
      sourceLocation: sourceLocation
    )
  }

  /// The items grouped by `nick`, for the aggregate operand pair.
  private func groups(_ db: Database) -> Query<PqItem, String?> {
    db.from(PqItem.self).select(\.nick).group { [$0.nick] }
  }

  // MARK: The six comparisons, each for the six operand pairs

  @Test func eqRendersAndBindsLikeEquals() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    // Non-optional with non-optional.
    try await expectSame(
      items.where { $0.size.eq(10) },
      items.where { $0.size == 10 },
      where: "(\(Self.size) = ?)",
      ids: [2, 5]
    )
    // Optional column with a value.
    try await expectSame(
      items.where { $0.score.eq(10) },
      items.where { $0.score == 10 },
      where: "(\(Self.score) = ?)",
      ids: [4, 5]
    )
    // Column with an optional value.
    try await expectSame(
      items.where { $0.size.eq(fifteen) },
      items.where { $0.size == fifteen },
      where: "(\(Self.size) = ?)",
      ids: [3]
    )
    // Optional with optional.
    try await expectSame(
      items.where { $0.score.eq(ten) },
      items.where { $0.score == ten },
      where: "(\(Self.score) = ?)",
      ids: [4, 5]
    )
    // Column with column, the left one non-optional and optional.
    try await expectSame(
      items.where { $0.size.eq($0.rank) },
      items.where { $0.size == $0.rank },
      where: "(\(Self.size) = \(Self.rank))",
      ids: [1]
    )
    try await expectSame(
      items.where { $0.score.eq($0.rank) },
      items.where { $0.score == $0.rank },
      where: "(\(Self.score) = \(Self.rank))",
      ids: [1, 3]
    )
    // Aggregate with a value.
    try await expectSame(
      groups(db).having { $0.rank.sum().eq(17) },
      groups(db).having { $0.rank.sum() == 17 },
      having: "(\(Self.sumOfRank) = ?)",
      nicks: ["x"]
    )
  }

  @Test func neqRendersAndBindsLikeNotEquals() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    try await expectSame(
      items.where { $0.size.neq(10) },
      items.where { $0.size != 10 },
      where: "(\(Self.size) <> ?)",
      ids: [1, 3, 4]
    )
    try await expectSame(
      items.where { $0.score.neq(10) },
      items.where { $0.score != 10 },
      where: "(\(Self.score) <> ?)",
      ids: [1, 3]
    )
    try await expectSame(
      items.where { $0.size.neq(fifteen) },
      items.where { $0.size != fifteen },
      where: "(\(Self.size) <> ?)",
      ids: [1, 2, 4, 5]
    )
    try await expectSame(
      items.where { $0.score.neq(ten) },
      items.where { $0.score != ten },
      where: "(\(Self.score) <> ?)",
      ids: [1, 3]
    )
    try await expectSame(
      items.where { $0.size.neq($0.rank) },
      items.where { $0.size != $0.rank },
      where: "(\(Self.size) <> \(Self.rank))",
      ids: [2, 3, 4, 5]
    )
    try await expectSame(
      items.where { $0.score.neq($0.rank) },
      items.where { $0.score != $0.rank },
      where: "(\(Self.score) <> \(Self.rank))",
      ids: [4, 5]
    )
    try await expectSame(
      groups(db).having { $0.rank.sum().neq(17) },
      groups(db).having { $0.rank.sum() != 17 },
      having: "(\(Self.sumOfRank) <> ?)",
      nicks: [nil, "z"]
    )
  }

  @Test func ltRendersAndBindsLikeLessThan() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    try await expectSame(
      items.where { $0.size.lt(10) },
      items.where { $0.size < 10 },
      where: "(\(Self.size) < ?)",
      ids: [1]
    )
    try await expectSame(
      items.where { $0.score.lt(10) },
      items.where { $0.score < 10 },
      where: "(\(Self.score) < ?)",
      ids: [1]
    )
    try await expectSame(
      items.where { $0.size.lt(fifteen) },
      items.where { $0.size < fifteen },
      where: "(\(Self.size) < ?)",
      ids: [1, 2, 5]
    )
    try await expectSame(
      items.where { $0.score.lt(ten) },
      items.where { $0.score < ten },
      where: "(\(Self.score) < ?)",
      ids: [1]
    )
    try await expectSame(
      items.where { $0.size.lt($0.rank) },
      items.where { $0.size < $0.rank },
      where: "(\(Self.size) < \(Self.rank))",
      ids: [3, 5]
    )
    try await expectSame(
      items.where { $0.score.lt($0.rank) },
      items.where { $0.score < $0.rank },
      where: "(\(Self.score) < \(Self.rank))",
      ids: [5]
    )
    try await expectSame(
      groups(db).having { $0.rank.sum().lt(17) },
      groups(db).having { $0.rank.sum() < 17 },
      having: "(\(Self.sumOfRank) < ?)",
      nicks: [nil]
    )
  }

  @Test func gtRendersAndBindsLikeGreaterThan() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    try await expectSame(
      items.where { $0.size.gt(10) },
      items.where { $0.size > 10 },
      where: "(\(Self.size) > ?)",
      ids: [3, 4]
    )
    try await expectSame(
      items.where { $0.score.gt(10) },
      items.where { $0.score > 10 },
      where: "(\(Self.score) > ?)",
      ids: [3]
    )
    try await expectSame(
      items.where { $0.size.gt(fifteen) },
      items.where { $0.size > fifteen },
      where: "(\(Self.size) > ?)",
      ids: [4]
    )
    try await expectSame(
      items.where { $0.score.gt(ten) },
      items.where { $0.score > ten },
      where: "(\(Self.score) > ?)",
      ids: [3]
    )
    try await expectSame(
      items.where { $0.size.gt($0.rank) },
      items.where { $0.size > $0.rank },
      where: "(\(Self.size) > \(Self.rank))",
      ids: [2, 4]
    )
    try await expectSame(
      items.where { $0.score.gt($0.rank) },
      items.where { $0.score > $0.rank },
      where: "(\(Self.score) > \(Self.rank))",
      ids: [4]
    )
    try await expectSame(
      groups(db).having { $0.rank.sum().gt(17) },
      groups(db).having { $0.rank.sum() > 17 },
      having: "(\(Self.sumOfRank) > ?)",
      nicks: ["z"]
    )
  }

  @Test func lteRendersAndBindsLikeLessThanOrEqual() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    try await expectSame(
      items.where { $0.size.lte(10) },
      items.where { $0.size <= 10 },
      where: "(\(Self.size) <= ?)",
      ids: [1, 2, 5]
    )
    try await expectSame(
      items.where { $0.score.lte(10) },
      items.where { $0.score <= 10 },
      where: "(\(Self.score) <= ?)",
      ids: [1, 4, 5]
    )
    try await expectSame(
      items.where { $0.size.lte(fifteen) },
      items.where { $0.size <= fifteen },
      where: "(\(Self.size) <= ?)",
      ids: [1, 2, 3, 5]
    )
    try await expectSame(
      items.where { $0.score.lte(ten) },
      items.where { $0.score <= ten },
      where: "(\(Self.score) <= ?)",
      ids: [1, 4, 5]
    )
    try await expectSame(
      items.where { $0.size.lte($0.rank) },
      items.where { $0.size <= $0.rank },
      where: "(\(Self.size) <= \(Self.rank))",
      ids: [1, 3, 5]
    )
    try await expectSame(
      items.where { $0.score.lte($0.rank) },
      items.where { $0.score <= $0.rank },
      where: "(\(Self.score) <= \(Self.rank))",
      ids: [1, 3, 5]
    )
    try await expectSame(
      groups(db).having { $0.rank.sum().lte(17) },
      groups(db).having { $0.rank.sum() <= 17 },
      having: "(\(Self.sumOfRank) <= ?)",
      nicks: [nil, "x"]
    )
  }

  @Test func gteRendersAndBindsLikeGreaterThanOrEqual() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    try await expectSame(
      items.where { $0.size.gte(10) },
      items.where { $0.size >= 10 },
      where: "(\(Self.size) >= ?)",
      ids: [2, 3, 4, 5]
    )
    try await expectSame(
      items.where { $0.score.gte(10) },
      items.where { $0.score >= 10 },
      where: "(\(Self.score) >= ?)",
      ids: [3, 4, 5]
    )
    try await expectSame(
      items.where { $0.size.gte(fifteen) },
      items.where { $0.size >= fifteen },
      where: "(\(Self.size) >= ?)",
      ids: [3, 4]
    )
    try await expectSame(
      items.where { $0.score.gte(ten) },
      items.where { $0.score >= ten },
      where: "(\(Self.score) >= ?)",
      ids: [3, 4, 5]
    )
    try await expectSame(
      items.where { $0.size.gte($0.rank) },
      items.where { $0.size >= $0.rank },
      where: "(\(Self.size) >= \(Self.rank))",
      ids: [1, 2, 4]
    )
    try await expectSame(
      items.where { $0.score.gte($0.rank) },
      items.where { $0.score >= $0.rank },
      where: "(\(Self.score) >= \(Self.rank))",
      ids: [1, 3, 4]
    )
    try await expectSame(
      groups(db).having { $0.rank.sum().gte(17) },
      groups(db).having { $0.rank.sum() >= 17 },
      having: "(\(Self.sumOfRank) >= ?)",
      nicks: ["x", "z"]
    )
  }

  // MARK: The two connectives, over comparisons of the six operand pairs

  @Test func andRendersAndBindsLikeDoubleAmpersand() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    // Non-optional with non-optional, and an optional column with a value.
    try await expectSame(
      items.where { $0.size.gt(5).and($0.score.lt(20)) },
      items.where { $0.size > 5 && $0.score < 20 },
      where: "((\(Self.size) > ?) AND (\(Self.score) < ?))",
      ids: [4, 5]
    )
    // A column with an optional value, and optional with optional.
    try await expectSame(
      items.where { $0.size.lte(fifteen).and($0.score.gte(ten)) },
      items.where { $0.size <= fifteen && $0.score >= ten },
      where: "((\(Self.size) <= ?) AND (\(Self.score) >= ?))",
      ids: [3, 5]
    )
    // Column with column.
    try await expectSame(
      items.where { $0.size.gt($0.rank).and($0.score.gt($0.rank)) },
      items.where { $0.size > $0.rank && $0.score > $0.rank },
      where: "((\(Self.size) > \(Self.rank)) AND (\(Self.score) > \(Self.rank)))",
      ids: [4]
    )
    // Aggregates with values.
    try await expectSame(
      groups(db).having { $0.rank.sum().gt(11).and($0.size.max().lt(15)) },
      groups(db).having { $0.rank.sum() > 11 && $0.size.max() < 15 },
      having: #"((\#(Self.sumOfRank) > ?) AND (MAX("pq_item"."size") < ?))"#,
      nicks: ["x"]
    )
    // `and` between operator comparisons is the same expression again.
    try await expectSame(
      items.where { ($0.size > 5).and($0.score < 20) },
      items.where { $0.size > 5 && $0.score < 20 },
      where: "((\(Self.size) > ?) AND (\(Self.score) < ?))",
      ids: [4, 5]
    )
  }

  @Test func orRendersAndBindsLikeDoublePipe() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let ten: Int? = 10
    let fifteen: Int? = 15

    try await expectSame(
      items.where { $0.size.gt(15).or($0.score.lt(10)) },
      items.where { $0.size > 15 || $0.score < 10 },
      where: "((\(Self.size) > ?) OR (\(Self.score) < ?))",
      ids: [1, 4]
    )
    try await expectSame(
      items.where { $0.size.eq(fifteen).or($0.score.eq(ten)) },
      items.where { $0.size == fifteen || $0.score == ten },
      where: "((\(Self.size) = ?) OR (\(Self.score) = ?))",
      ids: [3, 4, 5]
    )
    try await expectSame(
      items.where { $0.size.eq($0.rank).or($0.score.gt($0.rank)) },
      items.where { $0.size == $0.rank || $0.score > $0.rank },
      where: "((\(Self.size) = \(Self.rank)) OR (\(Self.score) > \(Self.rank)))",
      ids: [1, 4]
    )
    try await expectSame(
      groups(db).having { $0.rank.sum().lt(17).or($0.size.max().eq(15)) },
      groups(db).having { $0.rank.sum() < 17 || $0.size.max() == 15 },
      having: #"((\#(Self.sumOfRank) < ?) OR (MAX("pq_item"."size") = ?))"#,
      nicks: [nil, "z"]
    )
    try await expectSame(
      items.where { ($0.size > 15).or($0.score < 10) },
      items.where { $0.size > 15 || $0.score < 10 },
      where: "((\(Self.size) > ?) OR (\(Self.score) < ?))",
      ids: [1, 4]
    )
  }

  // MARK: `03` §5 rows 23 and 24

  @Test func rows23And24OfTheGeneratedSQLTable() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    // Row 23.
    let row23 = db.from(UserFile.self).where { $0.size.gt(1024).or($0.count.eq(0)) }
    #expect(
      normalizedSQL(row23.statement().sql)
        == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE (("user_file"."size" > ?) OR ("user_file"."count" = ?))"#
    )
    #expect(row23.statement().sql == db.from(UserFile.self).where { $0.size > 1024 || $0.count == 0 }.statement().sql)
    #expect(try await row23.fetch().isEmpty)
    // The same shape with values the seeded rows meet: sizes 10, 5, 30 and counts 2, 4, 1.
    let matching = db.from(UserFile.self).where { $0.size.gt(20).or($0.count.eq(4)) }
    #expect(matching.statement().sql == row23.statement().sql)
    #expect(try await matching.order(\.size).fetch().map(\.id) == [rows.userFiles[1].id, rows.userFiles[2].id])
    let withOperators = db.from(UserFile.self).where { $0.size > 20 || $0.count == 4 }
    #expect(try await withOperators.order(\.size).fetch() == matching.order(\.size).fetch())

    // Row 24: the query's rows are still `User`; the lifted columns are `Int?` and `UserFile.ID?`.
    let row24: Query2<User, UserFile?, User> = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id.eq($1.userID) }
      .where { $1.size.lt(10).or($1.id.isNull()) }
    #expect(
      normalizedSQL(row24.statement().sql)
        == #"SELECT "user"."id", "user"."name" FROM "user" LEFT JOIN "user_file" ON "#
        + #"("user"."id" = "user_file"."user_id") WHERE (("user_file"."size" < ?) OR ("user_file"."id" IS NULL))"#
    )
    let row24WithOperators = db.from(User.self)
      .leftJoin(UserFile.self) { $0.id == $1.userID }
      .where { $1.size < 10 || $1.id == nil }
    #expect(row24.statement().sql == row24WithOperators.statement().sql)
    // ada has a file of size 5, edsger has none.
    let users: [User] = try await row24.order(\.id).fetch()
    #expect(users == [rows.users[0], rows.users[2]])
    #expect(try await row24WithOperators.order(\.id).fetch() == users)
  }

  // MARK: Nesting

  /// `and` and `or` have no precedence between them: a chain nests in call order, where the operators group the
  /// `AND` first. The seeded rows tell the two apart.
  @Test func aChainOfAndAndOrNestsInCallOrder() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let user = rows.users[0]

    // The predicate of §3.6, as written there.
    let spec = db.from(UserFile.self).where { $0.size.gt(1024).or($0.count.eq(0)).and($0.userID.neq(user.id)) }
    let nested =
      #"((("user_file"."size" > ?) OR ("user_file"."count" = ?)) AND ("user_file"."user_id" <> ?))"#
    #expect(normalizedSQL(spec.statement().sql) == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE \#(nested)"#)
    let operators = db.from(UserFile.self).where { $0.size > 1024 || $0.count == 0 && $0.userID != user.id }
    let grouped =
      #"(("user_file"."size" > ?) OR (("user_file"."count" = ?) AND ("user_file"."user_id" <> ?)))"#
    #expect(normalizedSQL(operators.statement().sql) == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE \#(grouped)"#)

    // (size > 8 OR count = 4) AND user <> ada: only grace's file.
    let named = db.from(UserFile.self).where { $0.size.gt(8).or($0.count.eq(4)).and($0.userID.neq(user.id)) }
    #expect(named.statement().sql == spec.statement().sql)
    #expect(try await named.order(\.size).fetch().map(\.id) == [rows.userFiles[2].id])
    // size > 8 OR (count = 4 AND user <> ada): ada's file of size 10 as well.
    let precedence = db.from(UserFile.self).where { $0.size > 8 || $0.count == 4 && $0.userID != user.id }
    #expect(precedence.statement().sql == operators.statement().sql)
    #expect(try await precedence.order(\.size).fetch().map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
    // Parentheses give the operators the nesting of the chain.
    let parenthesised = db.from(UserFile.self).where { ($0.size > 8 || $0.count == 4) && $0.userID != user.id }
    #expect(parenthesised.statement().sql == named.statement().sql)

    // The other order: `a.and(b).or(c)` is `((a AND b) OR c)`.
    let andFirst = db.from(UserFile.self).where { $0.size.gt(8).and($0.count.eq(4)).or($0.userID.neq(user.id)) }
    #expect(
      normalizedSQL(andFirst.statement().sql)
        == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE "#
        + #"((("user_file"."size" > ?) AND ("user_file"."count" = ?)) OR ("user_file"."user_id" <> ?))"#
    )
    #expect(try await andFirst.fetch().map(\.id) == [rows.userFiles[2].id])
    // An argument that is itself a chain keeps its own parentheses.
    let inner = db.from(UserFile.self).where { $0.size.gt(8).or($0.count.eq(4).and($0.userID.neq(user.id))) }
    #expect(inner.statement().sql == operators.statement().sql)
  }

  // MARK: `eq` with a value that is `nil` at run time

  /// `eq(optionalValue)` with `nil` binds NULL and matches no row, as `==` does; `is(optionalValue)` matches the
  /// NULL rows.
  @Test func eqWithARuntimeNilMatchesNothingWhereIsMatchesTheNullRows() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let absent: String? = nil
    let present: String? = "x"
    let nick = #""pq_item"."nick""#

    try await expectSame(
      items.where { $0.nick.eq(absent) },
      items.where { $0.nick == absent },
      where: "(\(nick) = ?)",
      ids: []
    )
    try await expectSame(
      items.where { $0.nick.eq(present) },
      items.where { $0.nick == present },
      where: "(\(nick) = ?)",
      ids: [1, 5]
    )
    try await expectSame(
      items.where { $0.nick.neq(absent) },
      items.where { $0.nick != absent },
      where: "(\(nick) <> ?)",
      ids: []
    )
    let isAbsent: [PqItem.ID] = try await items.where { $0.nick.is(absent) }.select(\.id).order(\.id).fetch()
    #expect(isAbsent == [2, 4])
    #expect(
      normalizedSQL(items.where { $0.nick.is(absent) }.statement().sql)
        == "SELECT \(PqSupport.item) FROM \"pq_item\" WHERE (\(nick) IS ?)"
    )

    // The same for the ordering comparisons, and for a column that is not optional.
    let noScore: Int? = nil
    try await expectSame(
      items.where { $0.score.gte(noScore) },
      items.where { $0.score >= noScore },
      where: "(\(Self.score) >= ?)",
      ids: []
    )
    try await expectSame(
      items.where { $0.size.eq(noScore) },
      items.where { $0.size == noScore },
      where: "(\(Self.size) = ?)",
      ids: []
    )

    // §3.6: a `TextDate?` column with a `TextDate?`.
    let day = Date(timeIntervalSince1970: 86_400)
    _ = try await db.insert(AuditEntry.Draft(createdAt: day, payload: [:], actor: "a"))
    _ = try await db.insert(AuditEntry.Draft(createdAt: day, payload: [:], actor: "b"))
    try await db.exec(raw: #"UPDATE "audit_log" SET "created_at" = NULL WHERE "actor" = 'b'"#)
    var maybeDate: TextDate? = nil
    let since = db.from(AuditEntry.self).select(\.actor).where { $0.createdAt.gte(maybeDate) }
    #expect(try await since.fetch().isEmpty)
    #expect(try await db.from(AuditEntry.self).select(\.actor).where { $0.createdAt.is(maybeDate) }.fetch() == ["b"])
    maybeDate = TextDate(day)
    let sinceDay = db.from(AuditEntry.self).select(\.actor).where { $0.createdAt.gte(maybeDate) }
    #expect(sinceDay.statement().sql == since.statement().sql)
    #expect(
      sinceDay.statement().sql
        == db.from(AuditEntry.self).select(\.actor).where { $0.createdAt >= maybeDate }.statement().sql
    )
    #expect(try await sinceDay.fetch() == ["a"])
  }

  // MARK: Typed identifiers (§6.6 rule 33)

  @Test func typedIDColumnComparesWithATypedID() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let user = rows.users[0]
    let file = rows.files[0]

    let ofUser = db.from(UserFile.self).where { $0.userID.eq(user.id) }
    #expect(
      normalizedSQL(ofUser.statement().sql)
        == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE ("user_file"."user_id" = ?)"#
    )
    #expect(ofUser.statement().sql == db.from(UserFile.self).where { $0.userID == user.id }.statement().sql)
    #expect(try await ofUser.order(\.size).fetch().map(\.id) == [rows.userFiles[1].id, rows.userFiles[0].id])
    #expect(
      try await db.from(UserFile.self).where { $0.userID.neq(user.id) }.fetch().map(\.id) == [rows.userFiles[2].id]
    )
    // A UUID-backed id, and an integer id ordered with `gt`.
    let onFile = db.from(UserFile.self).where { $0.fileID.eq(file.id) }
    #expect(onFile.statement().sql == db.from(UserFile.self).where { $0.fileID == file.id }.statement().sql)
    #expect(try await onFile.order(\.size).fetch().map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(try await db.from(User.self).where { $0.id.gt(user.id) }.order(\.id).fetch() == Array(rows.users[1...]))
    // Two id columns of one entity, the second lifted to optional by the left join.
    let joined = db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }.where { $0.id.eq($1.userID) }
    #expect(try await joined.fetchCount() == 3)
    // `$0.userID.eq(file.id)` does not compile: the ids are of two entities (`CompileFailTests`).
  }

  // MARK: An application enum

  /// `PqKind` states `Bindable` and nothing else; `eq` and `neq` exist on its column through the default
  /// `NonNull`.
  @Test func columnOfAnApplicationBindableEnum() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)
    let kind = #""pq_item"."kind""#

    try await expectSame(
      items.where { $0.kind.eq(PqKind.archived) },
      items.where { $0.kind == PqKind.archived },
      where: "(\(kind) = ?)",
      ids: [2, 4]
    )
    try await expectSame(
      items.where { $0.kind.neq(PqKind.archived) },
      items.where { $0.kind != PqKind.archived },
      where: "(\(kind) <> ?)",
      ids: [1, 3, 5]
    )
    let wanted: PqKind? = .active
    try await expectSame(
      items.where { $0.kind.eq(wanted) },
      items.where { $0.kind == wanted },
      where: "(\(kind) = ?)",
      ids: [1, 3, 5]
    )
    // `$0.kind.lt(PqKind.archived)` does not compile: `PqKind` is not `Comparable` (`CompileFailTests`).
  }

  // MARK: Mixed with operators

  @Test func namedComparisonsJoinedWithOperators() async throws {
    let db = try await open()
    defer { db.close() }
    let items = db.from(PqItem.self)

    try await expectSame(
      items.where { $0.size.gt(5) && $0.score.lt(20) },
      items.where { $0.size > 5 && $0.score < 20 },
      where: "((\(Self.size) > ?) AND (\(Self.score) < ?))",
      ids: [4, 5]
    )
    try await expectSame(
      items.where { $0.size.gt(15) || $0.score.lt(10) },
      items.where { $0.size > 15 || $0.score < 10 },
      where: "((\(Self.size) > ?) OR (\(Self.score) < ?))",
      ids: [1, 4]
    )
    // `&&` binds tighter than `||`, also between named comparisons.
    try await expectSame(
      items.where { $0.size.eq(5) || $0.size.gte(10) && $0.rank.lt(10) },
      items.where { $0.size == 5 || $0.size >= 10 && $0.rank < 10 },
      where: "((\(Self.size) = ?) OR ((\(Self.size) >= ?) AND (\(Self.rank) < ?)))",
      ids: [1, 2, 4]
    )
    // Named and operator comparisons in one predicate, joined with both kinds of connective.
    try await expectSame(
      items.where { ($0.size.eq(5) || $0.rank > 10).and($0.score.lte(10)) },
      items.where { ($0.size == 5 || $0.rank > 10) && $0.score <= 10 },
      where: "(((\(Self.size) = ?) OR (\(Self.rank) > ?)) AND (\(Self.score) <= ?))",
      ids: [1, 5]
    )
    try await expectSame(
      items.where { !$0.size.gt(10) && $0.score.isNotNull() },
      items.where { !($0.size > 10) && $0.score != nil },
      where: "((NOT (\(Self.size) > ?)) AND (\(Self.score) IS NOT NULL))",
      ids: [1, 5]
    )
  }

  // MARK: A plain value as the receiver

  /// `Bindable` refines `Expression`, so the named comparisons are members of plain values: `1.lt($0.size)`
  /// renders the value on the left.
  @Test func aPlainValueIsTheLeftOperand() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query = db.from(UserFile.self).where { 1.lt($0.size) }
    #expect(
      normalizedSQL(query.statement().sql)
        == #"SELECT \#(PqSupport.uf) FROM "user_file" WHERE (? < "user_file"."size")"#
    )
    #expect(query.statement().binders.count == 1)
    #expect(try await query.fetchCount() == 3)
    // The value is bound on the left: `7 < size` keeps the sizes 10 and 30, `size < 7` would keep 5.
    let above = db.from(UserFile.self).where { 7.lt($0.size) }
    #expect(above.statement().sql == query.statement().sql)
    #expect(try await above.order(\.size).fetch().map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(above.statement().sql == db.from(UserFile.self).where { 7 < $0.size }.statement().sql)
    // A typed value, and the other names.
    let limit = 10
    #expect(
      try await db.from(UserFile.self).select(\.size).where { limit.gte($0.size) }.order(\.size).fetch() == [5, 10]
    )
    #expect(try await db.from(UserFile.self).select(\.size).where { limit.eq($0.size) }.fetch() == [10])
    #expect(
      normalizedSQL(db.from(UserFile.self).select(\.size).where { limit.neq($0.size) }.statement().sql)
        == #"SELECT "user_file"."size" FROM "user_file" WHERE (? <> "user_file"."size")"#
    )
  }
}
