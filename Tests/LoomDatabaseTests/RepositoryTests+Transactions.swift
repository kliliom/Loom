import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// `06-repositories.md` §11: custom methods and transactions (§6.2 rule 3), and the closed database
// (§6.4 rule 9).

extension RepositoryTests {
  /// A custom method using `database.write`, called inside an outer `write`, opens a savepoint and
  /// no second transaction.
  @Test func customWriteInsideAnOuterWriteOpensASavepoint() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let target = rows.userFiles[1].id
    let draft = Attributes.Draft(userFileID: target, key: "owner", value: "ada")

    let (attribute, statements) = try await db.recordingExecutedSQL {
      try await db.write { _ in try await repository.attach(draft, to: target) }
    }
    #expect(attribute.key == "owner")
    #expect(try await repository.find(target)?.attributes == [attribute])

    // LoomCore's own statements, with their exact texts; the savepoint is matched by its prefix
    // because its name is LoomCore's.
    let own = statements.filter { RpSupport.work([$0]).isEmpty }
    try #require(own.count == 4, "recorded \(statements)")
    #expect(own[0] == "BEGIN IMMEDIATE TRANSACTION")
    #expect(own[1].hasPrefix("SAVEPOINT "))
    #expect(own[2] == "RELEASE " + own[1])
    #expect(own[3] == "COMMIT TRANSACTION")
    #expect(statements.filter { $0.hasPrefix("BEGIN") } == ["BEGIN IMMEDIATE TRANSACTION"])

    // The method's work is inside the savepoint, and the transaction holds nothing else.
    try #require(statements.count >= 6, "recorded \(statements)")
    #expect(statements[0] == own[0])
    #expect(statements[1] == own[1])
    #expect(statements[2] == UserFile.existsByIDSQL)
    #expect(statements[3] == Attributes.insertSQL)
    #expect(statements[statements.count - 2] == own[2])
    #expect(statements[statements.count - 1] == own[3])

    // Called on its own, the same method is one transaction and no savepoint.
    let (_, alone) = try await db.recordingExecutedSQL {
      try await repository.attach(Attributes.Draft(userFileID: target, key: "second", value: "x"), to: target)
    }
    #expect(alone.first == "BEGIN IMMEDIATE TRANSACTION")
    #expect(alone.last == "COMMIT TRANSACTION")
    #expect(alone.filter { RpSupport.work([$0]).isEmpty }.count == 2)

    // Its error comes through the outer `write`, which rolls back.
    let unknown = UserFile.ID()
    await #expect(throws: LoomORMError.notFound(entity: "user_file", id: "\(unknown)")) {
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "carol"))
        _ = try await repository.attach(Attributes.Draft(userFileID: unknown, key: "k", value: "v"), to: unknown)
      }
    }
    #expect(try await RpUserRepository(database: db).count() == 2)
    #expect(try await RpAttributesRepository(database: db).count() == 4)
    await db.close()
  }

  /// `self.find` inside `database.write` sees the uncommitted row.
  @Test func findInsideWriteSeesTheUncommittedRow() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let draft = UserFile.Draft(userID: rows.ada.id, fileID: rows.files[1].id, size: 77, count: 1)

    // Rolled back: `find` returned the row, and the row was never committed.
    let rolledBack = await #expect(throws: RpRolledBack.self) {
      _ = try await repository.insertAndFind(draft, rollBack: true)
    }
    let uncommitted = try #require(rolledBack?.found)
    #expect(uncommitted.size == 77)
    #expect(uncommitted.file == rows.files[1])
    #expect(try await repository.find(uncommitted.id) == nil)
    #expect(try await repository.count() == 3)

    // Committed: `find` joined the transaction of `database.write`; it opened nothing itself.
    let (found, statements) = try await db.recordingExecutedSQL { try await repository.insertAndFind(draft) }
    let row = try #require(found)
    #expect(row.size == 77)
    #expect(try await repository.find(row.id) == row)
    #expect(statements.first == "BEGIN IMMEDIATE TRANSACTION")
    #expect(statements.last == "COMMIT TRANSACTION")
    #expect(statements.filter { RpSupport.work([$0]).isEmpty }.count == 2)

    // Another repository's method called from the body joins the transaction as well.
    let users = RpUserRepository(database: db)
    struct Failure: Error {}
    await #expect(throws: Failure.self) {
      try await db.write { _ in
        let carol = try await users.insert(User.Draft(name: "carol"))
        #expect(try await users.find(carol.id) == carol)
        #expect(try await users.count() == 3)
        throw Failure()
      }
    }
    #expect(try await users.count() == 2)
    await db.close()
  }

  /// `06` §6.4 rule 9.
  @MainActor
  @Test func afterClose() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let usages = RpFileUsageRepository(database: db)
    let id = rows.userFiles[0].id
    let draft = UserFile.Draft(userID: rows.ada.id, fileID: rows.files[0].id, size: 1, count: 1)

    let running = Collector(repository.observeAll())
    try await running.values(atLeast: 1)
    let runningByID = Collector(repository.observe(id))
    try await runningByID.values(atLeast: 1)
    let live = try #require(try await repository.live(id))
    #expect(live.size == 10)

    await db.close()

    // An observation that was running ends normally.
    try await running.end()
    #expect(running.error == nil)
    #expect(running.count == 1)
    try await runningByID.end()
    #expect(runningByID.error == nil)

    // Every call that reaches the database throws.
    await rpExpectClosed("find") { _ = try await repository.find(id) }
    await rpExpectClosed("count") { _ = try await repository.count() }
    await rpExpectClosed("insert") { _ = try await repository.insert(draft) }
    await rpExpectClosed("live(id)") { _ = try await repository.live(id) }
    await rpExpectClosed("all().fetch()") { _ = try await repository.all().fetch() }
    await rpExpectClosed("fetchAll") { _ = try await repository.fetchAll() }
    await rpExpectClosed("require") { _ = try await repository.require(id) }
    await rpExpectClosed("exists") { _ = try await repository.exists(id) }
    await rpExpectClosed("find(ids:)") { _ = try await repository.find(ids: [id]) }
    await rpExpectClosed("live(ids:)") { _ = try await repository.live(ids: [id]) }
    await rpExpectClosed("insert(contentsOf:)") { _ = try await repository.insert(contentsOf: [draft]) }
    await rpExpectClosed("insertIfAbsent") { _ = try await repository.insertIfAbsent(draft) }
    await rpExpectClosed("update(row)") { _ = try await repository.update(rows.userFiles[0]) }
    await rpExpectClosed("update(id) {}") { _ = try await repository.update(id) { $0.size = .set(2) } }
    await rpExpectClosed("upsert") { _ = try await repository.upsert(rows.userFiles[0]) }
    await rpExpectClosed("save") { _ = try await repository.save(rows.userFiles[0]) }
    await rpExpectClosed("delete(id)") { _ = try await repository.delete(id) }
    await rpExpectClosed("delete(ids:)") { _ = try await repository.delete(ids: [id]) }
    await rpExpectClosed("deleteAll") { _ = try await repository.deleteAll() }
    await rpExpectClosed("a custom method") { _ = try await repository.large(minSize: 0) }
    await rpExpectClosed("find on a view") { _ = try await usages.find(rows.files[0].id) }
    await rpExpectClosed("live(id) on a view") { _ = try await usages.live(rows.files[0].id) }

    // A call that issues no statement returns as before.
    #expect(try await repository.find(ids: [UserFile.ID]()) == [])
    #expect(try await repository.find(ids: Set<UserFile.ID>()) == [])
    #expect(try await repository.delete(ids: [UserFile.ID]()) == 0)

    // The synchronous members build values and do not throw.
    let query = repository.all()
    #expect(query.database === db)
    let all = repository.observeAll()
    let byID = repository.observe(id)
    let byQuery = repository.observe(query.select(\.size))

    // An observation started after `close()` ends without a value and without an error.
    var iterator = all.makeAsyncIterator()
    #expect(try await iterator.next() == nil)
    #expect(try await iterator.next() == nil)
    let lateByID = Collector(byID)
    try await lateByID.end()
    #expect(lateByID.values.isEmpty)
    #expect(lateByID.error == nil)
    let lateByQuery = Collector(byQuery)
    try await lateByQuery.end()
    #expect(lateByQuery.values.isEmpty)
    #expect(lateByQuery.error == nil)

    // A live object obtained earlier keeps its last value.
    #expect(live.value == rows.userFiles[0])
    #expect(live.size == 10)
    #expect(!live.isDeleted)
  }
}
