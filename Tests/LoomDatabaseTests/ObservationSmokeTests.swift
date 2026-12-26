import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// One pass over every part of `07-observation.md` on the running example. The suites named in
/// `07` §11 cover each part in depth.
@DatabaseActor
@Suite struct ObservationSmokeTests {
  @Test func lazyInstallationAndQueryObservation() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    _ = try await db.insert(User.Draft(name: "ada"))
    #expect(!db.isChangeTrackingInstalled)

    let users = Collector(db.from(User.self).order(\.id).observe())
    #expect(try await users.values(atLeast: 1).map { $0.map(\.name) } == [["ada"]])
    #expect(db.isChangeTrackingInstalled)

    _ = try await db.insert(User.Draft(name: "bob"))
    #expect(try await users.values(atLeast: 2).last?.map(\.name) == ["ada", "bob"])

    // A change outside the region runs no refetch.
    await ObsSupport.settle(db)
    let before = ObsSupport.statementCount(db)
    _ = try await db.insert(File.Draft(path: "a"))
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == before + 1)

    // One transaction, many writes: one emission.
    let yields = ObsSupport.yieldCount(db)
    try await db.write { db in
      for name in ["c", "d", "e"] {
        _ = try await db.insert(User.Draft(name: name))
      }
    }
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)

    // A rollback emits nothing and runs no refetch.
    let count = ObsSupport.statementCount(db)
    struct Failure: Error {}
    await #expect(throws: Failure.self) {
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "x"))
        throw Failure()
      }
    }
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == count + 1)

    users.cancel()
    try await users.end()
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  @Test func rowPrecisionAndNotify() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))

    let observed = Collector(db.observe(User.self, id: ada.id))
    #expect(try await observed.values(atLeast: 1) == [ada])
    await ObsSupport.settle(db)

    let before = ObsSupport.statementCount(db)
    _ = try await db.update(User.self, id: bob.id) { $0.name = .set("bobby") }
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == before + 1)

    _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    #expect(try await observed.values(atLeast: 2).last??.name == "lovelace")

    _ = try await db.delete(User.self, id: ada.id)
    #expect(try await observed.values(atLeast: 3).last == .some(nil))

    // notifyChanges reaches the row observer; the value is unchanged, so nothing is delivered.
    await ObsSupport.settle(db)
    let count = ObsSupport.statementCount(db)
    let yields = ObsSupport.yieldCount(db)
    db.notifyChanges(tables: ["USER"])
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == count + 1)
    #expect(ObsSupport.yieldCount(db) == yields)
  }

  @Test func closeEndsAndClosedDatabaseEndsWithoutValue() async throws {
    let db = try await ObsSupport.open()
    let rows = Collector(db.from(User.self).observe())
    try await rows.values(atLeast: 1)
    db.close()
    try await rows.end()
    #expect(rows.error == nil)

    let late = Collector(db.from(User.self).observe())
    try await late.end()
    #expect(late.values.isEmpty)
    #expect(late.error == nil)
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
  }

  @Test func awaitingInsideATransactionThrows() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let observation = db.from(User.self).observe()
    let afterwards = try await db.write { _ in
      var iterator = observation.makeAsyncIterator()
      do {
        _ = try await iterator.next()
        Issue.record("next() returned inside a transaction")
      } catch {
        #expect((error as? LoomORMError)?.unsupportedMessage?.contains("inside a transaction") == true)
      }
      return try await iterator.next()
    }
    #expect(afterwards == nil)
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  @Test func unboundQueryFails() async throws {
    let rows = Collector(User.all().observe())
    try await rows.end()
    #expect(rows.error as? LoomORMError == .unboundQuery)
  }

  @Test func pollingSeesAnotherConnection() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(Support.runningMigrator())
    configuration.pollExternalChanges = .milliseconds(20)
    let first = try await Database.open(url: url, configuration: configuration)
    defer { first.close() }
    let second = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    defer { second.close() }

    let names = Collector(first.observe { db in try await db.from(User.self).fetch().map(\.name) })
    try await names.values(atLeast: 1)
    _ = try await second.insert(User.Draft(name: "outside"))
    try await ObsSupport.eventually { names.values.last == ["outside"] }
  }
}
