import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveRegistryTests`: `live(row)`, `live(rows)` and `live(T.self, ids:)` (§6.1 rules 3
/// and 4, Requirement 14).
///
/// The first by-id fetch of a database also reads the table list (`07` §6.13 rule 53). Each test that records
/// statements makes one object live by id first, so that read is over.
extension LiveRegistryTests {
  // MARK: live(row)

  /// The row form runs no statement in the calling task, returns its own seed unverified, and is followed by one
  /// verification pass of one iteration.
  @Test func seedingRunsNoStatementInTheCallingTaskAndIsVerifiedByOnePass() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)
    let anchor = try #require(try await db.live(User.self, id: users[0].id))
    let iterations = await LiveSupport.iterationCount(db)
    let passes = await LiveSupport.passCount(db)

    let seeded = LrBox<User.Live>()
    let own = LrBox<[String]>()
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      let (live, statements) = try await db.recordingExecutedSQL { try await db.live(users[1]) }
      seeded.set(live)
      own.set(statements)
    }
    let live = try #require(seeded.value)
    #expect(own.value == [])
    #expect(recording == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(1), "COMMIT TRANSACTION"])
    #expect(await LiveSupport.iterationCount(db) - iterations == 1)
    #expect(await LiveSupport.passCount(db) - passes == 1)
    #expect(live.value == users[1])
    #expect(!live.isDeleted)
    #expect(await LrSupport.isVerified(User.self, id: users[1].id, on: db) == true)
    #expect(try await db.live(User.self, id: users[1].id) === live)
    #expect(anchor.value == users[0])
    await db.close()
  }

  /// The caller gets its own seed while the entry is still unverified and dirty: the pass is held before its
  /// transaction, and the call returns all the same.
  @Test func seedIsReturnedBeforeItsVerification() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    _ = try await db.live(User.self, id: users[0].id)
    var stale = users[1]
    stale.name = "stale"

    let gate = ObservationTestGate.install(.liveIteration, on: db)
    let live = try await db.live(stale)
    await gate.arrived()
    #expect(live.name == "stale")
    #expect(await LrSupport.isVerified(User.self, id: stale.id, on: db) == false)
    #expect(await LrSupport.isDirty(User.self, id: stale.id, on: db))
    #expect(await LrSupport.isRefreshing(db) == true)
    gate.open()
    await LiveSupport.idle(db)
    #expect(live.name == "u1")
    #expect(await LrSupport.isVerified(User.self, id: stale.id, on: db) == true)
    #expect(await LrSupport.isDirty(User.self, id: stale.id, on: db) == false)
    await db.close()
  }

  @Test func staleSeedIsCorrected() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(1, files: 1, on: db)
    let attribute = try await db.insert(Attributes.Draft(userFileID: rows.userFiles[0].id, key: "k", value: "v"))

    // A row as an insert returns it: stale columns and no relationships.
    var stale = rows.userFiles[0]
    stale.size = 999
    stale.file = nil
    stale.attributes = []
    let live = try await db.live(stale)
    await LiveSupport.idle(db)
    #expect(live.size == 1)
    #expect(live.file == rows.files[0])
    #expect(live.attributes == [attribute])
    #expect(!live.isDeleted)
    #expect(await LrSupport.isVerified(UserFile.self, id: stale.id, on: db) == true)
    // The verification recorded the type's region: a relationship change reaches the object.
    #expect(await LrSupport.regionTables(UserFile.self, on: db) == ["user_file", "file", "attributes"])
    #expect(try await db.delete(Attributes.self, id: attribute.id))
    await LiveSupport.idle(db)
    #expect(live.attributes.isEmpty)
    await db.close()
  }

  @Test func seedOfADeletedRowBecomesDeleted() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)
    #expect(try await db.delete(User.self, id: users[1].id))

    let live = try await db.live(users[1])
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(live.value == users[1])

    // The collection form: one of three rows is gone.
    #expect(try await db.delete(User.self, id: users[2].id))
    let lives = try await db.live([users[0], users[2]])
    await LiveSupport.idle(db)
    #expect(lives.map(\.isDeleted) == [false, true])
    #expect(lives.map(\.value) == [users[0], users[2]])
    await db.close()
  }

  /// A registered instance is returned unchanged: the row is not applied to it and no pass follows.
  @Test func rowFormsReturnARegisteredInstanceUnchanged() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    var other = users[0]
    other.name = "not applied"

    let found = LrBox<[User.Live]>()
    let cost = try await LrSupport.refreshCost(
      of: { found.set([try await db.live(other)] + (try await db.live([other, other]))) },
      on: db
    )
    #expect(found.value?.count == 3)
    #expect(found.value?.allSatisfy { $0 === live } == true)
    #expect(cost.statements == 0 && cost.iterations == 0 && cost.passes == 0)
    #expect(live.name == "u0")
    await db.close()
  }

  // MARK: live(rows)

  /// Fifty rows are entered in one step and verified by one pass with one row statement, whose `IN` list is padded
  /// to 64.
  @Test func fiftyRowsAreVerifiedByOnePassWithOneRowStatement() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(50, files: 3, on: db)
    let anchor = try await LrSupport.insertUsers(1, on: db)
    _ = try await db.live(User.self, id: anchor[0].id)
    let iterations = await LiveSupport.iterationCount(db)

    let created = LrBox<[UserFile.Live]>()
    let own = LrBox<[String]>()
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      let (lives, statements) = try await db.recordingExecutedSQL { try await db.live(rows.userFiles) }
      created.set(lives)
      own.set(statements)
    }
    let lives = try #require(created.value)
    #expect(own.value == [])
    #expect(lives.map(\.id) == rows.userFiles.map(\.id))
    #expect(lives.map(\.value) == rows.userFiles)
    // Fifty ids padded to 64; three files padded to four.
    #expect(recording == LrSupport.userFilePass(userFiles: 64, files: 4))
    #expect(LrSupport.count("BEGIN DEFERRED TRANSACTION", in: recording) == 1)
    #expect(LrSupport.count("COMMIT TRANSACTION", in: recording) == 1)
    let rowStatements = LrSupport.selects(from: "user_file", in: recording)
    #expect(rowStatements.count == 1)
    #expect(SpSupport.placeholders(rowStatements.first ?? "") == 64)
    #expect(await LiveSupport.iterationCount(db) - iterations == 1)
    for row in rows.userFiles {
      #expect(await LrSupport.isVerified(UserFile.self, id: row.id, on: db) == true)
    }
    await db.close()
  }

  /// With 20 of the 50 registered, the row statement asks for the other 30 (a list of 32), and the 20 come back as
  /// the same instances.
  @Test func fiftyRowsWithTwentyRegisteredFetchThirty() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(50, files: 3, on: db)
    let registered = try await db.live(UserFile.self, ids: rows.userFiles.prefix(20).map(\.id))
    #expect(registered.count == 20)
    await LiveSupport.idle(db)

    // Stale seeds for all fifty: the registered objects must not take them.
    let seeds = rows.userFiles.map { row -> UserFile in
      var seed = row
      seed.count = 500
      return seed
    }
    let created = LrBox<[UserFile.Live]>()
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      created.set(try await db.live(seeds))
    }
    let lives = try #require(created.value)
    #expect(lives.count == 50)
    #expect(recording == LrSupport.userFilePass(userFiles: 32, files: 4))
    let rowStatements = LrSupport.selects(from: "user_file", in: recording)
    #expect(rowStatements.count == 1)
    #expect(SpSupport.placeholders(rowStatements.first ?? "") == 32)
    for index in 0..<20 {
      #expect(lives[index] === registered[index])
    }
    #expect(lives.map(\.id) == rows.userFiles.map(\.id))
    #expect(lives.map(\.value) == rows.userFiles)
    await db.close()
  }

  /// A key that occurs twice yields one object at both positions, seeded from its first row.
  @Test func repeatedKeyYieldsOneObjectAtBothPositions() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let registered = try #require(try await db.live(User.self, id: users[1].id))
    var first = users[0]
    first.name = "first"
    var second = users[0]
    second.name = "second"

    let gate = ObservationTestGate.install(.liveIteration, on: db)
    let lives = try await db.live([first, users[1], second])
    await gate.arrived()
    #expect(lives.count == 3)
    #expect(lives[0] === lives[2])
    #expect(lives[1] === registered)
    #expect(lives.map(\.id) == [users[0].id, users[1].id, users[0].id])
    // Seeded from the first row with that key.
    #expect(lives[0].name == "first")
    #expect(await LrSupport.entryCount(User.self, on: db) == 2)

    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      gate.open()
    }
    // One id is dirty: the repeated key is fetched once.
    #expect(recording == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(1), "COMMIT TRANSACTION"])
    #expect(lives[0].name == "u0")

    // The id form: the same object at both positions as well.
    let byID = try await db.live(User.self, ids: [users[0].id, users[0].id])
    #expect(byID.count == 2)
    #expect(byID[0] === lives[0] && byID[1] === lives[0])
    await db.close()
  }

  /// An empty collection runs nothing and starts no pass; it does not create the registry either.
  @Test func emptyCollectionsRunNothing() async throws {
    let db = try await ObsSupport.open()
    let empty = try await db.live([User]())
    let emptyIDs = try await db.live(User.self, ids: [User.ID]())
    #expect(empty.isEmpty && emptyIDs.isEmpty)
    #expect(await LrSupport.hasNoLiveServices(db))

    // With a registry: no statement, no pass.
    let users = try await LrSupport.insertUsers(1, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let results = LrBox<Int>()
    let own = LrBox<[String]>()
    let passes = await LiveSupport.passCount(db)
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      let (count, statements) = try await db.recordingExecutedSQL {
        try await db.live([User]()).count + db.live(User.self, ids: [User.ID]()).count
      }
      results.set(count)
      own.set(statements)
    }
    #expect(results.value == 0)
    #expect(own.value == [])
    #expect(recording == [])
    #expect(await LiveSupport.passCount(db) == passes)
    #expect(await LrSupport.isRefreshing(db) == false)
    #expect(live.value == users[0])
    await db.close()
  }

  /// Single calls in a loop are not batched, and they cost at most one iteration each. The upper bound is asserted,
  /// not the alternation of §6.1 rule 3.
  @Test func fiftySingleSeedsCostAtMostFiftyIterations() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(50, files: 3, on: db)
    let anchor = try await LrSupport.insertUsers(1, on: db)
    _ = try await db.live(User.self, id: anchor[0].id)
    let iterations = await LiveSupport.iterationCount(db)
    let seeds = rows.userFiles.map { row -> UserFile in
      var seed = row
      seed.size = -1
      return seed
    }

    let created = LrBox<[UserFile.Live]>()
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      var lives: [UserFile.Live] = []
      for seed in seeds {
        lives.append(try await db.live(seed))
      }
      created.set(lives)
    }
    let lives = try #require(created.value)
    let begins = LrSupport.count("BEGIN DEFERRED TRANSACTION", in: recording)
    #expect((1...50).contains(begins))
    #expect(LrSupport.count("COMMIT TRANSACTION", in: recording) == begins)
    #expect(await LiveSupport.iterationCount(db) - iterations == begins)
    // Every id was fetched once: the row statements bind fifty ids before padding, in lists of at least one.
    let rowStatements = LrSupport.selects(from: "user_file", in: recording)
    #expect(rowStatements.count == begins)
    #expect(rowStatements.reduce(0) { $0 + SpSupport.placeholders($1) } >= 50)

    #expect(lives.map(\.value) == rows.userFiles)
    for row in rows.userFiles {
      #expect(await LrSupport.isVerified(UserFile.self, id: row.id, on: db) == true)
    }
    // The same objects as the collection form returns, which has nothing left to do.
    let again = LrBox<[UserFile.Live]>()
    let cost = try await LrSupport.refreshCost(of: { again.set(try await db.live(rows.userFiles)) }, on: db)
    #expect(cost.statements == 0 && cost.iterations == 0)
    let same = try #require(again.value)
    #expect(same.count == 50)
    for index in 0..<50 {
      #expect(same[index] === lives[index])
    }
    await db.close()
  }

  // MARK: live(T.self, ids:)

  /// The id form fetches the ids without an object, in one statement, and keeps the input order.
  @Test func idFormFetchesOnlyUnregisteredIDsAndKeepsInputOrder() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(6, on: db)
    let ids = users.map(\.id)
    let registered = try await db.live(User.self, ids: [ids[2], ids[4]])
    #expect(registered.map(\.id) == [ids[2], ids[4]])

    // Registered, missing, new and repeated keys.
    let wanted: [User.ID] = [ids[5], ids[2], 99, ids[1], ids[4], ids[5], ids[0]]
    let created = LrBox<[User.Live]>()
    let own = LrBox<[String]>()
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      let (lives, statements) = try await db.recordingExecutedSQL { try await db.live(User.self, ids: wanted) }
      created.set(lives)
      own.set(statements)
    }
    let lives = try #require(created.value)
    // Four ids have no object: 5, 99, 1 and 0. The registered ones are not asked for.
    #expect(own.value == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(4), "COMMIT TRANSACTION"])
    // Fetched outside a transaction with no commit in between: no pass follows.
    #expect(recording == own.value)
    #expect(lives.map(\.id) == [ids[5], ids[2], ids[1], ids[4], ids[5], ids[0]])
    #expect(lives.map(\.value) == [users[5], users[2], users[1], users[4], users[5], users[0]])
    #expect(lives[1] === registered[0] && lives[3] === registered[1])
    #expect(lives[0] === lives[4])
    #expect(await LrSupport.entryCount(User.self, on: db) == 5)
    for id in [ids[5], ids[1], ids[0]] {
      #expect(await LrSupport.isVerified(User.self, id: id, on: db) == true)
      #expect(await LrSupport.isDirty(User.self, id: id, on: db) == false)
    }

    // A second call asks for the one id that still has no object, the missing row.
    let again = LrBox<[User.Live]>()
    let (_, missing) = try await db.recordingExecutedSQL { again.set(try await db.live(User.self, ids: wanted)) }
    #expect(missing == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(1), "COMMIT TRANSACTION"])
    #expect(again.value?.count == 6)
    // Everything registered: no statement at all.
    let known = [ids[5], ids[2], ids[1], ids[4], ids[0]]
    let (_, none) = try await db.recordingExecutedSQL { again.set(try await db.live(User.self, ids: known)) }
    #expect(none == [])
    #expect(again.value?.map(\.id) == known)
    await db.close()
  }

  /// A fixed number of statements whatever the size: 600 ids are one transaction with two row statements.
  @Test func idFormIsOneTransactionForManyIDs() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(600, on: db)
    let created = LrBox<[User.Live]>()
    _ = try await db.live(User.self, id: users[0].id)
    let (_, recording) = try await db.recordingExecutedSQL {
      created.set(try await db.live(User.self, ids: users.map(\.id)))
    }
    #expect(
      recording == [
        "BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(500), SpSupport.userSelect(128), "COMMIT TRANSACTION",
      ]
    )
    #expect(created.value?.map(\.value) == users)
    await db.close()
  }
}

/// A value any isolation can set and read.
final class LrBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func set(_ value: Value) { lock.withLock { stored = value } }
  var value: Value? { lock.withLock { stored } }
}
