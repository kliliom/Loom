import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `06-repositories.md` §11, `RepositoryObservationTests`: the observation methods of a repository
/// and which `observe(_:)` overload a call gets (§3.2).
///
/// Which overload was picked is read from the observation: the deduplicating one carries a
/// comparison, the plain one carries none. What it does is counted in the values the observers of
/// the database produced (`ObsSupport.yieldCount`), after `ObsSupport.settle`.
@DatabaseActor
@Suite struct RepositoryObservationTests {
  /// A write that leaves every selected value unchanged, and still changes `user_file`.
  static let unchangedWrite = #"UPDATE "user_file" SET "size" = "size""#

  /// Starts `observation`, runs `unchangedWrite` and then `change`, and expects one refetch for
  /// each: the first delivered only without deduplication, the second always.
  static func check<Row: Sendable>(
    _ observation: ValueObservation<[Row]>,
    deduplicates: Bool,
    on db: Database,
    change: String,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> [[Row]] {
    #expect((observation.isDuplicate != nil) == deduplicates, sourceLocation: sourceLocation)
    let collector = Collector(observation)
    try await collector.values(atLeast: 1)
    await ObsSupport.settle(db)

    // The refetch runs (the write is one statement, the refetch at least one more) …
    let yields = ObsSupport.yieldCount(db)
    let statements = ObsSupport.statementCount(db)
    try await db.exec(raw: unchangedWrite)
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) >= statements + 2, sourceLocation: sourceLocation)
    // … and its equal rows are delivered by the plain overload alone.
    let afterUnchanged = yields + (deduplicates ? 0 : 1)
    #expect(ObsSupport.yieldCount(db) == afterUnchanged, sourceLocation: sourceLocation)

    try await db.exec(raw: change)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == afterUnchanged + 1, sourceLocation: sourceLocation)

    let values = try await collector.values(atLeast: deduplicates ? 2 : 3)
    #expect(values.count == (deduplicates ? 2 : 3), sourceLocation: sourceLocation)
    collector.cancel()
    try await collector.end()
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
    return values
  }

  // MARK: observeAll, observe(id)

  @Test func observeAllEmitsAfterInsert() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    let observation = repository.observeAll()
    #expect(observation.isDuplicate != nil)
    let observed = Collector(observation)
    let first = try await observed.values(atLeast: 1)
    #expect(first.count == 1)
    // Relationships are loaded, as by `fetchAll()`.
    #expect(first[0].sorted { $0.size < $1.size } == rows.userFiles.sorted { $0.size < $1.size })

    let inserted = try await repository.insert(
      UserFile.Draft(userID: rows.ada.id, fileID: rows.files[1].id, size: 50, count: 1)
    )
    let second = try await observed.values(atLeast: 2)
    #expect(second.count == 2)
    #expect(second[1].map(\.size).sorted() == [5, 10, 30, 50])
    #expect(second[1].first { $0.id == inserted.id }?.file == rows.files[1])

    // An equal refetch is suppressed; a rolled-back write runs none.
    await ObsSupport.settle(db)
    let yields = ObsSupport.yieldCount(db)
    try await db.exec(raw: Self.unchangedWrite)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields)
    let draft = UserFile.Draft(userID: rows.ada.id, fileID: rows.files[0].id, size: 1, count: 1)
    await #expect(throws: RpRolledBack.self) { _ = try await repository.insertAndFind(draft, rollBack: true) }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields)

    // A relationship of the entity is part of what is observed.
    _ = try await repository.attach(Attributes.Draft(userFileID: inserted.id, key: "k", value: "v"), to: inserted.id)
    let third = try await observed.values(atLeast: 3)
    #expect(third[2].first { $0.id == inserted.id }?.attributes.map(\.key) == ["k"])
  }

  @Test func observeByIDEmitsNilAfterDelete() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    let rows = try await RpSupport.seed(db)

    // A key that is not the rowid: table-level.
    let repository = RpUserFileRepository(database: db)
    let target = rows.userFiles[2]
    let observed = Collector(repository.observe(target.id))
    #expect(try await observed.values(atLeast: 1) == [target])
    _ = try await repository.update(target.id) { $0.size = .set(6) }
    var updated = target
    updated.size = 6
    #expect(try await observed.values(atLeast: 2).last == updated)
    #expect(try await repository.delete(target.id))
    #expect(try await observed.values(atLeast: 3) == [target, updated, nil])

    // A rowid key: row-precise; another row's write runs no refetch.
    let users = RpUserRepository(database: db)
    let bob = Collector(users.observe(rows.bob.id))
    #expect(try await bob.values(atLeast: 1) == [rows.bob])
    await ObsSupport.settle(db)
    let statements = ObsSupport.statementCount(db)
    _ = try await users.update(rows.ada.id) { $0.name = .set("lovelace") }
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(try await users.delete(rows.bob.id))
    #expect(try await bob.values(atLeast: 2) == [rows.bob, nil])

    // A key without a row: `nil` first, the row once it is inserted.
    let key = UserFile.ID()
    let absent = Collector(repository.observe(key))
    #expect(try await absent.values(atLeast: 1) == [nil])
    let row = UserFile(
      id: key,
      userID: rows.ada.id,
      fileID: rows.files[0].id,
      size: 4,
      count: 4,
      file: nil,
      attributes: []
    )
    _ = try await repository.insert(row)
    #expect(try await absent.values(atLeast: 2).last??.total == 16)
  }

  // MARK: observe(query)

  /// `observe(query)` with `Equatable` rows suppresses an unchanged refetch and with tuple rows
  /// does not.
  @Test func observeQuerySuppressesAnEqualRefetchForEquatableRowsOnly() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    let sizesQuery = repository.all().select(\.size).order(\.size)
    let pairsQuery = repository.all().select(\.size, \.count).order(\.size)
    let sizesObservation = repository.observe(sizesQuery)
    let pairsObservation = repository.observe(pairsQuery)
    #expect(sizesObservation.isDuplicate != nil)
    #expect(pairsObservation.isDuplicate == nil)

    let sizes = Collector(sizesObservation)
    let pairs = Collector(pairsObservation)
    #expect(try await sizes.values(atLeast: 1) == [[5, 10, 30]])
    #expect(try await pairs.values(atLeast: 1).first?.map(\.1) == [3, 1, 2])
    await ObsSupport.settle(db)

    // Both refetch; the tuple rows alone are delivered.
    let yields = ObsSupport.yieldCount(db)
    let statements = ObsSupport.statementCount(db)
    try await db.exec(raw: Self.unchangedWrite)
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == statements + 3)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    let delivered = try await pairs.values(atLeast: 2)
    #expect(delivered[0].elementsEqual(delivered[1], by: ==))
    #expect(sizes.count == 1)

    // A changed value is delivered by both.
    try await db.exec(raw: #"UPDATE "user_file" SET "size" = "size" + 1"#)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 3)
    #expect(try await sizes.values(atLeast: 2) == [[5, 10, 30], [6, 11, 31]])
    #expect(try await pairs.values(atLeast: 3).last?.map(\.0) == [6, 11, 31])
  }

  /// `06` §6.1: the query is executed on the repository's database whatever it was built on.
  @Test func observeQueryIgnoresTheBindingOfTheQuery() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    _ = try await RpSupport.seed(db)
    let other = try await RpSupport.open()
    defer { other.close() }
    let repository = RpUserFileRepository(database: db)

    let unbound = Collector(repository.observe(UserFile.all().select(\.size).order(\.size)))
    let foreign = Collector(repository.observe(other.from(UserFile.self).select(\.size).order(\.size)))
    #expect(try await unbound.values(atLeast: 1) == [[5, 10, 30]])
    #expect(try await foreign.values(atLeast: 1) == [[5, 10, 30]])

    try await db.exec(raw: #"UPDATE "user_file" SET "size" = "size" + 1"#)
    #expect(try await unbound.values(atLeast: 2).last == [6, 11, 31])
    #expect(try await foreign.values(atLeast: 2).last == [6, 11, 31])
    #expect(!ObsSupport.isActive(other))
  }

  // MARK: The table of §3.2, each call inline as one expression

  /// `observe(all().where { $0.size > 0 })`: `UserFile` rows, deduplicating.
  @Test func inlineWhereQueryDeduplicates() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    #expect(repository.observePositiveSizes().isDuplicate != nil)
    let values = try await Self.check(
      repository.observe(repository.all().where { $0.size > 0 }),
      deduplicates: true,
      on: db,
      change: #"UPDATE "user_file" SET "size" = 0 WHERE "size" = 5"#
    )
    #expect(values.map { $0.map(\.size).sorted() } == [[5, 10, 30], [10, 30]])
  }

  /// `observe(all().select(\.size))`: `Int` rows, deduplicating.
  @Test func inlineSingleColumnSelectionDeduplicates() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    #expect(repository.observeSizes().isDuplicate != nil)
    let values = try await Self.check(
      repository.observe(repository.all().select(\.size)),
      deduplicates: true,
      on: db,
      change: #"UPDATE "user_file" SET "size" = "size" + 1"#
    )
    #expect(values.map { $0.sorted() } == [[5, 10, 30], [6, 11, 31]])
  }

  /// `observe(all().join(File.self) { $0.fileID == $1.id }.select { $1.path })`: `String` rows,
  /// deduplicating.
  @Test func inlineJoinedSelectionDeduplicates() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    #expect(repository.observePaths().isDuplicate != nil)
    let values = try await Self.check(
      repository.observe(repository.all().join(File.self) { $0.fileID == $1.id }.select { $1.path }),
      deduplicates: true,
      on: db,
      change: #"UPDATE "file" SET "path" = '/z' WHERE "path" = '/b'"#
    )
    #expect(values.map { $0.sorted() } == [["/a", "/a", "/b"], ["/a", "/a", "/z"]])
  }

  /// `observe(all().select(\.size, \.count))`: tuple rows, the plain overload; an equal refetch is
  /// one emission. `removingDuplicates(by:)` is how such rows are compared.
  @Test func inlineTwoColumnSelectionDoesNotDeduplicate() async throws {
    let db = try await RpSupport.open()
    defer { db.close() }
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    #expect(repository.observeSizesAndCounts().isDuplicate == nil)
    let values = try await Self.check(
      repository.observe(repository.all().select(\.size, \.count)),
      deduplicates: false,
      on: db,
      change: #"UPDATE "user_file" SET "size" = "size" + 1"#
    )
    #expect(values.map { $0.map(\.0).sorted() } == [[5, 10, 30], [5, 10, 30], [6, 11, 31]])
    #expect(values[0].elementsEqual(values[1], by: ==))

    let compared = repository.observeSizesAndCounts().removingDuplicates { $0.elementsEqual($1, by: ==) }
    let distinct = try await Self.check(
      compared,
      deduplicates: true,
      on: db,
      change: #"UPDATE "user_file" SET "count" = "count" + 1"#
    )
    #expect(distinct.map { $0.map(\.1).sorted() } == [[1, 2, 3], [2, 3, 4]])
  }
}
