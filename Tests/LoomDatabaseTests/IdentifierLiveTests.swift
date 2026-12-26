import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 6 part of `02-identifiers.md` §11 (`13-roadmap.md` §2): the clause of `idIsHashable` about
/// `LiveRegistry` key equality. The registry keys its objects by entity type and id (`08-live-objects.md` §6.2
/// rule 6), so two ids that are equal are one object, whatever they were built from.
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct IdentifierLiveTests {
  /// `idIsHashable`: a composite id is the key of the registry. Equal ids built apart find the same object, and
  /// ids with the same components in the other order do not.
  @Test func compositeIDsAreRegistryKeys() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(2, on: db)
    let groups = try await db.insert(contentsOf: [Group.Draft(name: "g1"), Group.Draft(name: "g2")])
    // The components of the two keys are the same numbers, crossed.
    #expect(users.map(\.id.rawValue) == groups.map(\.id.rawValue))
    let memberships = [
      try await db.insert(Membership(userID: users[0].id, groupID: groups[1].id, role: "admin")),
      try await db.insert(Membership(userID: users[1].id, groupID: groups[0].id, role: "guest")),
    ]

    let key = Membership.ID(userID: users[0].id, groupID: groups[1].id)
    let equalKey = Membership.ID(
      userID: User.ID(rawValue: users[0].id.rawValue),
      groupID: Group.ID(rawValue: groups[1].id.rawValue)
    )
    let crossedKey = Membership.ID(userID: users[1].id, groupID: groups[0].id)
    #expect(key == equalKey)
    #expect(key.hashValue == equalKey.hashValue)
    #expect(key != crossedKey)

    let first = try #require(try await db.live(Membership.self, id: key))
    let second = try #require(try await db.live(Membership.self, id: equalKey))
    let crossed = try #require(try await db.live(Membership.self, id: crossedKey))
    #expect(first === second)
    #expect(first !== crossed)
    #expect(first.id == key)
    #expect(crossed.id == crossedKey)
    #expect(await first.value == memberships[0])
    #expect(await crossed.value == memberships[1])

    // Every other form finds the same two objects, through the row's own `id` among them.
    #expect(try await db.live(memberships[0]) === first)
    #expect(try await db.live(Membership.self, ids: [crossedKey, equalKey, key]).map(\.id) == [crossedKey, key, key])
    let fromRows = try await db.live(memberships + memberships)
    #expect(fromRows.count == 4)
    #expect(fromRows[0] === first && fromRows[2] === first)
    #expect(fromRows[1] === crossed && fromRows[3] === crossed)
    await LiveSupport.idle(db)

    // Two entries, under the two keys.
    let state = try #require(LiveSupport.state(Membership.self, on: db))
    #expect(Set(state.entries.keys) == [key, crossedKey])
    #expect(state.entries[equalKey]?.object === first)
    // A composite key is not the rowid: the type is refreshed at table level and keeps no rowid index.
    #expect(!Membership.primaryKeyIsRowID)
    #expect(state.idsByRowID.isEmpty)

    // A write by key refreshes the object of that key.
    _ = try await db.update(Membership.self, id: equalKey) { $0.role = .set("owner") }
    await LiveSupport.idle(db)
    #expect(await first.value.role == "owner")
    #expect(await crossed.value.role == "guest")
    _ = try await db.delete(Membership.self, id: crossedKey)
    await LiveSupport.idle(db)
    #expect(await crossed.isDeleted)
    #expect(await first.isDeleted == false)
  }

  /// The same for a wrapped `UUID` and a wrapped integer: an id built from the raw value is the key of the object
  /// that was made from the row, and the key of one type is no key of another (`08` §6.2 rule 6).
  @Test func wrappedIDsAreRegistryKeys() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let userFile = try #require(try await db.live(UserFile.self, id: rows.userFiles[0].id))
    #expect(try await db.live(UserFile.self, id: UserFile.ID(rawValue: rows.userFiles[0].id.rawValue)) === userFile)
    let user = try #require(try await db.live(User.self, id: rows.users[0].id))
    #expect(try await db.live(User.self, id: User.ID(rawValue: rows.users[0].id.rawValue)) === user)
    #expect(try await db.live(User.self, id: 1) === user)
    await LiveSupport.idle(db)

    // `Group` 1 has the raw value of `User` 1 and is another type: no row, no object, and a state of its own.
    #expect(try await db.live(Group.self, id: Group.ID(rawValue: rows.users[0].id.rawValue)) == nil)
    #expect(LiveSupport.state(User.self, on: db)?.entries.count == 1)
    #expect(LiveSupport.state(Group.self, on: db)?.entries.isEmpty != false)
    // An integer key is the rowid, and the registry indexes it; a `UUID` key is not.
    #expect(LiveSupport.state(User.self, on: db)?.idsByRowID == [Int64(rows.users[0].id.rawValue): rows.users[0].id])
    #expect(LiveSupport.state(UserFile.self, on: db)?.idsByRowID.isEmpty == true)
  }
}
