import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `03-query-dsl.md` §11 `QueryProtocolTests`: `QueryProtocol<From, Row>` as the name of a query of any shape (§3.1).
@DatabaseActor
@Suite struct QueryProtocolTests {
  static let joined = #"FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id")"#
  static let paths = #"SELECT "file"."path" \#(joined) WHERE ("file"."path" LIKE ?)"#

  /// A joined, projected chain behind the protocol: the caller sees neither `Query2` nor `File`.
  nonisolated static func paths(like pattern: String, on db: Database) -> some QueryProtocol<UserFile, String> {
    db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $1.path.like(pattern) }
      .select { $1.path }
  }

  /// A query of any shape over `UserFile`, whatever its rows.
  static func count<Row>(_ query: some QueryProtocol<UserFile, Row>) async throws -> Int {
    try await query.fetchCount()
  }

  @Test func theSharedMembersAreAvailableThroughTheOpaqueType() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)
    let query = Self.paths(like: "/%", on: db)

    let limited: [String] = try await query.limit(5).fetch()
    #expect(limited.sorted() == ["/a", "/a", "/b"])
    // `order(_:)` by key path takes a column of `From`, which the protocol names.
    let ordered: [String] = try await query.order(\.size, .desc).limit(5).fetch()
    #expect(ordered == ["/a", "/a", "/b"])
    #expect(
      normalizedSQL(query.order(\.size, .desc).limit(5).statement().sql)
        == #"\#(Self.paths) ORDER BY "user_file"."size" DESC LIMIT ?"#
    )
    // `order(\.size, .desc).observe()`, the deduplicating observation of §11, is in `QueryObservationTests`.

    let one: String? = try await query.order(\.size).fetchOne()
    #expect(one == "/b")
    let count: Int = try await query.fetchCount()
    #expect(count == 3)
    #expect(try await query.order(\.size).limit(1).offset(1).fetch() == ["/a"])
    #expect(try await query.distinct().fetch().sorted() == ["/a", "/b"])
    #expect(
      normalizedSQL(query.distinct().offset(1).statement().sql)
        == #"SELECT DISTINCT "file"."path" \#(Self.joined) WHERE ("file"."path" LIKE ?) LIMIT -1 OFFSET ?"#
    )
    // No effect on a projection; the member exists.
    #expect(try await query.excludingRelationships().fetchCount() == 3)
    #expect(try await Self.paths(like: "/b%", on: db).fetch() == ["/b"])
  }

  @Test func subqueryAndStatementExist() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let query = Self.paths(like: "/b%", on: db)

    let statement: SQLStatement = query.statement()
    #expect(normalizedSQL(statement.sql) == Self.paths)
    #expect(statement.binders.count == 1)
    // The opaque query renders what the chain it was made from renders.
    let concrete: Query2<UserFile, File, String> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $1.path.like("/b%") }
      .select { $1.path }
    #expect(statement.sql == concrete.statement().sql)
    // `QueryProtocol` refines `SQLRenderable`.
    let renderable: any SQLRenderable = query
    #expect(renderable.statement().sql == statement.sql)

    // The row is a single `Bindable` value, so the query is a subquery.
    let subquery: Subquery<String> = query.subquery
    let files = db.from(File.self).where { $0.path.in(subquery) }
    #expect(
      normalizedSQL(files.statement().sql)
        == #"SELECT "file"."id", "file"."path" FROM "file" WHERE ("file"."path" IN (\#(Self.paths)))"#
    )
    #expect(try await files.fetch() == [rows.files[1]])
  }

  @Test func theSameValueAsAnExistentialRendersTheSameSQL() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)
    let query = Self.paths(like: "/a%", on: db)

    let boxed: any QueryProtocol<UserFile, String> = query
    #expect(boxed.statement().sql == query.statement().sql)
    #expect(normalizedSQL(boxed.statement().sql) == Self.paths)
    #expect(boxed.statement().binders.count == 1)
    #expect(boxed.limit(5).statement().sql == query.limit(5).statement().sql)
    #expect(boxed.order(\.size, .desc).statement().sql == query.order(\.size, .desc).statement().sql)

    let fetched: [String] = try await boxed.limit(5).fetch()
    #expect(fetched == ["/a", "/a"])
    #expect(try await boxed.fetchOne() == "/a")
    #expect(try await boxed.fetchCount() == 2)
  }

  /// The protocol names a query of any shape: each of the five types converts to `some QueryProtocol<From, Row>`.
  @Test func everyQueryTypeConforms() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    _ = try await db.insert(UserProfile.Draft(id: rows.users[0].id, bio: "pioneer"))

    let one: Query<UserFile, UserFile> = db.from(UserFile.self)
    let two: Query2<UserFile, File, UserFile> = one.join(File.self) { $0.fileID == $1.id }
    let three: Query3<UserFile, File, Attributes?, UserFile> = two.leftJoin(Attributes.self) { $0.id == $2.userFileID }
    let four: Query4<UserFile, File, Attributes?, User, UserFile> = three.join(User.self) { $0.userID == $3.id }
    let five: Query5<UserFile, File, Attributes?, User, UserProfile, UserFile> =
      four.join(UserProfile.self) { $3.id == $4.id }
    #expect(try await Self.count(one) == 3)
    #expect(try await Self.count(two) == 3)
    #expect(try await Self.count(three) == 4)
    #expect(try await Self.count(four) == 4)
    #expect(try await Self.count(five) == 3)
    #expect(try await Self.count(five.select { $4.bio }) == 3)
    #expect(try await Self.count(three.selectAll()) == 4)

    let queries: [any QueryProtocol<UserFile, UserFile>] = [one, two, three, four, five]
    #expect(queries.map { SpSupport.placeholders($0.statement().sql) } == [0, 0, 0, 0, 0])
    #expect(queries.map { $0.statement().sql.components(separatedBy: "JOIN").count - 1 } == [0, 1, 2, 3, 4])
  }

  /// `database` is a member of the protocol's extension (§3.1), and `fetch(on:)` overrides it (§6.7).
  @Test func theDatabaseIsReachableThroughTheProtocol() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    var query = Self.paths(like: "/%", on: db)
    #expect(query.database === db)
    query.database = nil
    #expect(await Support.error { _ = try await query.fetch() } as? LoomORMError == .unboundQuery)
    #expect(await Support.error { _ = try await query.fetchOne() } as? LoomORMError == .unboundQuery)
    #expect(await Support.error { _ = try await query.fetchCount() } as? LoomORMError == .unboundQuery)
    #expect(try await query.fetch(on: db).count == 3)
    #expect(try await query.limit(2).fetchCount(on: db) == 2)
  }
}
