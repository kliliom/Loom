import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `03-query-dsl.md` §11 `JoinChainTests`: the one-expression chains of `JoinChains.swift`, whose written types pin
/// what the compiler infers (requirement 15), run on the seeded running example.
///
/// Every chain keeps the user files larger than 5, groups by the keys of the rows it joined, orders by size
/// descending and limits to 10: the third user file (30, of the second user), then the first (10, of the first
/// user), once per attribute from two joins on.
@DatabaseActor
@Suite struct JoinChainTests {
  static let uf =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
  static let attributes =
    #""attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value""#
  static let joins = [
    #"JOIN "file" ON ("user_file"."file_id" = "file"."id")"#,
    #"LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id")"#,
    #"JOIN "user" ON ("user_file"."user_id" = "user"."id")"#,
    #"LEFT JOIN "user_profile" ON ("user"."id" = "user_profile"."id")"#,
  ]
  static let predicates = [
    #"("user_file"."size" > ?)"#,
    #"(("user_file"."size" > ?) AND ("file"."path" LIKE ?))"#,
    #"(("user_file"."size" > ?) AND ("attributes"."key" <> ?))"#,
    #"(("user_file"."size" > ?) AND ("user"."name" <> ?))"#,
    #"(("user_file"."size" > ?) AND (("user_profile"."id" IS NULL) OR ("user_profile"."bio" <> ?)))"#,
  ]
  static let groups = [
    #""user_file"."id""#,
    #""user_file"."id", "file"."id""#,
    #""user_file"."id", "attributes"."id""#,
    #""user_file"."id", "attributes"."id", "user"."id""#,
    #""user_file"."id", "attributes"."id", "user_profile"."id""#,
  ]
  static let orderings = [
    #""user_file"."size" DESC"#,
    #""user_file"."size" DESC, "file"."path" ASC"#,
    #""user_file"."size" DESC, "attributes"."id" ASC"#,
    #""user_file"."size" DESC, "attributes"."id" ASC, "user"."name" ASC"#,
    #""user_file"."size" DESC, "attributes"."id" ASC, "user_profile"."bio" ASC"#,
  ]
  /// The columns `selectAll()` adds for each joined table, in join order.
  static let joinedColumns = [
    #""file"."id", "file"."path""#,
    attributes,
    #""user"."id", "user"."name""#,
    #""user_profile"."id", "user_profile"."bio""#,
  ]

  /// The statement of a chain with `joins` joins that selects `selection`.
  static func statement(_ selection: String, joins count: Int) -> String {
    (["SELECT \(selection)", #"FROM "user_file""#] + joins[..<count]
      + [
        "WHERE \(predicates[count])",
        "GROUP BY \(groups[count])",
        #"HAVING (SUM("user_file"."count") > ?)"#,
        "ORDER BY \(orderings[count])",
        "LIMIT ?",
      ]).joined(separator: " ")
  }

  /// The selection of `selectAll()` after `count` joins.
  static func allColumns(joins count: Int) -> String {
    ([uf] + joinedColumns[..<count]).joined(separator: ", ")
  }

  /// The running rows, and a profile for the first user.
  static func seeded() async throws -> (db: Database, rows: SpRows, profile: UserProfile) {
    let db = try await SpSupport.open()
    let rows = try await SpSupport.insertRunningRows(on: db)
    let profile = try await db.insert(UserProfile.Draft(id: rows.users[0].id, bio: "pioneer"))
    return (db, rows, profile)
  }

  /// What every chain has in common: the statement, a count equal to the number of fetched rows, and the subquery
  /// of the single-value chains, which is the statement in parentheses with its binders.
  static func check<Row>(
    _ outcome: JoinChainOutcome<Row>,
    selects selection: String,
    joins count: Int,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let expected = statement(selection, joins: count)
    #expect(normalizedSQL(outcome.sql) == expected, sourceLocation: sourceLocation)
    #expect(outcome.rows.count == (count < 2 ? 2 : 3), sourceLocation: sourceLocation)
    #expect(outcome.count == outcome.rows.count, sourceLocation: sourceLocation)
    #expect(outcome.one != nil, sourceLocation: sourceLocation)
    if let subquery = outcome.subquery {
      var builder = SQLBuilder()
      subquery.append(to: &builder)
      let rendered = builder.makeStatement()
      #expect(normalizedSQL(rendered.sql) == "(\(expected))", sourceLocation: sourceLocation)
      #expect(rendered.binders.count == SpSupport.placeholders(expected), sourceLocation: sourceLocation)
    }
  }

  // MARK: Chains

  @Test func noJoins() async throws {
    let (db, rows, _) = try await Self.seeded()
    defer { db.close() }
    let (first, third) = (rows.userFiles[0], rows.userFiles[2])

    let records = try await JoinChains.records0(on: db)
    Self.check(records, selects: Self.uf, joins: 0)
    #expect(records.subquery == nil)
    #expect(records.rows.map(\.id) == [third.id, first.id])
    // Whole records: the relationships are loaded.
    #expect(records.rows.map(\.file) == [rows.files[0], rows.files[0]])
    #expect(records.rows.map(\.attributes) == [[rows.attributes[2]], Array(rows.attributes[0...1])])
    #expect(records.one == records.rows.first)

    let column = try await JoinChains.column0(on: db)
    Self.check(column, selects: #""user_file"."size""#, joins: 0)
    #expect(column.subquery != nil)
    #expect(column.rows == [30, 10])
    #expect(column.one == 30)

    let columns = try await JoinChains.columns0(on: db)
    Self.check(columns, selects: #""user_file"."size", "user_file"."count""#, joins: 0)
    #expect(columns.subquery == nil)
    #expect(columns.rows.map(\.0) == [30, 10])
    #expect(columns.rows.map(\.1) == [1, 2])
    #expect(columns.one?.0 == 30)
    #expect(columns.one?.1 == 1)

    let expression = try await JoinChains.expression0(on: db)
    Self.check(expression, selects: #"("user_file"."size" + "user_file"."count")"#, joins: 0)
    #expect(expression.subquery != nil)
    #expect(expression.rows == [31, 12])
    #expect(expression.one == 31)

    let tuple = try await JoinChains.tuple0(on: db)
    Self.check(tuple, selects: #""user_file"."id", MAX("user_file"."size")"#, joins: 0)
    #expect(tuple.subquery == nil)
    #expect(tuple.rows.map(\.0) == [third.id, first.id])
    #expect(tuple.rows.map(\.1) == [30, 10])
    #expect(tuple.one?.0 == third.id)
    #expect(tuple.one?.1 == 30)
  }

  @Test func oneJoin() async throws {
    let (db, rows, _) = try await Self.seeded()
    defer { db.close() }
    let (first, third) = (rows.userFiles[0], rows.userFiles[2])

    let records = try await JoinChains.records1(on: db)
    Self.check(records, selects: Self.uf, joins: 1)
    #expect(records.subquery == nil)
    #expect(records.rows.map(\.id) == [third.id, first.id])
    // A join keeps the rows whole records of `From`: the relationships are loaded.
    #expect(records.rows.map(\.file) == [rows.files[0], rows.files[0]])
    #expect(records.rows.map(\.attributes) == [[rows.attributes[2]], Array(rows.attributes[0...1])])
    #expect(records.one == records.rows.first)

    let column = try await JoinChains.column1(on: db)
    Self.check(column, selects: #""user_file"."size""#, joins: 1)
    #expect(column.subquery != nil)
    #expect(column.rows == [30, 10])
    #expect(column.one == 30)

    let columns = try await JoinChains.columns1(on: db)
    Self.check(columns, selects: #""user_file"."size", "user_file"."count""#, joins: 1)
    #expect(columns.subquery == nil)
    #expect(columns.rows.map(\.0) == [30, 10])
    #expect(columns.rows.map(\.1) == [1, 2])
    #expect(columns.one?.0 == 30)
    #expect(columns.one?.1 == 1)

    let expression = try await JoinChains.expression1(on: db)
    Self.check(expression, selects: #""file"."path""#, joins: 1)
    #expect(expression.subquery != nil)
    #expect(expression.rows == ["/a", "/a"])
    #expect(expression.one == "/a")

    let tuple = try await JoinChains.tuple1(on: db)
    Self.check(tuple, selects: #""user_file"."id", "file"."path""#, joins: 1)
    #expect(tuple.subquery == nil)
    #expect(tuple.rows.map(\.0) == [third.id, first.id])
    #expect(tuple.rows.map(\.1) == ["/a", "/a"])
    #expect(tuple.one?.0 == third.id)
    #expect(tuple.one?.1 == "/a")

    let all = try await JoinChains.all1(on: db)
    Self.check(all, selects: Self.allColumns(joins: 1), joins: 1)
    #expect(all.subquery == nil)
    #expect(all.rows.map(\.0) == [third, first])
    #expect(all.rows.map(\.1) == [rows.files[0], rows.files[0]])
    #expect(all.one?.0 == third)
    #expect(all.one?.1 == rows.files[0])
  }

  @Test func twoJoins() async throws {
    let (db, rows, _) = try await Self.seeded()
    defer { db.close() }
    let (first, third) = (rows.userFiles[0], rows.userFiles[2])
    let attributes = [rows.attributes[2], rows.attributes[0], rows.attributes[1]]

    let records = try await JoinChains.records2(on: db)
    Self.check(records, selects: Self.uf, joins: 2)
    #expect(records.subquery == nil)
    #expect(records.rows.map(\.id) == [third.id, first.id, first.id])
    #expect(records.rows.map(\.file) == [rows.files[0], rows.files[0], rows.files[0]])
    #expect(records.one == records.rows.first)

    let column = try await JoinChains.column2(on: db)
    Self.check(column, selects: #""user_file"."size""#, joins: 2)
    #expect(column.subquery != nil)
    #expect(column.rows == [30, 10, 10])
    #expect(column.one == 30)

    let columns = try await JoinChains.columns2(on: db)
    Self.check(columns, selects: #""user_file"."size", "user_file"."count""#, joins: 2)
    #expect(columns.subquery == nil)
    #expect(columns.rows.map(\.0) == [30, 10, 10])
    #expect(columns.rows.map(\.1) == [1, 2, 2])
    #expect(columns.one?.0 == 30)
    #expect(columns.one?.1 == 1)

    // A column of the left-joined table: `String?`.
    let expression = try await JoinChains.expression2(on: db)
    Self.check(expression, selects: #""attributes"."value""#, joins: 2)
    #expect(expression.subquery != nil)
    #expect(expression.rows == ["blue", "red", "round"])
    #expect(expression.one == .some("blue"))

    // The query of §5 row 18: `Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)>`.
    let tuple = try await JoinChains.tuple2(on: db)
    Self.check(tuple, selects: #""user_file"."id", "file"."path", "attributes"."value""#, joins: 2)
    #expect(tuple.subquery == nil)
    #expect(tuple.rows.map(\.0) == [third.id, first.id, first.id])
    #expect(tuple.rows.map(\.1) == ["/a", "/a", "/a"])
    #expect(tuple.rows.map(\.2) == ["blue", "red", "round"])
    #expect(tuple.one?.0 == third.id)
    #expect(tuple.one?.1 == "/a")
    #expect(tuple.one?.2 == "blue")

    let all = try await JoinChains.all2(on: db)
    Self.check(all, selects: Self.allColumns(joins: 2), joins: 2)
    #expect(all.subquery == nil)
    #expect(all.rows.map(\.0) == [third, first, first])
    #expect(all.rows.map(\.1) == [rows.files[0], rows.files[0], rows.files[0]])
    #expect(all.rows.map(\.2) == attributes)
    #expect(all.one?.0 == third)
    #expect(all.one?.1 == rows.files[0])
    #expect(all.one?.2 == attributes[0])
  }

  @Test func threeJoins() async throws {
    let (db, rows, _) = try await Self.seeded()
    defer { db.close() }
    let (first, third) = (rows.userFiles[0], rows.userFiles[2])
    let attributes = [rows.attributes[2], rows.attributes[0], rows.attributes[1]]
    let users = [rows.users[1], rows.users[0], rows.users[0]]

    let records = try await JoinChains.records3(on: db)
    Self.check(records, selects: Self.uf, joins: 3)
    #expect(records.subquery == nil)
    #expect(records.rows.map(\.id) == [third.id, first.id, first.id])
    #expect(records.rows.map(\.file) == [rows.files[0], rows.files[0], rows.files[0]])
    #expect(records.one == records.rows.first)

    let column = try await JoinChains.column3(on: db)
    Self.check(column, selects: #""user_file"."size""#, joins: 3)
    #expect(column.subquery != nil)
    #expect(column.rows == [30, 10, 10])
    #expect(column.one == 30)

    let columns = try await JoinChains.columns3(on: db)
    Self.check(columns, selects: #""user_file"."size", "user_file"."count""#, joins: 3)
    #expect(columns.subquery == nil)
    #expect(columns.rows.map(\.0) == [30, 10, 10])
    #expect(columns.rows.map(\.1) == [1, 2, 2])
    #expect(columns.one?.0 == 30)
    #expect(columns.one?.1 == 1)

    let expression = try await JoinChains.expression3(on: db)
    Self.check(expression, selects: #""user"."name""#, joins: 3)
    #expect(expression.subquery != nil)
    #expect(expression.rows == ["grace", "ada", "ada"])
    #expect(expression.one == "grace")

    let tuple = try await JoinChains.tuple3(on: db)
    Self.check(tuple, selects: #""user_file"."id", "file"."path", "attributes"."value", "user"."name""#, joins: 3)
    #expect(tuple.subquery == nil)
    #expect(tuple.rows.map(\.0) == [third.id, first.id, first.id])
    #expect(tuple.rows.map(\.1) == ["/a", "/a", "/a"])
    #expect(tuple.rows.map(\.2) == ["blue", "red", "round"])
    #expect(tuple.rows.map(\.3) == ["grace", "ada", "ada"])
    #expect(tuple.one?.0 == third.id)
    #expect(tuple.one?.3 == "grace")

    let all = try await JoinChains.all3(on: db)
    Self.check(all, selects: Self.allColumns(joins: 3), joins: 3)
    #expect(all.subquery == nil)
    #expect(all.rows.map(\.0) == [third, first, first])
    #expect(all.rows.map(\.1) == [rows.files[0], rows.files[0], rows.files[0]])
    #expect(all.rows.map(\.2) == attributes)
    #expect(all.rows.map(\.3) == users)
    #expect(all.one?.0 == third)
    #expect(all.one?.2 == attributes[0])
    #expect(all.one?.3 == users[0])
  }

  @Test func fourJoins() async throws {
    let (db, rows, profile) = try await Self.seeded()
    defer { db.close() }
    let (first, third) = (rows.userFiles[0], rows.userFiles[2])
    let attributes = [rows.attributes[2], rows.attributes[0], rows.attributes[1]]
    let users = [rows.users[1], rows.users[0], rows.users[0]]

    let records = try await JoinChains.records4(on: db)
    Self.check(records, selects: Self.uf, joins: 4)
    #expect(records.subquery == nil)
    #expect(records.rows.map(\.id) == [third.id, first.id, first.id])
    #expect(records.rows.map(\.file) == [rows.files[0], rows.files[0], rows.files[0]])
    #expect(records.one == records.rows.first)

    let column = try await JoinChains.column4(on: db)
    Self.check(column, selects: #""user_file"."size""#, joins: 4)
    #expect(column.subquery != nil)
    #expect(column.rows == [30, 10, 10])
    #expect(column.one == 30)

    let columns = try await JoinChains.columns4(on: db)
    Self.check(columns, selects: #""user_file"."size", "user_file"."count""#, joins: 4)
    #expect(columns.subquery == nil)
    #expect(columns.rows.map(\.0) == [30, 10, 10])
    #expect(columns.rows.map(\.1) == [1, 2, 2])
    #expect(columns.one?.0 == 30)
    #expect(columns.one?.1 == 1)

    // A column of the last, left-joined table: `String?`, NULL for the user without a profile.
    let expression = try await JoinChains.expression4(on: db)
    Self.check(expression, selects: #""user_profile"."bio""#, joins: 4)
    #expect(expression.subquery != nil)
    #expect(expression.rows == [nil, "pioneer", "pioneer"])
    // A first row that is NULL is a row: `.some(nil)`, not "no row".
    #expect(expression.one == .some(nil))

    let tuple = try await JoinChains.tuple4(on: db)
    Self.check(
      tuple,
      selects: #""user_file"."id", "file"."path", "attributes"."value", "user"."name", "user_profile"."bio""#,
      joins: 4
    )
    #expect(tuple.subquery == nil)
    #expect(tuple.rows.map(\.0) == [third.id, first.id, first.id])
    #expect(tuple.rows.map(\.1) == ["/a", "/a", "/a"])
    #expect(tuple.rows.map(\.2) == ["blue", "red", "round"])
    #expect(tuple.rows.map(\.3) == ["grace", "ada", "ada"])
    #expect(tuple.rows.map(\.4) == [nil, "pioneer", "pioneer"])
    #expect(tuple.one?.0 == third.id)
    #expect(tuple.one?.3 == "grace")
    #expect(tuple.one?.4 == nil)

    let all = try await JoinChains.all4(on: db)
    Self.check(all, selects: Self.allColumns(joins: 4), joins: 4)
    #expect(all.subquery == nil)
    #expect(all.rows.map(\.0) == [third, first, first])
    #expect(all.rows.map(\.1) == [rows.files[0], rows.files[0], rows.files[0]])
    #expect(all.rows.map(\.2) == attributes)
    #expect(all.rows.map(\.3) == users)
    #expect(all.rows.map(\.4) == [nil, profile, profile])
    #expect(all.one?.0 == third)
    #expect(all.one?.2 == attributes[0])
    #expect(all.one?.3 == users[0])
    #expect(all.one?.4 == nil)
  }

  /// `(User, UserFile?)?`: a left join from the other side, without `group` and `having`.
  @Test func usersWithFiles() async throws {
    let (db, rows, _) = try await Self.seeded()
    defer { db.close() }

    let outcome = try await JoinChains.usersWithFiles(on: db)
    #expect(
      normalizedSQL(outcome.sql)
        == #"SELECT "user"."id", "user"."name", \#(Self.uf) FROM "user" "#
        + #"LEFT JOIN "user_file" ON ("user"."id" = "user_file"."user_id") "#
        + #"WHERE (("user"."name" <> ?) AND (("user_file"."size" IS NULL) OR ("user_file"."size" > ?))) "#
        + #"ORDER BY "user"."id" ASC, "user_file"."size" ASC LIMIT ?"#
    )
    #expect(outcome.rows.map(\.0) == [rows.users[0], rows.users[0], rows.users[2]])
    #expect(outcome.rows.map(\.1) == [rows.userFiles[1], rows.userFiles[0], nil])
    #expect(outcome.one?.0 == rows.users[0])
    #expect(outcome.one?.1 == rows.userFiles[1])
    #expect(outcome.count == 3)
    #expect(outcome.subquery == nil)
  }
}
