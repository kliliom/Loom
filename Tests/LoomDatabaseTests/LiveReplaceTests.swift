import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveReplaceTests` (§6.8 rule 33): SQLite does not report the row a `REPLACE`
/// conflict removes. A type refreshed at table level is covered by the report of the replacing row; a type with
/// rowid precision is not, until something marks the whole type.
@DatabaseActor
@Suite struct LiveReplaceTests {
  /// "On the `account` table of `07-observation.md` §11: after `UPDATE OR REPLACE` removed row 1, `Live<Account>`
  /// for id 1 still has `isDeleted == false`; after `notifyChanges(in: Account.self)` it is `true`."
  @Test func aRowRemovedByAReplaceConflictIsNotNoticedWithRowidPrecision() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let accounts = try await db.insert(contentsOf: [
      LeAccount.Draft(email: "a@x", name: "a"), LeAccount.Draft(email: "b@x", name: "b"),
    ])
    #expect(accounts.map(\.id) == [1, 2])
    let lives = try await db.live(LeAccount.self, ids: accounts.map(\.id))
    #expect(lives.count == 2)
    await LiveSupport.idle(db)
    let state = try #require(LiveSupport.state(LeAccount.self, on: db))
    let iterations = LiveSupport.iterationCount(db)

    // Row 2 takes the email of row 1, which the conflict removes.
    try await db.exec(raw: #"UPDATE OR REPLACE "le_account" SET "email" = 'a@x' WHERE "id" = 2"#)
    await LiveSupport.idle(db)
    #expect(try await ObSupport.integers(#"SELECT "id" FROM "le_account""#, on: db) == [2])
    // The batch named the replacing row only: one fetch, for that row.
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await lives[1].value.email == "a@x")
    #expect(await !lives[0].isDeleted)
    #expect(await lives[0].value == accounts[0])
    #expect(state.dirty.isEmpty)
    #expect(!state.allDirty)

    db.notifyChanges(in: LeAccount.self)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 2)
    #expect(await lives[0].isDeleted)
    // The last snapshot stays.
    #expect(await lives[0].value == accounts[0])
    #expect(await !lives[1].isDeleted)
  }

  /// "The same statement on a `UUID`-keyed copy of the table marks the object deleted without `notifyChanges`."
  @Test func aRowRemovedByAReplaceConflictIsNoticedAtTableLevel() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let accounts = try await db.insert(contentsOf: [
      LeUUIDAccount.Draft(email: "a@x", name: "a"), LeUUIDAccount.Draft(email: "b@x", name: "b"),
    ])
    let lives = try await db.live(LeUUIDAccount.self, ids: accounts.map(\.id))
    #expect(lives.count == 2)
    await LiveSupport.idle(db)
    let iterations = LiveSupport.iterationCount(db)

    try await db.exec(raw: #"UPDATE OR REPLACE "le_uuid_account" SET "email" = 'a@x' WHERE "name" = 'b'"#)
    await LiveSupport.idle(db)
    #expect(try await Support.count("le_uuid_account", on: db) == 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await lives[0].isDeleted)
    #expect(await lives[0].value == accounts[0])
    #expect(await !lives[1].isDeleted)
    #expect(await lives[1].value.email == "a@x")
  }
}
