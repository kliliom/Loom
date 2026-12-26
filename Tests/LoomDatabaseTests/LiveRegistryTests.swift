import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveRegistryTests`, on the migrated running example in memory. This file holds the
/// support and the cases about identity and lifetime (§6.2); the other files of the suite hold refresh on commit
/// (`+Refresh`), seeding and the collection forms (`+Seeding`), races and `close()` (`+Races`) and the end of a pass
/// (`+PassEnd`).
///
/// The tests run on `MainActor`, where a `Live` object is read. What has to be one step on `DatabaseActor` is a
/// function of `LrSupport`.
@MainActor
@Suite struct LiveRegistryTests {
  // MARK: Identity (§6.2 rule 6, Requirement 2)

  @Test func repeatedRequestsReturnTheSameInstance() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)

    let live = try #require(try await db.live(User.self, id: users[0].id))
    #expect(live.value == users[0])
    #expect(live.id == users[0].id)
    #expect(live.database === db)
    #expect(try await db.live(User.self, id: users[0].id) === live)
    // Every form resolves to the same entry.
    #expect(try await db.live(users[0]) === live)
    #expect(try await db.live([users[0]]).first === live)
    #expect(try await db.live(User.self, ids: [users[0].id]).first === live)
    // Another key is another object; a missing row is `nil`.
    let other = try #require(try await db.live(User.self, id: users[1].id))
    #expect(other !== live)
    #expect(try await db.live(User.self, id: 999) == nil)
    #expect(await LrSupport.entryCount(User.self, on: db) == 2)
    await db.close()
  }

  /// §6.2 rule 6: two record types are two type states, each with its own objects.
  @Test func typesHaveSeparateObjects() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(1, files: 1, on: db)
    let user = try #require(try await db.live(User.self, id: rows.user.id))
    let file = try #require(try await db.live(File.self, id: rows.files[0].id))
    let userFile = try #require(try await db.live(UserFile.self, id: rows.userFiles[0].id))
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)
    #expect(await LrSupport.entryCount(File.self, on: db) == 1)
    #expect(await LrSupport.entryCount(UserFile.self, on: db) == 1)
    #expect(user.name == "owner" && file.path == "/f0" && userFile.file == file.value)
    await db.close()
  }

  // MARK: Composite ids (§6.2 rule 6)

  @Test func compositeIDs() async throws {
    let db = try await SpSupport.open()
    let memberships = try await SpSupport.insertMemberships(3, on: db)
    let ids = memberships.map(\.id)

    let live = try #require(try await db.live(Membership.self, id: ids[0]))
    #expect(live.value == memberships[0])
    #expect(try await db.live(Membership.self, id: ids[0]) === live)
    #expect(try await db.live(Membership.self, id: Membership.ID(userID: 99, groupID: ids[0].groupID)) == nil)

    let all = try await db.live(Membership.self, ids: [ids[2], ids[0], ids[1]])
    #expect(all.map(\.id) == [ids[2], ids[0], ids[1]])
    #expect(all[1] === live)

    // A composite key is refreshed at table level (§6.8): one fetch over the three live keys.
    let role = "owner-\(UUID().uuidString)"
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      _ = try await db.update(Membership.self, id: ids[0]) { $0.role = .set(role) }
    }
    #expect(live.role == role)
    #expect(all[0].value == memberships[2] && all[2].value == memberships[1])
    let passes = LrSupport.deferredTransactions(in: recording)
    #expect(passes.count == 1)
    #expect(passes.first?.count == 3)
    let select = passes.first?.dropFirst().first ?? ""
    #expect(select.contains(#"("membership"."user_id", "membership"."group_id") IN (VALUES"#))
    // Three keys of two columns, padded to four.
    #expect(SpSupport.placeholders(select) == 8)

    #expect(try await db.delete(Membership.self, id: ids[0]))
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(live.role == role)
    #expect(!all[0].isDeleted && !all[2].isDeleted)

    // Revival with the same composite key.
    _ = try await db.insert(Membership(userID: ids[0].userID, groupID: ids[0].groupID, role: "again"))
    await LiveSupport.idle(db)
    #expect(!live.isDeleted)
    #expect(live.role == "again")
    await db.close()
  }

  // MARK: Lifetime (§6.2 rules 7 and 8, Requirement 8)

  /// The registry holds its objects weakly: the object goes away with its last reference, and the next request
  /// builds a new one from a fresh fetch.
  @Test func releasedObjectIsReplacedByANewInstance() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let id = users[0].id

    let first = try await LrSupport.liveAndRelease(User.self, id: id, on: db)
    await LiveSupport.idle(db)
    #expect(first.object == nil)
    // The dead entry costs one slot until something walks it.
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)

    // Nothing is fetched while no object is alive: the commit marks an id whose object is gone.
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      _ = try await db.update(User.self, id: id) { $0.name = .set("renamed") }
    }
    #expect(LrSupport.deferredTransactions(in: recording).allSatisfy { $0.count == 2 })
    #expect(await LrSupport.entryCount(User.self, on: db) == 0)

    let second = try #require(try await db.live(User.self, id: id))
    // `first.object` is still `nil`, so this is not the instance that was released.
    #expect(first.object == nil)
    #expect(second.name == "renamed")
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)
    #expect(await LrSupport.isVerified(User.self, id: id, on: db) == true)
    await db.close()
  }

  /// §6.2 rule 8: a live object holds its database strongly, and the registry does not hold the object.
  @Test func databaseReferencedOnlyByALiveObjectStaysOpen() async throws {
    var held: User.Live?
    let database: LrWeak<Database>
    (held, database) = try await LrSupport.liveOnAnOtherwiseUnreferencedDatabase()
    #expect(database.object != nil)
    #expect(database.object === held?.database)

    // The database is open and its registry still refreshes the object.
    if let object = held {
      _ = try await object.database.update(User.self, id: object.id) { $0.name = .set("lovelace") }
      await LiveSupport.idle(object.database)
      #expect(object.name == "lovelace")
      #expect(try await object.database.from(User.self).fetchCount() == 1)
    }

    // No cycle: with the object gone nothing keeps the database.
    held = nil
    try await ObsSupport.eventually { database.object == nil }
  }

  // MARK: Dead entries (§6.2 rule 7)

  /// A dead entry stays until the registry walks its type: a refresh that takes every entry.
  @Test func deadEntriesArePurgedByARefreshOfTheWholeType() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(10, on: db)
    let kept = try #require(try await db.live(User.self, id: users[0].id))
    try await LrSupport.liveAndRelease(User.self, ids: users.dropFirst().map(\.id), on: db)
    await LiveSupport.idle(db)
    #expect(await LrSupport.entryCount(User.self, on: db) == 10)
    #expect(await LrSupport.rowIDCount(User.self, on: db) == 10)

    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      db.notifyChanges(in: User.self)
    }
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)
    #expect(await LrSupport.rowIDCount(User.self, on: db) == 1)
    // The fetch asks for the one id that is alive.
    #expect(recording == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(1), "COMMIT TRANSACTION"])
    #expect(kept.value == users[0])
    await db.close()
  }

  /// A commit that names the rowid of a dead entry removes it without a fetch.
  @Test func deadEntryMarkedByItsRowIDIsRemovedWithoutAFetch() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)
    let kept = try #require(try await db.live(User.self, id: users[0].id))
    try await LrSupport.liveAndRelease(User.self, ids: [users[1].id, users[2].id], on: db)
    await LiveSupport.idle(db)
    #expect(await LrSupport.entryCount(User.self, on: db) == 3)

    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      _ = try await db.update(User.self, id: users[1].id) { $0.name = .set("x") }
    }
    #expect(await LrSupport.entryCount(User.self, on: db) == 2)
    // The iteration found nothing to fetch: its transaction is empty.
    #expect(LrSupport.deferredTransactions(in: recording) == [["BEGIN DEFERRED TRANSACTION", "COMMIT TRANSACTION"]])
    #expect(await LrSupport.hasStrandedWork(db) == false)
    #expect(kept.value == users[0])
    await db.close()
  }

  /// `lookup` removes the dead entry it hits, and `isActive` walks every type.
  @Test func deadEntriesArePurgedByLookupAndByIsActive() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(6, on: db)
    let ids = users.map(\.id)
    try await LrSupport.liveAndRelease(User.self, ids: ids, on: db)
    await LiveSupport.idle(db)
    #expect(await LrSupport.entryCount(User.self, on: db) == 6)

    #expect(await LrSupport.lookupCount(User.self, ids: [ids[0], ids[1]], on: db) == 0)
    #expect(await LrSupport.entryCount(User.self, on: db) == 4)

    // A request for a key with a dead entry replaces the entry.
    let again = try #require(try await db.live(User.self, id: ids[2]))
    #expect(again.value == users[2])
    #expect(await LrSupport.entryCount(User.self, on: db) == 4)

    #expect(await LrSupport.isActive(db) == true)
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)
    #expect(await LrSupport.rowIDCount(User.self, on: db) == 1)
    await db.close()
  }

  /// `register` purges once the type's entry count has doubled since its last purge (sixteen at least).
  @Test func deadEntriesArePurgedByRegisterWhenTheCountHasDoubled() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(40, on: db)
    let ids = users.map(\.id)
    try await LrSupport.liveAndRelease(User.self, ids: Array(ids[0..<15]), on: db)
    await LiveSupport.idle(db)
    #expect(await LrSupport.entryCount(User.self, on: db) == 15)

    // The sixteenth entry reaches the threshold: the fifteen dead ones go.
    let sixteenth = try #require(try await db.live(User.self, id: ids[15]))
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)

    // One entry after that purge, so the next threshold is sixteen again: fourteen more stay below it.
    try await LrSupport.liveAndRelease(User.self, ids: Array(ids[16..<30]), on: db)
    await LiveSupport.idle(db)
    #expect(await LrSupport.entryCount(User.self, on: db) == 15)
    let more = try await db.live(User.self, ids: [ids[30]])
    #expect(await LrSupport.entryCount(User.self, on: db) == 2)
    #expect(more.first?.value == users[30])
    #expect(sixteenth.value == users[15])
    await db.close()
  }
}

struct LrFailure: Error {}

/// A weak reference any isolation can read.
final class LrWeak<Object: AnyObject>: @unchecked Sendable {
  private let lock = NSLock()
  private weak var stored: Object?

  init(_ object: Object) {
    stored = object
  }

  var object: Object? { lock.withLock { stored } }
}

/// The rows `LrSupport.insertUserFiles` wrote.
struct LrRows: Sendable {
  var user: User
  var files: [File]
  /// As `find` returns them, relationships loaded.
  var userFiles: [UserFile]
}

/// What the files of `LiveRegistryTests` share.
@DatabaseActor
enum LrSupport {
  nonisolated static let userFileSelect =
    #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" "#
    + #"FROM "user_file" WHERE "user_file"."id" IN "#
  nonisolated static let fileSelect = #"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN "#
  nonisolated static let attributesSelect =
    #"SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value" "#
    + #"FROM "attributes" WHERE "attributes"."user_file_id" IN "#
  nonisolated static let attributesOrder = #" ORDER BY "attributes"."id""#

  /// `(?, ?, …)` with `count` placeholders.
  nonisolated static func list(_ count: Int) -> String {
    "(" + [String](repeating: "?", count: count).joined(separator: ", ") + ")"
  }

  /// The statements of one iteration that fetches `userFiles` rows of `user_file` over `files` files (§5).
  nonisolated static func userFilePass(userFiles: Int, files: Int) -> [String] {
    [
      "BEGIN DEFERRED TRANSACTION",
      userFileSelect + list(userFiles),
      fileSelect + list(files),
      attributesSelect + list(userFiles) + attributesOrder,
      "COMMIT TRANSACTION",
    ]
  }

  nonisolated static func count(_ statement: String, in recording: [String]) -> Int {
    recording.count { $0 == statement }
  }

  /// The statements of `recording` that select from `table`.
  nonisolated static func selects(from table: String, in recording: [String]) -> [String] {
    recording.filter { $0.hasPrefix("SELECT") && $0.contains(#" FROM "\#(table)" "#) }
  }

  /// The deferred transactions of `recording`, each from its `BEGIN` to its `COMMIT`: the iterations of refresh
  /// passes, and the reads of `live(…)` calls made in a recorded task.
  nonisolated static func deferredTransactions(in recording: [String]) -> [[String]] {
    var result: [[String]] = []
    var current: [String]?
    for statement in recording {
      if statement == "BEGIN DEFERRED TRANSACTION" {
        current = [statement]
      } else if current != nil {
        current?.append(statement)
        if statement == "COMMIT TRANSACTION" || statement == "ROLLBACK TRANSACTION" {
          result.append(current ?? [])
          current = nil
        }
      }
    }
    if let current {
      result.append(current)
    }
    return result
  }

  /// The running example in a file.
  static func openFile(_ url: URL) async throws -> Database {
    try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
  }

  // MARK: Rows

  /// `count` users named `u0`, `u1`, …; on an empty table their keys are 1, 2, ….
  static func insertUsers(_ count: Int, on db: Database) async throws -> [User] {
    try await db.insert(contentsOf: (0..<count).map { User.Draft(name: "u\($0)") })
  }

  /// One user, `files` files and `count` rows of `user_file` that use the files in turn.
  static func insertUserFiles(_ count: Int, files fileCount: Int, on db: Database) async throws -> LrRows {
    let user = try await db.insert(User.Draft(name: "owner"))
    let files = try await db.insert(contentsOf: (0..<fileCount).map { File.Draft(path: "/f\($0)") })
    let inserted = try await db.insert(
      contentsOf: (0..<count).map {
        UserFile.Draft(userID: user.id, fileID: files[$0 % fileCount].id, size: $0 + 1, count: 1)
      }
    )
    var userFiles: [UserFile] = []
    for row in inserted {
      userFiles.append(try await db.require(UserFile.self, id: row.id))
    }
    return LrRows(user: user, files: files, userFiles: userFiles)
  }

  // MARK: Objects that are released again

  /// Creates the live object of `id`, lets go of it and returns a weak reference to it.
  @MainActor
  static func liveAndRelease<T: Identified>(_ type: T.Type, id: T.ID, on db: Database) async throws -> LrWeak<Live<T>> {
    let live = try #require(try await db.live(T.self, id: id))
    return LrWeak(live)
  }

  /// Creates the live objects of `ids` and lets go of them.
  @MainActor
  static func liveAndRelease<T: Identified>(_ type: T.Type, ids: [T.ID], on db: Database) async throws {
    let lives = try await db.live(T.self, ids: ids)
    #expect(lives.count == ids.count)
  }

  /// A database nothing references but the live object that is returned.
  @MainActor
  static func liveOnAnOtherwiseUnreferencedDatabase() async throws -> (User.Live, LrWeak<Database>) {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try #require(try await db.live(User.self, id: ada.id))
    return (live, LrWeak(db))
  }

  // MARK: The registry's state

  static func entryCount<T: Identified>(_ type: T.Type, on db: Database) -> Int {
    LiveSupport.state(T.self, on: db)?.entries.count ?? 0
  }

  static func rowIDCount<T: Identified>(_ type: T.Type, on db: Database) -> Int {
    LiveSupport.state(T.self, on: db)?.idsByRowID.count ?? 0
  }

  /// `nil` when `id` has no entry.
  static func isVerified<T: Identified>(_ type: T.Type, id: T.ID, on db: Database) -> Bool? {
    LiveSupport.state(T.self, on: db)?.entries[id]?.isVerified
  }

  static func isDirty<T: Identified>(_ type: T.Type, id: T.ID, on db: Database) -> Bool {
    guard let state = LiveSupport.state(T.self, on: db) else {
      return false
    }
    return state.allDirty || state.dirty.contains(id)
  }

  /// The tables of the type's region; `nil` before the first by-id fetch.
  static func regionTables<T: Identified>(_ type: T.Type, on db: Database) -> Set<String>? {
    (LiveSupport.state(T.self, on: db)?.region?.tables.keys).map(Set.init)
  }

  static func lookupCount<T: Identified>(_ type: T.Type, ids: [T.ID], on db: Database) -> Int {
    db.service(LiveRegistry.self)?.lookup(T.self, ids: ids).objects.count ?? -1
  }

  static func isActive(_ db: Database) -> Bool? {
    db.service(LiveRegistry.self)?.isActive
  }

  static func isRefreshing(_ db: Database) -> Bool? {
    db.service(LiveRegistry.self)?.isRefreshing
  }

  static func hasStrandedWork(_ db: Database) -> Bool? {
    db.service(LiveRegistry.self)?.hasStrandedWork
  }

  static func hasNoLiveServices(_ db: Database) -> Bool {
    db.service(LiveRegistry.self) == nil && db.service(ChangeTracker.self) == nil && !db.isChangeTrackingInstalled
  }

  /// Runs `write` and returns the statements executed (`prepares + cacheHits`) after it returned, until the
  /// registry is idle, and the iterations begun since before the write: both are 0 when the write caused no
  /// refresh (§11).
  static func refreshCost(
    of write: @DatabaseActor () async throws -> Void,
    on db: Database
  ) async throws -> (statements: Int, iterations: Int, passes: Int) {
    await LiveSupport.idle(db)
    let iterations = LiveSupport.iterationCount(db)
    let passes = LiveSupport.passCount(db)
    try await write()
    let statements = ObsSupport.statementCount(db)
    await LiveSupport.idle(db)
    return (
      ObsSupport.statementCount(db) - statements, LiveSupport.iterationCount(db) - iterations,
      LiveSupport.passCount(db) - passes
    )
  }

  /// The error `body` throws on `MainActor`, or `nil`.
  @MainActor
  static func error(of body: @MainActor () async throws -> Void) async -> (any Error)? {
    do {
      try await body()
      return nil
    } catch {
      return error
    }
  }

  /// `true` when `error` is `LoomError.core(.databaseClosed)`.
  nonisolated static func isDatabaseClosed(_ error: (any Error)?) -> Bool {
    (error as? LoomError)?.core == .databaseClosed
  }

  /// Lets tasks that are ready on `DatabaseActor` and on `MainActor` run: used after a gate was opened for a task
  /// that is expected to end without doing anything.
  @MainActor
  static func drain() async {
    for _ in 0..<20 {
      await yieldOnDatabaseActor()
      await Task.yield()
    }
  }

  private static func yieldOnDatabaseActor() async {
    await Task.yield()
  }
}
