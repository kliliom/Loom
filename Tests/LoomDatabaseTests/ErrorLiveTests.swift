import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import OSLog
import Testing

@testable import Loom

/// The Phase 6 part of `11-errors.md` §11 (`13-roadmap.md` §2): the live-object clauses of the cases whose other
/// clauses are in `ErrorPropagationTests`, `QueryErrorTests` and `ErrorObservationTests`. The text of the refresh
/// warning for each kind of error is `LiveErrorTests` (`08-live-objects.md` §11); here are the clause about
/// `os.Logger` and the errors a `live(…)` call itself throws.
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct ErrorLiveTests {
  /// Stores `value` in the enum column of the row with key 1.
  private static func setStatus(_ value: String, on db: Database) async throws {
    try await db.exec(raw: #"UPDATE "er_doc" SET "status" = '\#(value)' WHERE "id" = 1"#)
  }

  /// The texts of `error` hold no sentinel.
  private static func check(_ error: (any Error)?, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let error = try #require(error, sourceLocation: sourceLocation)
    #expect((error as? LoomError)?.core == .typeMappingFailed, sourceLocation: sourceLocation)
    for text in ErSupport.texts(of: error) {
      #expect(!text.isEmpty, sourceLocation: sourceLocation)
      #expect(!text.contains("S3NTINEL"), sourceLocation: sourceLocation)
    }
  }

  // MARK: No column values in texts (§6.9, requirement 7)

  /// "A live object whose refresh fails on the enum column … leave[s] nothing containing the sentinel in what
  /// Loom wrote to `os.Logger` during the test (captured with `OSLogStore`)."
  ///
  /// Two captures, as in `ErrorObservationTests`. The warning of the refresh is first taken through the sink,
  /// which holds it whatever the log store does. Then the same refresh fails on a database whose registry has no
  /// sink, and the process's entries of the subsystem `Loom` are read back from `OSLogStore`.
  @Test func aLiveRefreshThatFailsOnTheSentinelLogsNothingOfIt() async throws {
    let sentinel = ErSupport.sentinel
    let start = Date()
    let db = try await ErSupport.migrated(ErDoc.self)
    defer { db.close() }
    let doc = try await db.insert(ErDoc.Draft(title: "t", status: .draft, samples: [1]))
    #expect(doc.id == 1)

    // The creating fetch reads the sentinel: the call throws the error of the fetch, whose texts do not hold it,
    // and registers nothing (`08` §8).
    try await Self.setStatus(sentinel, on: db)
    try Self.check(await Support.error { _ = try await db.live(ErDoc.self, id: doc.id) })
    try Self.check(await Support.error { _ = try await db.live(ErDoc.self, ids: [doc.id]) })
    #expect(LiveSupport.state(ErDoc.self, on: db)?.entries.isEmpty != false)
    #expect(LiveSupport.passCount(db) == 0)
    try await Self.setStatus("draft", on: db)

    // Through the sink: an object that exists, and a refresh that reads the sentinel.
    let (live, warnings) = try await Support.recordingWarnings { () -> ErDoc.Live in
      let live = try #require(try await db.live(ErDoc.self, id: doc.id))
      await LiveSupport.idle(db)
      try await Self.setStatus(sentinel, on: db)
      await LiveSupport.idle(db)
      return live
    }
    let failure = try #require(LiveSupport.state(ErDoc.self, on: db)?.failure)
    try Self.check(failure)
    #expect(warnings == ["live refresh failed: \((failure as? LoomError)?.description ?? "")"])
    #expect(!warnings.contains { $0.contains("S3NTINEL") })
    // The object keeps its last value (`08` Requirement 12).
    #expect(await live.value == doc)
    #expect(await live.isDeleted == false)

    // An outside caller of a seed whose verification fails gets that fetch's error, with the same texts
    // (`08` §6.10 rule 34), and the warning of that pass holds no sentinel either.
    let (waiting, seedWarnings) = try await Support.recordingWarnings { () -> (any Error)? in
      let other = try await db.insert(ErDoc.Draft(title: "u", status: .draft, samples: []))
      try await db.exec(raw: #"UPDATE "er_doc" SET "status" = '\#(sentinel)' WHERE "id" = \#(other.id.rawValue)"#)
      await LiveSupport.idle(db)
      let seeded = try await db.live(other)
      let error = await Support.error { _ = try await db.live(ErDoc.self, id: other.id) }
      await LiveSupport.idle(db)
      #expect(await seeded.value == other)
      return error
    }
    try Self.check(waiting)
    #expect(!seedWarnings.isEmpty)
    #expect(seedWarnings.allSatisfy { $0.hasPrefix("live refresh failed: ") && !$0.contains("S3NTINEL") })

    // Once the stored text decodes, the next pass refreshes the object.
    try await db.exec(raw: #"UPDATE "er_doc" SET "status" = 'published'"#)
    await LiveSupport.idle(db)
    #expect(await live.value.status == .published)
    #expect(LiveSupport.state(ErDoc.self, on: db)?.failure == nil)

    // Without a sink, so that what the registry logs goes to `os.Logger`: the same failure on a database of its
    // own, whose registry was never given one.
    let plain = try await ErSupport.migrated(ErDoc.self)
    defer { plain.close() }
    let plainDoc = try await plain.insert(ErDoc.Draft(title: "t", status: .draft, samples: [1]))
    let plainLive = try #require(try await plain.live(ErDoc.self, id: plainDoc.id))
    await LiveSupport.idle(plain)
    #expect(plain.service(LiveRegistry.self)?.warningSink == nil)
    try await Self.setStatus(sentinel, on: plain)
    await LiveSupport.idle(plain)
    try Self.check(LiveSupport.state(ErDoc.self, on: plain)?.failure)
    #expect(await plainLive.value == plainDoc)

    // What this process wrote to the log under Loom's subsystem since the test began. A marker written last
    // shows that the store returns the entries of that subsystem up to this point, and the warning of the
    // refresh is among them.
    let marker = "sx6-marker-\(UUID().uuidString)"
    Logger(subsystem: "Loom", category: "tests").notice("\(marker, privacy: .public)")
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    var messages: [String] = []
    try await ObsSupport.eventually {
      messages = try store.getEntries(
        at: store.position(date: start.addingTimeInterval(-1)),
        matching: NSPredicate(format: "subsystem == %@", "Loom")
      ).map(\.composedMessage)
      return messages.contains(marker)
    }
    #expect(messages.contains { $0.hasPrefix("live refresh failed: ") })
    for message in messages {
      #expect(!message.contains("S3NTINEL"), "\(message)")
    }
  }

  // MARK: JSON (§6.3)

  /// "A row whose JSON column holds text that does not decode as the property's type: … a live refresh throw[s]
  /// `DecodingError`, not `LoomError`." The creating fetch of `live(T.self, id:)` and of `live(T.self, ids:)`
  /// hands the error on unchanged and registers nothing (`08` §8); a refresh pass keeps it as the failure of the
  /// type and logs its case and the length of its coding path.
  @Test func aLiveCallAndARefreshMeetTheDecodingError() async throws {
    let db = try await ErSupport.migrated(ErDoc.self)
    defer { db.close() }
    try await db.exec(
      raw: #"INSERT INTO "er_doc" ("id", "title", "status", "samples") VALUES (1, 't', 'draft', '{"a": 1}')"#
    )

    let byID = await Support.error { _ = try await db.live(ErDoc.self, id: 1) }
    #expect(byID is DecodingError)
    #expect(!(byID is LoomError))
    let byIDs = await Support.error { _ = try await db.live(ErDoc.self, ids: [1, 2]) }
    #expect(byIDs is DecodingError)
    #expect(LiveSupport.state(ErDoc.self, on: db)?.entries.isEmpty != false)
    #expect(LiveSupport.passCount(db) == 0)
    // The failed calls leave the registry in place and usable.
    #expect(db.service(LiveRegistry.self) != nil)

    // Once the stored text decodes, the call returns the object.
    try await db.exec(raw: #"UPDATE "er_doc" SET "samples" = '[1.5]' WHERE "id" = 1"#)
    let (live, warnings) = try await Support.recordingWarnings { () -> ErDoc.Live in
      let live = try #require(try await db.live(ErDoc.self, id: 1))
      await LiveSupport.idle(db)
      #expect(await live.value.samples == [1.5])
      // A refresh that reads text of another shape.
      try await db.exec(raw: #"UPDATE "er_doc" SET "samples" = '{"a": 1}' WHERE "id" = 1"#)
      await LiveSupport.idle(db)
      return live
    }
    let failure = try #require(LiveSupport.state(ErDoc.self, on: db)?.failure)
    #expect(failure is DecodingError)
    #expect(!(failure is LoomError))
    #expect(warnings == ["live refresh failed: \(LoomORMError.text(ofUnderlying: failure))"])
    #expect(warnings.first?.hasPrefix("live refresh failed: DecodingError.") == true)
    #expect(warnings.first?.hasSuffix(" (coding path: 0 components)") == true)
    #expect(await live.value.samples == [1.5])
    #expect(await live.isDeleted == false)

    // Not JSON at all: `dataCorrupted`, with an empty path.
    let (_, corrupted) = try await Support.recordingWarnings {
      // A `live(…)` call inside this scope hands the registry the sink of this scope.
      #expect(try await db.live(ErDoc.self, id: 1) === live)
      try await db.exec(raw: #"UPDATE "er_doc" SET "samples" = 'not json' WHERE "id" = 1"#)
      await LiveSupport.idle(db)
    }
    #expect(corrupted == ["live refresh failed: DecodingError.dataCorrupted (coding path: 0 components)"])

    // The next commit tries the type again.
    try await db.exec(raw: #"UPDATE "er_doc" SET "samples" = '[2.5]' WHERE "id" = 1"#)
    await LiveSupport.idle(db)
    #expect(await live.value.samples == [2.5])
  }
}
