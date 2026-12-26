import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 3 part of `10-database-and-configuration.md` §11 (`13-roadmap.md` §2): the CRUD calls of
/// `StatementCacheTests`, of the `ReadWriteTests` case "Two instances, bodies on the actor" and of `IsolationTests`,
/// `find` inside a transaction of the caller, and the clauses of `OpenSequenceTests` that need a CRUD call. The
/// `Query` halves of the same cases are Phase 4.
@DatabaseActor
@Suite struct DatabaseWriteTests {
  // MARK: StatementCacheTests

  /// The keys one round of `crudRound` works with.
  struct Round: Sendable {
    var user: User
    var files: [File]
    var keep: UserFile
  }

  /// One round of every by-key and write entry point. Each round inserts and deletes its own rows, so a second
  /// round executes the same statement texts.
  private func crudRound(_ db: Database, _ fixed: Round) async throws {
    let user = try await db.insert(User.Draft(name: "round"))
    let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: fixed.files[0].id, size: 1, count: 2))
    let attributes = try await db.insert(contentsOf: [
      Attributes.Draft(userFileID: created.id, key: "a", value: "1"),
      Attributes.Draft(userFileID: created.id, key: "b", value: "2"),
    ])
    _ = try await db.insertIfAbsent(User.Draft(id: user.id, name: "again"))

    // `find` of a type without relationships, and the by-key reads that load relationships.
    _ = try await db.find(User.self, id: user.id)
    _ = try await db.exists(User.self, id: user.id)
    #expect(try await db.find(UserFile.self, id: created.id)?.attributes.count == 2)
    #expect(try await db.require(UserFile.self, id: fixed.keep.id).file == fixed.files[1])
    #expect(try await db.find(UserFile.self, ids: [created.id, fixed.keep.id]).count == 2)
    #expect(try await db.find(File.self, ids: fixed.files.map(\.id)).count == 2)

    var changed = created
    changed.size = 3
    _ = try await db.update(changed)
    _ = try await db.update(created.id) { $0.count = .set(4) }
    _ = try await db.update(created.id, UserFile.Patch())
    _ = try await db.upsert(changed)
    var entry = try await db.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "x"))
    entry = try await db.update(entry)
    entry = try await db.update(entry.id, expectedVersion: entry.revision) { $0.payload = .set([:]) }

    #expect(try await db.delete(Attributes.self, ids: attributes.map(\.id)) == 2)
    #expect(try await db.delete(created))
    #expect(try await db.delete(User.self, id: user.id))
    #expect(try await db.delete(entry))
  }

  /// `10` Requirement 6, §11 `StatementCacheTests`: after one round of `find`, `insert`, `update`, `delete` and a
  /// by-key read that loads relationships, a second identical round adds nothing to `prepares`. The relationship
  /// reads open a deferred transaction in both rounds; LoomCore's transaction statements are never cached and are
  /// not counted (`12` §3.15). (The `Query` fetch of the case is Phase 4.)
  @Test func aSecondIdenticalRoundOfCRUDAddsNothingToPrepares() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let files = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
    let keep = try await db.insert(UserFile.Draft(userID: user.id, fileID: files[1].id, size: 9, count: 9))
    let fixed = Round(user: user, files: files, keep: keep)

    let start = db.statementStatistics
    try await crudRound(db, fixed)
    let first = db.statementStatistics
    #expect(first.prepares > start.prepares)

    let (_, recording) = try await db.recordingExecutedSQL { try await crudRound(db, fixed) }
    let second = db.statementStatistics
    #expect(second.prepares == first.prepares)
    // Every statement of the second round came from the cache; the transaction statements are not statements of
    // the cache at all.
    let transactionStatements = SpSupport.transactionStatements(recording)
    #expect(transactionStatements.contains("BEGIN DEFERRED TRANSACTION"))
    #expect(transactionStatements.contains("BEGIN IMMEDIATE TRANSACTION"))
    #expect(second.cacheHits - first.cacheHits == recording.count - transactionStatements.count)

    try await crudRound(db, fixed)
    #expect(db.statementStatistics.prepares == first.prepares)
    #expect(try await Support.count("user", on: db) == 1)
    #expect(try await Support.count("user_file", on: db) == 1)
  }

  // MARK: ReadWriteTests

  /// `10` §6.9, §11 "Two instances, bodies on the actor": A and B, two `Database` instances on one WAL file, each
  /// run a `write {}` of 200 `db.insert` calls, started together with the default busy timeout. Neither body gives
  /// up the actor between `BEGIN` and `COMMIT`, so each finds the lock free and both commit.
  @Test func twoInstancesWithBodiesOnTheActorBothCommit() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let configuration = Support.configuration(Migrator(migrations: [], schema: Schema(tables: [User.self])))
    let a = try await Database.open(url: url, configuration: configuration)
    let b = try await Database.open(url: url, configuration: configuration)
    defer {
      a.close()
      b.close()
    }
    #expect(try await a.getJournalMode() == .wal)
    // The default busy timeout, 5 s: a body that lost the actor with its lock held would cost all of it.
    #expect(try await a.getBusyTimeout() == 5000)
    #expect(try await b.getBusyTimeout() == 5000)
    // The elapsed time below is mostly the wait for `DatabaseActor`, which every suite shares, so the bound must
    // not sit near the cost it is there to detect. The timeout is raised to 60 s: a body that lost the actor
    // with its lock held would cost all of it, and the bound is half of that.
    _ = try await a.setBusyTimeout(milliseconds: 60_000)
    _ = try await b.setBusyTimeout(milliseconds: 60_000)

    let clock = ContinuousClock()
    let start = clock.now
    let tasks = [("a", a), ("b", b)].map { label, db in
      Task {
        try await db.write { db in
          var keys: [User.ID] = []
          for number in 0..<200 {
            keys.append(try await db.insert(User.Draft(name: "\(label)\(number)")).id)
          }
          return keys
        }
      }
    }
    var keys: [User.ID] = []
    for task in tasks {
      keys += try await task.value
    }
    let elapsed = clock.now - start
    // Far less than the timeout: the measurement of `10` §6.9 is 2 ms; the bound leaves room for a loaded machine.
    #expect(elapsed < .seconds(30))
    #expect(Set(keys).count == 400)
    #expect(try await Support.count("user", on: a) == 400)
    #expect(try await Support.count("user", on: b) == 400)
    // Each instance reads the other's rows by key.
    #expect(try await a.find(User.self, ids: keys).count == 400)
    #expect(try await b.find(User.self, id: keys[0])?.name == "a0")
    #expect(try await a.find(User.self, id: keys[399])?.name == "b199")
  }

  /// `10` §6.4, §11 `ReadWriteTests`: `find` of a type with relationships inside `write {}`: a recording taken
  /// around the `find` alone holds no statement that starts with `BEGIN` or `SAVEPOINT`. The same inside `read {}`.
  @Test func findOfATypeWithRelationshipsInsideATransactionOpensNothing() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let id = rows.userFiles[0].id

    let (written, inWrite) = try await db.write { db in
      _ = try await db.insert(Attributes.Draft(userFileID: id, key: "size", value: "big"))
      return try await db.recordingExecutedSQL { try await db.find(UserFile.self, id: id) }
    }
    // The row the same transaction wrote is there.
    #expect(written?.attributes.map(\.key) == ["color", "shape", "size"])
    #expect(written?.file == rows.files[0])
    let (read, inRead) = try await db.read { db in
      try await db.recordingExecutedSQL { try await db.require(UserFile.self, id: id) }
    }
    #expect(read == written)
    for recording in [inWrite, inRead] {
      #expect(recording.count == 3)
      #expect(recording.first == UserFile.selectByIDSQL)
      #expect(recording.allSatisfy { !$0.hasPrefix("BEGIN") && !$0.hasPrefix("SAVEPOINT") })
      #expect(SpSupport.transactionStatements(recording).isEmpty)
    }

    // Outside, the same call is its own deferred transaction.
    let (_, alone) = try await db.recordingExecutedSQL { try await db.find(UserFile.self, id: id) }
    #expect(alone.first == "BEGIN DEFERRED TRANSACTION")
    #expect(alone.last == "COMMIT TRANSACTION")
    #expect(alone.count == 5)

    // Row writes inside `write {}` join it; `insert(contentsOf:)` and a several-chunk `delete(ids:)` nest a
    // savepoint (§6.4).
    let (_, nested) = try await db.write { db in
      try await db.recordingExecutedSQL {
        let user = try await db.insert(User.Draft(name: "inner"))
        _ = try await db.update(user.id) { $0.name = .set("renamed") }
        _ = try await db.delete(user)
        _ = try await db.insert(contentsOf: [User.Draft(name: "x"), User.Draft(name: "y")])
      }
    }
    #expect(nested.allSatisfy { !$0.hasPrefix("BEGIN") })
    #expect(nested.filter { $0.hasPrefix("SAVEPOINT ") }.count == 1)
    #expect(nested.filter { $0.hasPrefix("RELEASE SAVEPOINT ") }.count == 1)
    #expect(nested.prefix(3).allSatisfy { !$0.hasPrefix("SAVEPOINT") })
  }

  // MARK: OpenSequenceTests

  /// `10` Requirement 2, §11 `OpenSequenceTests`: no change tracking after `open`, a migration and CRUD calls.
  @Test func noChangeTrackingAfterOpenAMigrationAndCRUDCalls() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let fresh = try await Database.open(url: url, configuration: Support.configuration(Support.release1Migrator()))
    #expect(fresh.isChangeTrackingInstalled == false)
    let user = try await fresh.insert(User.Draft(name: "ada"))
    #expect(fresh.isChangeTrackingInstalled == false)
    fresh.close()

    // An open that applies two migrations, then every kind of CRUD call.
    let db = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    defer { db.close() }
    #expect(try await Support.log(db).count == 3)
    #expect(db.isChangeTrackingInstalled == false)
    let file = try await db.insert(File.Draft(path: "/a"))
    let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
    let attributes = try await db.insert(contentsOf: [Attributes.Draft(userFileID: created.id, key: "k", value: "v")])
    _ = try await db.insertIfAbsent(User.Draft(id: user.id, name: "again"))
    _ = try await db.update(created.id) { $0.size = .set(2) }
    _ = try await db.update(created)
    _ = try await db.upsert(created)
    #expect(try await db.find(UserFile.self, id: created.id)?.attributes == attributes)
    #expect(try await db.find(UserFile.self, ids: [created.id]).count == 1)
    #expect(try await db.require(User.self, id: user.id) == user)
    #expect(try await db.exists(File.self, id: file.id))
    try await db.write { db in
      _ = try await db.delete(Attributes.self, ids: attributes.map(\.id))
      _ = try await db.delete(created)
    }
    #expect(db.isChangeTrackingInstalled == false)
    // The configuration is the only service a managed database has, and it tracks nothing.
    #expect(db.service(ConfigurationService.self) != nil)
  }

  /// `10` §6.1 "Databases opened without Loom", §11 `OpenSequenceTests` (overload resolution): the first ORM
  /// statement on a database opened without a configuration logs the DEBUG warning, once per database; a database
  /// `open(…configuration:)` returned logs none.
  @Test func theFirstORMStatementOnALoomCoreDatabaseWarnsOnce() async throws {
    let text =
      "database opened without DatabaseConfiguration: "
      + "foreign keys, journal mode and migrations are not managed by Loom"
    let plain = try Database.openInMemory()
    let other = try Database.openInMemory()
    defer {
      plain.close()
      other.close()
    }
    for db in [plain, other] {
      try await db.exec(raw: try User.schema.createTableSQL())
    }
    #expect(plain.configuration == nil)

    // Raw statements are LoomCore's own business.
    let (_, raw) = try await Support.recordingWarnings {
      try await plain.exec(raw: #"INSERT INTO "user" ("name") VALUES ('raw')"#)
      return try await Support.count("user", on: plain)
    }
    #expect(raw.isEmpty)

    let (user, first) = try await Support.recordingWarnings { try await plain.insert(User.Draft(name: "ada")) }
    let (_, later) = try await Support.recordingWarnings {
      _ = try await plain.find(User.self, id: user.id)
      _ = try await plain.exists(User.self, id: user.id)
      _ = try await plain.update(user.id) { $0.name = .set("grace") }
      _ = try await plain.find(User.self, ids: [user.id])
      _ = try await plain.insert(contentsOf: [User.Draft(name: "x")])
      return try await plain.delete(User.self, id: user.id)
    }
    // A second database warns for itself, and a read is an ORM statement as well.
    let (_, second) = try await Support.recordingWarnings { try await other.find(User.self, id: 1) }
    let (_, secondLater) = try await Support.recordingWarnings { try await other.insert(User.Draft(name: "bob")) }

    let managed = try await Support.memory(Migrator(migrations: [], schema: Schema(tables: [User.self])))
    defer { managed.close() }
    let (_, none) = try await Support.recordingWarnings {
      let user = try await managed.insert(User.Draft(name: "ada"))
      return try await managed.find(User.self, id: user.id)
    }
    // Without a migrator, with a configuration: managed as well.
    let configured = try await Support.memory()
    defer { configured.close() }
    try await configured.exec(raw: try User.schema.createTableSQL())
    let (_, alsoNone) = try await Support.recordingWarnings { try await configured.insert(User.Draft(name: "ada")) }

    #if DEBUG
    #expect(first == [text])
    #expect(second == [text])
    #else
    #expect(first.isEmpty && second.isEmpty)
    #endif
    #expect(later.isEmpty)
    #expect(secondLater.isEmpty)
    #expect(none.isEmpty)
    #expect(alsoNone.isEmpty)
    // The warning changes nothing a caller can see: still no configuration, and nothing is tracked.
    #expect(plain.configuration == nil)
    #expect(plain.isChangeTrackingInstalled == false)
    #expect(try await plain.getForeignKeys() == false)
  }

  // MARK: IsolationTests

  /// `10` §6.7, §11 `IsolationTests` (Requirements 7 and 19): the functions below this suite compile in Swift 6
  /// language mode; each calls `db.find` and the write entry points from its own isolation and uses the results
  /// after the call.
  @Test func crudFromNoActorTheMainActorAndTheDatabaseActor() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let fromNoActor = try await spUseCRUDFromNoActor(db)
    #expect(fromNoActor.found.id == fromNoActor.patched.id)
    #expect(fromNoActor.patched.size == 14 && fromNoActor.patched.count == 4)
    #expect(fromNoActor.found.size == 14 && fromNoActor.found.attributes.map(\.key) == ["k"])
    #expect(fromNoActor.fileOfFound?.path == "/nonisolated")
    #expect(fromNoActor.listed == 2)
    #expect(fromNoActor.deleted == 2)

    let fromMain = try await spUseCRUDFromTheMainActor(db)
    #expect(fromMain.patched.size == 7 + 3)
    #expect(fromMain.fileOfFound?.path == "/main")
    #expect(fromMain.listed == 1)
    #expect(fromMain.deleted == 1)

    let fromDatabaseActor = try await spUseCRUDFromTheDatabaseActor(db)
    #expect(fromDatabaseActor.patched.size == 5)
    #expect(fromDatabaseActor.listed == 1)
    #expect(fromDatabaseActor.deleted == 1)
    #expect(try await Support.count("user_file", on: db) == 0)
  }
}

// MARK: - IsolationTests: the compile-time half

/// What the functions below bring back to the test: rows and counts, all `Sendable`.
struct SpCRUDResult: Sendable {
  var patched: UserFile
  var found: UserFile
  var fileOfFound: File?
  var listed: Int
  var deleted: Int
}

private func spRequireSendable<T: Sendable>(_ value: T) -> T { value }

/// A nonisolated `async` function awaits `db.find`, `db.write {}` and the write entry points and uses their results
/// after each call (`10` §6.7 rules 1 and 2). Every value crosses to `DatabaseActor` and back.
nonisolated private func spUseCRUDFromNoActor(_ db: Database) async throws -> SpCRUDResult {
  let user = spRequireSendable(try await db.insert(User.Draft(name: "nonisolated")))
  let file = try await db.insert(File.Draft(path: "/nonisolated"))
  // A draft and a patch are values built here, on no actor.
  let draft = UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1)
  let created = try await db.write { db in
    let created = try await db.insert(draft)
    _ = try await db.insert(Attributes.Draft(userFileID: created.id, key: "k", value: "v"))
    return created
  }
  let second = try await db.insert(contentsOf: [UserFile.Draft(userID: user.id, fileID: file.id, size: 2, count: 2)])

  // The patch closure runs here, synchronously, and may capture what is not `Sendable`.
  let unsendable = SpUnsendable(value: 13)
  var patch = UserFile.Patch()
  patch.count = .set(3)
  _ = try await db.update(created.id, patch)
  let patched = try await db.update(created.id) { $0.size = .set(unsendable.value + 1) }
  var row = patched
  row.count = 4
  let updated = try await db.update(row)
  _ = try await db.upsert(updated)
  _ = try await db.insertIfAbsent(draft)

  let found = try await db.require(UserFile.self, id: created.id)
  let optional = try await db.find(UserFile.self, id: created.id)
  let exists = try await db.exists(UserFile.self, id: created.id)
  let ids: Set<UserFile.ID> = [created.id, second[0].id]
  let listed = try await db.find(UserFile.self, ids: ids)
  let inRead = try await db.read { db in try await db.find(UserFile.self, ids: ids).count }
  precondition(exists && inRead == listed.count && optional?.id == found.id)

  _ = try await db.delete(Attributes.self, ids: found.attributes.map(\.id))
  let deletedOne = try await db.delete(found)
  let deletedOther = try await db.delete(UserFile.self, id: second[0].id)
  return SpCRUDResult(
    patched: updated,
    found: spRequireSendable(found),
    fileOfFound: found.file,
    listed: listed.count,
    deleted: (deletedOne ? 1 : 0) + (deletedOther ? 1 : 0)
  )
}

/// Not `Sendable`: the patch closure may read it because it never leaves the caller's isolation.
final class SpUnsendable {
  var value: Int
  init(value: Int) { self.value = value }
}

/// State of the main actor that a patch closure reads.
@MainActor
final class SpMainModel {
  var size = 7
}

/// A `@MainActor` function awaits the same calls; the patch closure runs on the main actor (`04` §6.14).
@MainActor
private func spUseCRUDFromTheMainActor(_ db: Database) async throws -> SpCRUDResult {
  let model = SpMainModel()
  let box = SpUnsendable(value: 3)
  let user = try await db.insert(User.Draft(name: "main"))
  let file = try await db.insert(File.Draft(path: "/main"))
  let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
  let patched = try await db.update(created.id) {
    MainActor.assertIsolated()
    $0.size = .set(model.size + box.value)
  }
  let typed = try await db.update(UserFile.self, id: created.id) {
    MainActor.assertIsolated()
    $0.count = .set(model.size)
  }
  let found = try await db.require(UserFile.self, id: created.id)
  let listed = try await db.find(UserFile.self, ids: [created.id])
  let deleted = try await db.delete(UserFile.self, ids: [created.id, UserFile.ID()])
  model.size = typed.count
  return SpCRUDResult(patched: patched, found: found, fileOfFound: found.file, listed: listed.count, deleted: deleted)
}

/// A function on `DatabaseActor` calls the same entry points without leaving the actor between them.
@DatabaseActor
private func spUseCRUDFromTheDatabaseActor(_ db: Database) async throws -> SpCRUDResult {
  let box = SpUnsendable(value: 5)
  let user = try await db.insert(User.Draft(name: "actor"))
  let file = try await db.insert(File.Draft(path: "/actor"))
  let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
  let patched = try await db.update(created.id) {
    DatabaseActor.assertIsolated()
    $0.size = .set(box.value)
  }
  let found = try await db.require(UserFile.self, id: created.id)
  let listed = try await db.find(UserFile.self, ids: [created.id])
  let deleted = try await db.delete(UserFile.self, ids: [created.id])
  return SpCRUDResult(patched: patched, found: found, fileOfFound: found.file, listed: listed.count, deleted: deleted)
}
