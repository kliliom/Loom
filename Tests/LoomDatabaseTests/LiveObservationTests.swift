import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Observation
import Testing

@testable import Loom

/// `08-live-objects.md` §11, `LiveObservationTests` (§6.5).
///
/// `withObservationTracking` calls `onChange` once and has to be armed again; the tests arm it once per step
/// and count the calls.
@MainActor
@Suite struct LiveObservationTests {
  /// The running example with one user, one file and two `UserFile` rows of it.
  private func open() async throws -> (db: Database, user: User, first: UserFile, second: UserFile) {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let first = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
    let second = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 2, count: 2))
    return (db, user, first, second)
  }

  // MARK: `value`

  /// `withObservationTracking` fires once per refresh that changes the row.
  @Test func firesOncePerRefreshThatChangesTheRow() async throws {
    let (db, _, first, _) = try await open()
    let live = try #require(try await db.live(UserFile.self, id: first.id))
    await LiveSupport.idle(db)

    let changes = LtCounter()
    for step in 1...3 {
      ltTrackValue(live, changes)
      let iterations = await LiveSupport.iterationCount(db)
      _ = try await db.update(UserFile.self, id: first.id) { $0.size = .set(10 * step) }
      await LiveSupport.idle(db)
      #expect(await LiveSupport.iterationCount(db) == iterations + 1)
      #expect(changes.count == step)
      #expect(live.size == 10 * step)
    }

    // Several trackers armed at once each fire once for one refresh.
    let a = LtCounter()
    let b = LtCounter()
    ltTrackValue(live, a)
    ltTrackValue(live, b)
    _ = try await db.update(UserFile.self, id: first.id) { $0.count = .set(7) }
    await LiveSupport.idle(db)
    #expect(a.count == 1)
    #expect(b.count == 1)
    await db.close()
  }

  /// A dynamic member read registers an access to `value`: a refresh that changes another property notifies
  /// the reader too (§6.5 rule 20).
  @Test func dynamicMemberReadsTrackValue() async throws {
    let (db, _, first, _) = try await open()
    let live = try #require(try await db.live(UserFile.self, id: first.id))
    await LiveSupport.idle(db)

    let changes = LtCounter()
    withObservationTracking {
      _ = live.size
    } onChange: {
      changes.increment()
    }
    _ = try await db.update(UserFile.self, id: first.id) { $0.count = .set(9) }
    await LiveSupport.idle(db)
    #expect(changes.count == 1)
    #expect(live.size == 1)
    #expect(live.count == 9)
    await db.close()
  }

  /// A refresh that finds an equal row assigns nothing and notifies nobody (§6.5 rule 21).
  @Test func equalSnapshotsDoNotFire() async throws {
    let (db, _, first, second) = try await open()
    let live = try #require(try await db.live(UserFile.self, id: first.id))
    await LiveSupport.idle(db)
    let snapshot = live.value
    let changes = LtCounter()
    ltTrackValue(live, changes)
    ltTrackDeleted(live, changes)

    // `UserFile` is refreshed at table level: a change to another row fetches this one again.
    var iterations = await LiveSupport.iterationCount(db)
    _ = try await db.update(UserFile.self, id: second.id) { $0.size = .set(20) }
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(changes.count == 0)

    // A write that stores what is stored already.
    iterations = await LiveSupport.iterationCount(db)
    _ = try await db.update(UserFile.self, id: first.id) { $0.size = .set(1) }
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(changes.count == 0)

    // A refresh without any change.
    iterations = await LiveSupport.iterationCount(db)
    await db.notifyChanges(in: UserFile.self)
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(changes.count == 0)

    // An insert into a relationship table of another parent.
    iterations = await LiveSupport.iterationCount(db)
    _ = try await db.insert(Attributes.Draft(userFileID: second.id, key: "k", value: "v"))
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(changes.count == 0)
    #expect(live.value == snapshot)

    // The tracker is still armed: the next change of the row fires it, once.
    _ = try await db.insert(Attributes.Draft(userFileID: first.id, key: "k", value: "v"))
    await LiveSupport.idle(db)
    #expect(changes.count == 1)
    #expect(live.attributes.map(\.key) == ["k"])
    await db.close()
  }

  // MARK: `id` and `database`

  /// Reading `id` (and `database`) registers no access: nothing notifies such a reader.
  @Test func readingIDRegistersNoAccess() async throws {
    let (db, _, first, _) = try await open()
    let live = try #require(try await db.live(UserFile.self, id: first.id))
    await LiveSupport.idle(db)

    let changes = LtCounter()
    withObservationTracking {
      _ = live.id
      _ = live.database
    } onChange: {
      changes.increment()
    }
    // The control: the same refreshes notify a reader of `value` and of `isDeleted`.
    let control = LtCounter()
    ltTrackValue(live, control)
    ltTrackDeleted(live, control)

    _ = try await db.update(UserFile.self, id: first.id) { $0.size = .set(5) }
    await LiveSupport.idle(db)
    #expect(live.size == 5)
    #expect(try await db.delete(UserFile.self, id: first.id))
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(control.count == 2)
    #expect(changes.count == 0)
    #expect(live.id == first.id)
    await db.close()
  }

  // MARK: `isDeleted`

  /// `isDeleted` notifies only when it flips: not for a change of the row, not for a refresh of a row that is
  /// still deleted, once for the delete and once for the revival.
  @Test func isDeletedNotifiesOnlyWhenItFlips() async throws {
    let (db, _, first, second) = try await open()
    let live = try #require(try await db.live(UserFile.self, id: first.id))
    await LiveSupport.idle(db)
    let flips = LtCounter()
    ltTrackDeleted(live, flips)

    // The row changes; `isDeleted` stays `false`.
    _ = try await db.update(UserFile.self, id: first.id) { $0.size = .set(5) }
    await LiveSupport.idle(db)
    #expect(live.size == 5)
    #expect(flips.count == 0)

    // The delete flips it. A reader of `value` is not notified: the last snapshot stays.
    let values = LtCounter()
    ltTrackValue(live, values)
    #expect(try await db.delete(UserFile.self, id: first.id))
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(flips.count == 1)
    #expect(values.count == 0)
    #expect(live.size == 5)

    // Refreshes that find the row still missing do not notify.
    ltTrackDeleted(live, flips)
    var iterations = await LiveSupport.iterationCount(db)
    _ = try await db.update(UserFile.self, id: second.id) { $0.size = .set(20) }
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    iterations = await LiveSupport.iterationCount(db)
    await db.notifyChanges(in: UserFile.self)
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(flips.count == 1)
    #expect(live.isDeleted)

    // The revival flips it back, once; the equal row assigns no `value`.
    var revived = first
    revived.size = 5
    revived.file = nil
    revived.attributes = []
    _ = try await db.insert(revived)
    await LiveSupport.idle(db)
    #expect(!live.isDeleted)
    #expect(flips.count == 2)
    #expect(values.count == 0)

    // Still `false` after another change of the row.
    ltTrackDeleted(live, flips)
    _ = try await db.update(UserFile.self, id: first.id) { $0.size = .set(6) }
    await LiveSupport.idle(db)
    #expect(live.size == 6)
    #expect(values.count == 1)
    #expect(flips.count == 2)
    await db.close()
  }
}
