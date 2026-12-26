import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 5 part of `04-writes.md` §11 (`13-roadmap.md` §2): the clause of
/// `updateRowWithNothingToUpdateReadsStoredRow` about a running observation. The rest of the case is in
/// `WritesTests+Update.swift`.
@DatabaseActor
@Suite struct WriteObservationTests {
  /// `04` §6.3 rule 7: `update(row)` of a type with nothing to update is a read, so a running observation of
  /// `Favorite` emits nothing new, and no refetch runs either: the recording of every task holds the one `SELECT`.
  @Test func updateRowWithNothingToUpdateEmitsNothing() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let favorite = try await db.insert(Favorite(userID: seed.user.id, fileID: seed.file.id))

    let all = Collector(db.from(Favorite.self).observe())
    let one = Collector(db.observe(Favorite.self, id: favorite.id))
    #expect(try await all.values(atLeast: 1) == [[favorite]])
    #expect(try await one.values(atLeast: 1) == [favorite])
    await ObsSupport.settle(db)
    #expect(db.isChangeTrackingInstalled)

    let yields = ObsSupport.yieldCount(db)
    let recorded = try await SxObs.statements(on: db) {
      let updated = try await db.update(favorite)
      #expect(updated == favorite)
    }
    #expect(recorded == [Favorite.selectByIDSQL])
    #expect(ObsSupport.yieldCount(db) == yields)
    #expect(all.count == 1)
    #expect(one.count == 1)

    // The observations are running: a write that does change the table reaches both.
    let file = try await db.insert(File.Draft(path: "/b"))
    _ = try await db.insert(Favorite(userID: seed.user.id, fileID: file.id))
    await ObsSupport.settle(db)
    // The row observer's row did not change; a composite key is observed at table level, so it refetched.
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await all.values(atLeast: 2).last?.count == 2)
    #expect(one.count == 1)
  }

  /// The `update: false`-only table of the same case: `update(row)` with a changed `update: false` value is a
  /// read of the stored row, and the observation of the table keeps its value.
  @Test func updateRowOfAnUpdateFalseOnlyTableEmitsNothing() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let badge = try await db.insert(WrBadge.Draft(label: "stored"))

    let badges = Collector(db.from(WrBadge.self).observe())
    let one = Collector(db.observe(WrBadge.self, id: badge.id))
    #expect(try await badges.values(atLeast: 1) == [[badge]])
    #expect(try await one.values(atLeast: 1) == [badge])
    await ObsSupport.settle(db)

    let yields = ObsSupport.yieldCount(db)
    let recorded = try await SxObs.statements(on: db) {
      let updated = try await db.update(WrBadge(id: badge.id, label: "argument"))
      #expect(updated == badge)
    }
    #expect(recorded == [WrBadge.selectByIDSQL])
    #expect(ObsSupport.yieldCount(db) == yields)
    #expect(badges.values == [[badge]])
    #expect(one.values == [badge])
  }
}
