import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import OSLog
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveErrorTests` (§6.3 rule 16), with the live-object clauses of `11-errors.md` §11.
/// The failures whose cause is the type are here; those whose cause is the connection are in
/// `LiveErrorTests+Connection.swift`.
///
/// A warning of a pass goes to the sink of the last `live(…)` call that had one, so each case creates its first
/// object inside `LeSupport.logging(to:)` and reads the box afterwards.
@DatabaseActor
@Suite struct LiveErrorTests {
  struct Rows {
    var users: [LeUser]
    var files: [LeUserFile]
  }

  /// Two users, and two `le_user_file` rows of sizes 10 and 5.
  static func seeded() async throws -> (db: Database, rows: Rows) {
    let db = try await LeSupport.open()
    let users = try await db.insert(contentsOf: [LeUser.Draft(name: "ada"), LeUser.Draft(name: "bob")])
    let files = try await db.insert(contentsOf: [
      LeUserFile.Draft(userID: users[0].id, status: .draft, size: 10),
      LeUserFile.Draft(userID: users[1].id, status: .published, size: 5),
    ])
    return (db, Rows(users: users, files: files))
  }

  /// Stores `status` in the enum column of the first user's `le_user_file` row, with raw SQL.
  static func setStatus(_ status: String, on db: Database) async throws {
    try await db.exec(raw: #"UPDATE "le_user_file" SET "status" = ? WHERE "user_id" = 1"#, binding: status)
  }

  // MARK: A schema-breaking ALTER

  /// "A refresh after a schema-breaking raw `ALTER` logs and keeps the last value; the next commit retries."
  @Test func aRefreshAfterASchemaBreakingAlterLogsAndKeepsTheLastValue() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let ada = rows.users[0]
    let box = WarningBox()
    let live = try await LeSupport.logging(to: box) { try #require(try await db.live(LeUser.self, id: ada.id)) }
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(LeUser.self, on: db))

    // The column the model reads is gone.
    try await db.exec(raw: #"ALTER TABLE "le_user" RENAME COLUMN "name" TO "label""#)
    await LiveSupport.idle(db)
    #expect(await live.value == ada)
    let logged = box.messages.count
    var passes = LiveSupport.passCount(db)

    // A commit that changes the row: the refresh fails, is logged once, and the object keeps its value.
    try await db.exec(raw: #"UPDATE "le_user" SET "label" = 'lovelace' WHERE "id" = 1"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.passCount(db) == passes + 1)
    let failure = try #require(state.failure as? LoomError)
    #expect(failure.sqlite == .error)
    #expect(box.messages.count == logged + 1)
    #expect(box.messages.last == LeSupport.prefix + failure.description)
    #expect(await live.value == ada)
    #expect(await !live.isDeleted)
    // The type keeps what was dirty and is left out: no pass is owed.
    #expect(state.dirty == [ada.id])
    #expect(!registry.hasStrandedWork)
    #expect(!registry.isRefreshing)

    // The next commit retries: a new pass, which fails the same way and logs its own line.
    passes = LiveSupport.passCount(db)
    try await db.exec(raw: #"UPDATE "le_user" SET "label" = 'countess' WHERE "id" = 1"#)
    await LiveSupport.idle(db)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(box.messages.count == logged + 2)
    #expect(await live.value == ada)

    // Once the schema fits again, the next commit refreshes the object.
    try await db.exec(raw: #"ALTER TABLE "le_user" RENAME COLUMN "label" TO "name""#)
    await LiveSupport.idle(db)
    let afterRepair = box.messages.count
    _ = try await db.update(LeUser.self, id: ada.id) { $0.name = .set("grace") }
    await LiveSupport.idle(db)
    #expect(await live.value.name == "grace")
    #expect(state.failure == nil)
    #expect(state.dirty.isEmpty)
    #expect(box.messages.count == afterRepair)
  }

  // MARK: One type fails, the others refresh

  /// "With live objects of `UserFile` and of `User`, raw SQL stores a raw value without a case in an enum column
  /// of one `user_file` row, and one transaction then changes rows of both tables → the `User` objects show the
  /// new rows, the `UserFile` objects keep theirs, the failing type is fetched once in that pass, and one line is
  /// logged." The running example's `UserFile` has no enum column; `LeUserFile` is its stand-in.
  @Test(arguments: [true, false])
  func oneTypeFailsTheOthersRefresh(failingTypeFirst: Bool) async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let box = WarningBox()
    // The types are fetched in the order in which they were first made live: the failing one is tried before
    // the others in one run and after them in the other.
    let (users, files) = try await LeSupport.logging(to: box) {
      if failingTypeFirst {
        let files = try await db.live(LeUserFile.self, ids: rows.files.map(\.id))
        return (try await db.live(LeUser.self, ids: rows.users.map(\.id)), files)
      }
      let users = try await db.live(LeUser.self, ids: rows.users.map(\.id))
      return (users, try await db.live(LeUserFile.self, ids: rows.files.map(\.id)))
    }
    #expect(users.count == 2)
    #expect(files.count == 2)
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let fileState = try #require(LiveSupport.state(LeUserFile.self, on: db))
    let fetched = LeBox<[String]>([])
    registry.fetchHook = { type in fetched.update { $0.append(type.tableName) } }

    // The raw value without a case. Its own commit starts a pass that fails for the type.
    try await Self.setStatus("archived", on: db)
    await LiveSupport.idle(db)
    #expect(box.messages.count == 1)
    #expect(fetched.value == ["le_user_file"])
    #expect(fileState.allDirty)

    // One transaction changes rows of both tables.
    fetched.value = []
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)
    try await db.write { db in
      _ = try await db.update(LeUser.self, id: rows.users[0].id) { $0.name = .set("lovelace") }
      _ = try await db.update(LeUser.self, id: rows.users[1].id) { $0.name = .set("bobby") }
      try await db.exec(raw: #"UPDATE "le_user_file" SET "size" = "size" + 100"#)
    }
    await LiveSupport.idle(db)

    // One pass of one iteration, in which the failing type was fetched once.
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(fetched.value.sorted() == ["le_user", "le_user_file"])
    #expect(fetched.value.first == (failingTypeFirst ? "le_user_file" : "le_user"))
    // The `User` objects show the new rows.
    #expect(await users[0].value.name == "lovelace")
    #expect(await users[1].value.name == "bobby")
    // The `UserFile` objects keep theirs: the one whose row cannot be decoded, and the one whose row can.
    #expect(await files[0].value == rows.files[0])
    #expect(await files[1].value == rows.files[1])
    #expect(await !files[0].isDeleted)
    // One line for this pass.
    #expect(box.messages.count == 2)
    let failure = try #require(fileState.failure as? LoomError)
    #expect(failure.core == .typeMappingFailed)
    #expect(box.messages.last == LeSupport.prefix + failure.description)
    #expect(fileState.allDirty)
    #expect(LiveSupport.state(LeUser.self, on: db)?.failure == nil)
    #expect(!registry.hasStrandedWork)

    // Tried again by the next pass: once the value has a case, a commit refreshes both objects of the type.
    try await Self.setStatus("published", on: db)
    await LiveSupport.idle(db)
    #expect(files.map(\.id) == rows.files.map(\.id))
    #expect(await files[0].value.size == 110)
    #expect(await files[0].value.status == .published)
    #expect(await files[1].value.size == 105)
    #expect(fileState.failure == nil)
    #expect(!fileState.allDirty)
    #expect(box.messages.count == 2)
  }

  // MARK: Log text

  /// "For that failure the line is `live refresh failed: ` followed by the `LoomError`'s `description`, and it
  /// does not contain the stored raw value (`11-errors.md` §11)." The stored raw value is the sentinel.
  @Test func theLineOfAnEnumColumnFailureIsTheDescriptionWithoutTheStoredValue() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let box = WarningBox()
    let files = try await LeSupport.logging(to: box) {
      try await db.live(LeUserFile.self, ids: rows.files.map(\.id))
    }
    await LiveSupport.idle(db)

    try await Self.setStatus(LeSupport.sentinel, on: db)
    await LiveSupport.idle(db)
    #expect(
      try await Support.scalar(String.self, #"SELECT "status" FROM "le_user_file" WHERE "user_id" = 1"#, on: db)
        == LeSupport.sentinel
    )

    let failure = try #require(LiveSupport.state(LeUserFile.self, on: db)?.failure as? LoomError)
    #expect(failure.core == .typeMappingFailed)
    #expect(box.messages == [LeSupport.prefix + failure.description])
    // The same error a fetch of the row throws.
    let fetch = await Support.error { _ = try await db.find(LeUserFile.self, id: rows.files[0].id) }
    #expect((fetch as? LoomError)?.description == failure.description)
    for line in box.messages {
      #expect(!line.contains("S3NTINEL"), "\(line)")
    }
    for text in ErSupport.texts(of: failure) {
      #expect(!text.contains("S3NTINEL"), "\(text)")
    }
    #expect(await files[0].value == rows.files[0])
  }

  /// The three JSON lines: "for a `DecodingError` from a JSON column whose document holds an enum raw value
  /// without a case in a property one key below the root, it is `live refresh failed:
  /// DecodingError.dataCorrupted (coding path: 1 component)`; for a JSON column typed `[String: Status]` whose
  /// stored key is a sentinel text and whose value has no case, it is the same line, and the line does not
  /// contain the sentinel although `String(describing:)` of the error does; for a document that is not JSON at
  /// all it ends with `(coding path: 0 components)`."
  ///
  /// With `11-errors.md` §11: "The JSON exception, pinned" (the sentinel as the raw value of the enum), "A
  /// dictionary key is stored data" and "JSON" (a live refresh throws `DecodingError`, not `LoomError`).
  @Test func theLineOfAJSONFailureIsTheCaseAndTheLengthOfTheCodingPath() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let doc = try await db.insert(
      LeDoc.Draft(title: "t", profile: LeProfile(status: .draft), statuses: ["a": .published])
    )
    let box = WarningBox()
    let live = try await LeSupport.logging(to: box) { try #require(try await db.live(LeDoc.self, id: doc.id)) }
    await LiveSupport.idle(db)
    let state = try #require(LiveSupport.state(LeDoc.self, on: db))
    let oneComponent = "live refresh failed: DecodingError.dataCorrupted (coding path: 1 component)"

    /// Stores `text` in `column` of the row, waits for the pass, and returns what the pass logged and threw.
    func store(_ text: String, in column: String) async throws -> (lines: [String], failure: (any Error)?) {
      let logged = box.messages.count
      try await db.exec(raw: #"UPDATE "le_doc" SET "\#(column)" = ? WHERE "id" = 1"#, binding: text)
      await LiveSupport.idle(db)
      return (Array(box.messages.dropFirst(logged)), state.failure)
    }

    // An enum raw value without a case, one key below the root.
    let property = try await store(#"{"status": "S3NTINEL-7f3a"}"#, in: "profile")
    #expect(property.lines == [oneComponent])
    let propertyError = try #require(property.failure as? DecodingError)
    #expect(!(property.failure is LoomError))
    guard case .dataCorrupted(let propertyContext) = propertyError else {
      Issue.record("unexpected case: \(LiveRegistry.text(of: propertyError))")
      return
    }
    #expect(propertyContext.codingPath.map(\.stringValue) == ["status"])
    // Foundation's own text quotes the value; Loom's line does not.
    #expect(String(describing: propertyError).contains("S3NTINEL"))
    #expect(await live.value == doc)

    // Repaired: the next commit refreshes the object and logs nothing.
    let repaired = try await store(#"{"status": "published"}"#, in: "profile")
    #expect(repaired.lines.isEmpty)
    #expect(repaired.failure == nil)
    #expect(await live.value.profile == LeProfile(status: .published))

    // A dictionary key is stored data: the path's one component is the key.
    let dictionary = try await store(#"{"alice@S3NTINEL.example": "nope"}"#, in: "statuses")
    #expect(dictionary.lines == [oneComponent])
    let dictionaryError = try #require(dictionary.failure as? DecodingError)
    guard case .dataCorrupted(let dictionaryContext) = dictionaryError else {
      Issue.record("unexpected case: \(LiveRegistry.text(of: dictionaryError))")
      return
    }
    #expect(dictionaryContext.codingPath.map(\.stringValue) == ["alice@S3NTINEL.example"])
    #expect(String(describing: dictionaryError).contains("S3NTINEL"))
    #expect(await live.value.statuses == ["a": .published])
    _ = try await store(#"{"b": "draft"}"#, in: "statuses")
    #expect(await live.value.statuses == ["b": .draft])

    // Text that is not JSON at all.
    let text = try await store("S3NTINEL is not JSON", in: "profile")
    #expect(text.lines == ["live refresh failed: DecodingError.dataCorrupted (coding path: 0 components)"])
    #expect(text.failure is DecodingError)

    #expect(box.messages.count == 3)
    for line in box.messages {
      #expect(!line.contains("S3NTINEL"), "\(line)")
    }
  }

  /// "For an error of a test type thrown by a fetch hook it ends with that type's name", and holds nothing else
  /// of the error.
  @Test func theLineOfAForeignErrorIsItsTypeName() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let ada = rows.users[0]
    let box = WarningBox()
    let live = try await LeSupport.logging(to: box) { try #require(try await db.live(LeUser.self, id: ada.id)) }
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    registry.fetchHook = { _ in throw LeHookFailure(secret: LeSupport.sentinel) }

    _ = try await db.update(LeUser.self, id: ada.id) { $0.name = .set("lovelace") }
    await LiveSupport.idle(db)
    #expect(box.messages == ["live refresh failed: LeHookFailure"])
    #expect(LiveSupport.state(LeUser.self, on: db)?.failure is LeHookFailure)
    #expect(await live.value == ada)

    // What the registry prints for each kind of error.
    #expect(LiveRegistry.text(of: LeHookFailure(secret: LeSupport.sentinel)) == "LeHookFailure")
    #expect(LiveRegistry.text(of: LoomORMError.unboundQuery) == LoomORMError.unboundQuery.description)
    let context = EncodingError.Context(codingPath: [], debugDescription: LeSupport.sentinel)
    #expect(
      LiveRegistry.text(of: EncodingError.invalidValue(LeSupport.sentinel, context))
        == "EncodingError.invalidValue (coding path: 0 components)"
    )

    // Without the hook the next commit refreshes the object.
    registry.fetchHook = nil
    _ = try await db.update(LeUser.self, id: ada.id) { $0.name = .set("countess") }
    await LiveSupport.idle(db)
    #expect(await live.value.name == "countess")
    #expect(box.messages.count == 1)
  }

  // MARK: A call that waits (§6.10 rule 34, `11-errors.md` §6.3)

  /// "A `live(…)` call that does wait is thrown the error", unchanged: a `DecodingError` for a JSON-valued
  /// column. The creating fetch of a call that finds no object throws the same and registers nothing (§8).
  @Test func aCallThatWaitsForTheVerificationIsThrownTheErrorOfTheFetch() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let doc = try await db.insert(
      LeDoc.Draft(title: "t", profile: LeProfile(status: .draft), statuses: [:])
    )
    try await db.exec(raw: #"UPDATE "le_doc" SET "profile" = 'not JSON' WHERE "id" = 1"#)

    // No object yet: the creating fetch throws, and nothing is registered.
    let creating = await Support.error { _ = try await db.live(LeDoc.self, id: doc.id) }
    #expect(creating is DecodingError)
    #expect(LiveSupport.state(LeDoc.self, on: db)?.entries.isEmpty != false)

    // The caller's own seed is returned at once; its verification fails and is logged.
    let box = WarningBox()
    let seeded = try await LeSupport.logging(to: box) { try await db.live(doc) }
    await LiveSupport.idle(db)
    #expect(box.messages == ["live refresh failed: DecodingError.dataCorrupted (coding path: 0 components)"])
    #expect(await seeded.value == doc)

    // Another call from outside a transaction waits for the verification, and is thrown what the fetch threw.
    let waiting = await Support.error { _ = try await db.live(LeDoc.self, id: doc.id) }
    #expect(waiting is DecodingError)
    #expect(!(waiting is LoomError))
    await LiveSupport.idle(db)
    let byRow = await Support.error { _ = try await db.live([doc]) }
    #expect(byRow is DecodingError)
    await LiveSupport.idle(db)
    // The entry stays unverified and dirty.
    let state = try #require(LiveSupport.state(LeDoc.self, on: db))
    #expect(state.entries[doc.id]?.isVerified == false)
    #expect(state.dirty == [doc.id])

    // Once the cause is gone a later call waits again and gets the object, with the stored row.
    try await db.exec(raw: #"UPDATE "le_doc" SET "profile" = '{"status": "published"}' WHERE "id" = 1"#)
    let found = try #require(try await db.live(LeDoc.self, id: doc.id))
    #expect(found === seeded)
    #expect(await found.value.profile == LeProfile(status: .published))
    #expect(state.entries[doc.id]?.isVerified == true)
  }

  /// What this process wrote to the log under Loom's subsystem since `start`. A marker written last shows that
  /// the store returns the entries of that subsystem up to this point. Reading the store takes a second or so;
  /// the function is nonisolated so that it does not hold `DatabaseActor`, which every suite shares.
  nonisolated static func loggedMessages(since start: Date) async throws -> [String] {
    let marker = "le-marker-\(UUID().uuidString)"
    Logger(subsystem: "Loom", category: "tests").notice("\(marker, privacy: .public)")
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    let deadline = ContinuousClock.now + .seconds(30)
    while true {
      let messages = try store.getEntries(
        at: store.position(date: start.addingTimeInterval(-1)),
        matching: NSPredicate(format: "subsystem == %@", "Loom")
      ).map(\.composedMessage)
      if messages.contains(marker) {
        return messages
      }
      if ContinuousClock.now >= deadline {
        throw Collector<Int>.Timeout(description: "the log store did not return the marker")
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  // MARK: Nothing of a stored value in the log (`11-errors.md` §11, "No column values in texts")

  /// "A live object whose refresh fails on the enum column … leave[s] nothing containing the sentinel in what
  /// Loom wrote to `os.Logger` during the test (captured with `OSLogStore`)." No sink is installed here, so the
  /// registry's warning goes to the log.
  @Test func aRefreshThatFailsOnTheSentinelLogsNothingOfIt() async throws {
    let start = Date()
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let files = try await db.live(LeUserFile.self, ids: rows.files.map(\.id))
    await LiveSupport.idle(db)
    #expect(try LeSupport.registry(db).warningSink == nil)

    try await Self.setStatus(LeSupport.sentinel, on: db)
    await LiveSupport.idle(db)
    let failure = try #require(LiveSupport.state(LeUserFile.self, on: db)?.failure as? LoomError)
    #expect(await files[0].value == rows.files[0])

    let messages = try await Self.loggedMessages(since: start)
    // The warning is there, and no entry holds the sentinel.
    #expect(messages.contains(LeSupport.prefix + failure.description))
    for message in messages {
      #expect(!message.contains("S3NTINEL"), "\(message)")
    }
  }
}
