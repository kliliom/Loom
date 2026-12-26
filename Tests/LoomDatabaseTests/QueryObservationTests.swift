import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What the Phase 5 suites over the test plans of other specs share (`13-roadmap.md` §2).
@DatabaseActor
enum SxObs {
  /// Runs `body`, waits until every refetch it caused is done, and returns the statements every task executed on
  /// `db` meanwhile. Refetches run in detached tasks, which a recording in the default form does not see.
  static func statements(on db: Database, during body: @DatabaseActor () async throws -> Void) async throws -> [String]
  {
    let (_, recorded) = try await db.recordingExecutedSQL(allTasks: true) {
      try await body()
      await ObsSupport.settle(db)
    }
    return recorded
  }

  /// The statements among `recorded` that are not LoomCore's own transaction statements.
  nonisolated static func work(_ recorded: [String]) -> [String] {
    recorded.filter { sql in
      !["BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE"].contains { sql.hasPrefix($0) }
    }
  }
}

/// The Phase 5 part of `03-query-dsl.md` §11 (`13-roadmap.md` §2, "Test plans that span phases"): the `observe`
/// call that ends each chain of `JoinChainTests`, the `observe()` case of `QueryProtocolTests`, and the
/// `.observe()` calls of the row-type regression in `ProjectionTests`.
///
/// Which of the two `observe()` overloads a chain picked (`07-observation.md` §3.3) is read from the observation
/// itself: the deduplicating one carries a comparison, the plain one carries none.
@DatabaseActor
@Suite struct QueryObservationTests {
  // MARK: JoinChainTests

  /// Subscribes to the observation of a chain and returns its first value. The chain's `observe()` is one
  /// expression with a written type in `JoinChains.swift`; here it is checked to be bound to the database, to
  /// have the expected overload, and to deliver what `fetch()` returned.
  private static func first<Row: Sendable>(
    _ outcome: JoinChainOutcome<Row>,
    on db: Database,
    deduplicates: Bool,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> [Row] {
    #expect(outcome.observation.database === db, sourceLocation: sourceLocation)
    #expect((outcome.observation.isDuplicate != nil) == deduplicates, sourceLocation: sourceLocation)
    #expect(outcome.observation.rowFilter == nil, sourceLocation: sourceLocation)
    let collector = Collector(outcome.observation)
    let values = try await collector.values(atLeast: 1)
    collector.cancel()
    try await collector.end()
    let first = try #require(values.first, sourceLocation: sourceLocation)
    #expect(first.count == outcome.rows.count, sourceLocation: sourceLocation)
    return first
  }

  /// A chain whose row is `Equatable`: the deduplicating observation, and its first value is what `fetch()` gave.
  private static func checkEquatable<Row: Sendable & Equatable>(
    _ outcome: JoinChainOutcome<Row>,
    on db: Database,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let first = try await first(outcome, on: db, deduplicates: true, sourceLocation: sourceLocation)
    #expect(first == outcome.rows, sourceLocation: sourceLocation)
  }

  /// A chain whose row is a tuple: the plain observation.
  private static func checkTuple<Row: Sendable>(
    _ outcome: JoinChainOutcome<Row>,
    on db: Database,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> [Row] {
    try await first(outcome, on: db, deduplicates: false, sourceLocation: sourceLocation)
  }

  @Test func chainsWithoutAJoinEndInObserve() async throws {
    let (db, _, _) = try await JoinChainTests.seeded()
    defer { db.close() }
    try await Self.checkEquatable(try await JoinChains.records0(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.column0(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.expression0(on: db), on: db)
    let columns = try await Self.checkTuple(try await JoinChains.columns0(on: db), on: db)
    #expect(columns.map(\.0) == [30, 10])
    #expect(columns.map(\.1) == [1, 2])
    let tuple = try await Self.checkTuple(try await JoinChains.tuple0(on: db), on: db)
    #expect(tuple.map(\.1) == [30, 10])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  @Test func chainsWithOneJoinEndInObserve() async throws {
    let (db, rows, _) = try await JoinChainTests.seeded()
    defer { db.close() }
    try await Self.checkEquatable(try await JoinChains.records1(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.column1(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.expression1(on: db), on: db)
    let columns = try await Self.checkTuple(try await JoinChains.columns1(on: db), on: db)
    #expect(columns.map(\.0) == [30, 10])
    let tuple = try await Self.checkTuple(try await JoinChains.tuple1(on: db), on: db)
    #expect(tuple.map(\.1) == ["/a", "/a"])
    let all = try await Self.checkTuple(try await JoinChains.all1(on: db), on: db)
    #expect(all.map(\.0) == [rows.userFiles[2], rows.userFiles[0]])
    #expect(all.map(\.1) == [rows.files[0], rows.files[0]])

    // `(User, UserFile?)`: the left join from the other side.
    let users = try await Self.checkTuple(try await JoinChains.usersWithFiles(on: db), on: db)
    #expect(users.map(\.0.name).contains("ada"))
  }

  @Test func chainsWithTwoJoinsEndInObserve() async throws {
    let (db, rows, _) = try await JoinChainTests.seeded()
    defer { db.close() }
    try await Self.checkEquatable(try await JoinChains.records2(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.column2(on: db), on: db)
    // `String?`, a value of a left-joined table, is `Equatable` as well.
    try await Self.checkEquatable(try await JoinChains.expression2(on: db), on: db)
    _ = try await Self.checkTuple(try await JoinChains.columns2(on: db), on: db)
    _ = try await Self.checkTuple(try await JoinChains.tuple2(on: db), on: db)
    let all = try await Self.checkTuple(try await JoinChains.all2(on: db), on: db)
    #expect(all.map(\.2) == [rows.attributes[2], rows.attributes[0], rows.attributes[1]])
  }

  @Test func chainsWithThreeJoinsEndInObserve() async throws {
    let (db, rows, _) = try await JoinChainTests.seeded()
    defer { db.close() }
    try await Self.checkEquatable(try await JoinChains.records3(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.column3(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.expression3(on: db), on: db)
    _ = try await Self.checkTuple(try await JoinChains.columns3(on: db), on: db)
    _ = try await Self.checkTuple(try await JoinChains.tuple3(on: db), on: db)
    let all = try await Self.checkTuple(try await JoinChains.all3(on: db), on: db)
    #expect(all.map(\.3) == [rows.users[1], rows.users[0], rows.users[0]])
  }

  @Test func chainsWithFourJoinsEndInObserve() async throws {
    let (db, _, profile) = try await JoinChainTests.seeded()
    defer { db.close() }
    try await Self.checkEquatable(try await JoinChains.records4(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.column4(on: db), on: db)
    try await Self.checkEquatable(try await JoinChains.expression4(on: db), on: db)
    _ = try await Self.checkTuple(try await JoinChains.columns4(on: db), on: db)
    _ = try await Self.checkTuple(try await JoinChains.tuple4(on: db), on: db)
    let all = try await Self.checkTuple(try await JoinChains.all4(on: db), on: db)
    #expect(all.map(\.4) == [nil, profile, profile])
  }

  /// `07` requirement 16 on the longest chain: the observation of a query with four joins refetches after a
  /// write to the table joined last, and to no table outside the chain.
  @Test func aFourJoinChainObservesEveryTableItJoined() async throws {
    let (db, _, profile) = try await JoinChainTests.seeded()
    defer { db.close() }
    let outcome = try await JoinChains.all4(on: db)
    let collector = Collector(outcome.observation)
    #expect(try await collector.values(atLeast: 1).first?.map(\.4) == [nil, profile, profile])
    await ObsSupport.settle(db)

    // `user_profile` is the fifth table of the chain.
    let yields = ObsSupport.yieldCount(db)
    _ = try await db.update(UserProfile(id: profile.id, bio: "analyst"))
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await collector.values(atLeast: 2).last?.map(\.4?.bio) == [nil, "analyst", "analyst"])

    // Each of the other four reaches it too. The plain observation delivers every refetch.
    try await db.exec(raw: #"UPDATE "user_file" SET "count" = "count""#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 2)
    try await db.exec(raw: #"UPDATE "file" SET "path" = "path""#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 3)
    try await db.exec(raw: #"UPDATE "attributes" SET "key" = "key""#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 4)
    try await db.exec(raw: #"UPDATE "user" SET "name" = "name""#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 5)

    // A table the chain does not read: no refetch, so the insert is the only statement.
    let recorded = try await SxObs.statements(on: db) { _ = try await db.insert(Group.Draft(name: "outside")) }
    #expect(recorded == [Group.insertSQL])
    #expect(ObsSupport.yieldCount(db) == yields + 5)
  }

  // MARK: QueryProtocolTests

  /// `03` §11 `QueryProtocolTests`: on the result of a function returning `some QueryProtocol<UserFile, String>`,
  /// `order(\.size, .desc).observe()` is the deduplicating observation.
  @Test func observeOnAnOpaqueQueryIsTheDeduplicatingObservation() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let query = QueryProtocolTests.paths(like: "/%", on: db)

    let observation: ValueObservation<[String]> = query.order(\.size, .desc).observe()
    #expect(observation.database === db)
    #expect(observation.isDuplicate != nil)
    // The plain one is still reachable.
    #expect(observation.includingDuplicates().isDuplicate == nil)

    let paths = Collector(observation)
    #expect(try await paths.values(atLeast: 1) == [["/a", "/a", "/b"]])
    await ObsSupport.settle(db)

    // A write to a table of the region that leaves the rows equal: the refetch runs, nothing is delivered.
    let yields = ObsSupport.yieldCount(db)
    let sql = query.order(\.size, .desc).statement().sql
    let recorded = try await SxObs.statements(on: db) {
      _ = try await db.update(UserFile.self, id: rows.userFiles[1].id) { $0.count = .set(9) }
    }
    #expect(recorded.filter { $0 == sql }.count == 1)
    #expect(ObsSupport.yieldCount(db) == yields)

    // A write that changes the order by size: delivered.
    _ = try await db.update(UserFile.self, id: rows.userFiles[1].id) { $0.size = .set(20) }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await paths.values(atLeast: 2).last == ["/a", "/b", "/a"])

    // The joined table is part of the region.
    _ = try await db.update(File.self, id: rows.files[1].id) { $0.path = .set("/c") }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 2)
    #expect(try await paths.values(atLeast: 3).last == ["/a", "/c", "/a"])

    // The same value stored as an existential observes through the same member.
    let boxed: any QueryProtocol<UserFile, String> = query
    let boxedObservation: ValueObservation<[String]> = boxed.observe()
    #expect(boxedObservation.database === db)
  }

  /// An unbound opaque query takes its database from `observe(on:)` (`07` §3.3).
  @Test func observeOnBindsAnUnboundOpaqueQuery() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)
    var query = QueryProtocolTests.paths(like: "/b%", on: db)
    query.database = nil

    #expect(query.observe().database == nil)
    let observation: ValueObservation<[String]> = query.observe(on: db)
    #expect(observation.database === db)
    let paths = Collector(observation)
    #expect(try await paths.values(atLeast: 1) == [["/b"]])
  }

  // MARK: ProjectionTests, the row-type regression (§3.3, requirement 5)

  /// `q.select(\.size).where { … }.observe()` returns the deduplicating observation: an equal refetch delivers
  /// nothing.
  @Test func singleKeyPathSelectionObservesWithDeduplication() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query = db.from(UserFile.self).select(\.size).where { $0.size > 5 }
    let observation: ValueObservation<[Int]> = db.from(UserFile.self).select(\.size).where { $0.size > 5 }.observe()
    #expect(observation.isDuplicate != nil)
    let sizes = Collector(observation)
    #expect(try await sizes.values(atLeast: 1).map { $0.sorted() } == [[10, 30]])
    await ObsSupport.settle(db)

    // `count` is not selected: the table changed, the refetch ran and its rows are equal.
    let yields = ObsSupport.yieldCount(db)
    let recorded = try await SxObs.statements(on: db) {
      _ = try await db.update(UserFile.self, id: rows.userFiles[0].id) { $0.count = .set(7) }
    }
    #expect(recorded.filter { $0 == query.statement().sql }.count == 1)
    #expect(ObsSupport.yieldCount(db) == yields)

    _ = try await db.update(UserFile.self, id: rows.userFiles[0].id) { $0.size = .set(11) }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await sizes.values(atLeast: 2).last?.sorted() == [11, 30])
  }

  /// `q.join(…).select { $1.path }.observe()` returns the deduplicating observation.
  @Test func singleExpressionSelectionAfterAJoinObservesWithDeduplication() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let query = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.select { $1.path }
    let observation: ValueObservation<[String]> = db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .select { $1.path }
      .observe()
    #expect(observation.isDuplicate != nil)
    let paths = Collector(observation)
    #expect(try await paths.values(atLeast: 1).map { $0.sorted() } == [["/a", "/a", "/b"]])
    await ObsSupport.settle(db)

    let yields = ObsSupport.yieldCount(db)
    let recorded = try await SxObs.statements(on: db) {
      _ = try await db.update(UserFile.self, id: rows.userFiles[0].id) { $0.size = .set(99) }
    }
    #expect(recorded.filter { $0 == query.statement().sql }.count == 1)
    #expect(ObsSupport.yieldCount(db) == yields)

    _ = try await db.update(File.self, id: rows.files[1].id) { $0.path = .set("/z") }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await paths.values(atLeast: 2).last?.sorted() == ["/a", "/a", "/z"])
  }

  /// `select(\.size, \.count).observe()` returns the plain observation: a tuple row is not `Equatable`, and an
  /// equal refetch is delivered. `removingDuplicates(by:)` is how such rows are compared (`07` §3.2).
  @Test func twoColumnSelectionObservesWithoutDeduplication() async throws {
    let db = try await PqSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let observation: ValueObservation<[(Int, Int)]> = db.from(UserFile.self).select(\.size, \.count).observe()
    #expect(observation.isDuplicate == nil)
    let pairs = Collector(observation)
    #expect(try await pairs.values(atLeast: 1).first?.map(\.0).sorted() == [5, 10, 30])
    await ObsSupport.settle(db)

    // An update that changes no value: the same rows again, delivered.
    let yields = ObsSupport.yieldCount(db)
    try await db.exec(raw: #"UPDATE "user_file" SET "size" = "size""#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    let delivered = try await pairs.values(atLeast: 2)
    #expect(delivered[0].elementsEqual(delivered[1], by: ==))
    pairs.cancel()
    try await pairs.end()
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }

    // With a comparison the same refetch delivers nothing.
    let compared = observation.removingDuplicates { $0.elementsEqual($1, by: ==) }
    #expect(compared.isDuplicate != nil)
    let distinct = Collector(compared)
    try await distinct.values(atLeast: 1)
    await ObsSupport.settle(db)
    let before = ObsSupport.yieldCount(db)
    try await db.exec(raw: #"UPDATE "user_file" SET "size" = "size""#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == before)
    try await db.exec(raw: #"UPDATE "user_file" SET "size" = "size" + 1"#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == before + 1)
    #expect(try await distinct.values(atLeast: 2).last?.map(\.0).sorted() == [6, 11, 31])
  }
}
