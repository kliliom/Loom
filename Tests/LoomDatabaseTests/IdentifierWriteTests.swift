import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 3 part of `02-identifiers.md` §11 (`13-roadmap.md` §2): the cases of `CompositeIDTests`,
/// `FindByIDsTests`, `ForeignKeyInferenceTests` and `IdentifiedViewTests` that call `insert`, `find`, `require`,
/// `exists`, `find(ids:)` or `delete(ids:)`. `Tests/LoomTests/IdentifierTests.swift` holds the Phase 1 part, which
/// ran the generated statements directly.
@DatabaseActor
@Suite struct IdentifierWriteTests {
  // MARK: CompositeIDTests

  /// `02` §11 `CompositeIDTests`: a round trip through the entry points of `04` with a two-column key.
  @Test func insertFindUpdateDeleteByCompositeID() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let groups = try await db.insert(contentsOf: [Group.Draft(name: "admins"), Group.Draft(name: "users")])

    let membership = try await db.insert(Membership.Draft(userID: user.id, groupID: groups[0].id, role: "owner"))
    _ = try await db.insert(Membership.Draft(userID: user.id, groupID: groups[1].id, role: "member"))
    #expect(membership.id == Membership.ID(userID: user.id, groupID: groups[0].id))
    #expect(try await db.find(Membership.self, id: membership.id) == membership)
    #expect(try await db.require(Membership.self, id: membership.id) == membership)
    #expect(try await db.exists(Membership.self, id: membership.id))
    let unknown = Membership.ID(userID: 99, groupID: groups[0].id)
    #expect(try await db.find(Membership.self, id: unknown) == nil)
    #expect(try await db.exists(Membership.self, id: unknown) == false)
    let missing = await Support.error { _ = try await db.require(Membership.self, id: unknown) }
    #expect(missing as? LoomORMError == .notFound(entity: "membership", id: "\(unknown)"))

    var changed = membership
    changed.role = "admin"
    #expect(try await db.update(changed) == changed)
    #expect(
      try await Support.strings(#"SELECT "role" FROM "membership" ORDER BY "group_id""#, on: db) == ["admin", "member"]
    )
    let patched = try await db.update(Membership.self, id: membership.id) { $0.role = .set("guest") }
    #expect(patched.role == "guest")
    #expect(patched.id == membership.id)

    #expect(try await db.delete(Membership.self, id: membership.id))
    #expect(try await db.delete(Membership.self, id: membership.id) == false)
    #expect(try await Support.count("membership", on: db) == 1)
  }

  /// `02` §11 `findIDsRowValueIN`, §6.7 rule 3: a row value on the left, a `VALUES` list on the right, never a
  /// parenthesised list of row values; results in input order.
  @Test func findIDsRowValueIN() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let memberships = try await SpSupport.insertMemberships(501, on: db)
    let select = #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership""#
    let keys = #"WHERE ("membership"."user_id", "membership"."group_id") IN "#

    // Two ids: one statement, since `Membership` has no relationships.
    let two = [memberships[7].id, memberships[3].id]
    let (pair, recording) = try await db.recordingExecutedSQL { try await db.find(Membership.self, ids: two) }
    #expect(pair == [memberships[7], memberships[3]])
    #expect(recording == ["\(select) \(keys)(VALUES (?, ?), (?, ?))"])
    #expect(recording.allSatisfy { $0.contains("IN (VALUES (?, ?), (?, ?))") && !$0.contains("IN ((") })

    // 501 ids, in reverse order: two chunks in one deferred transaction.
    let reversed = Array(memberships.reversed())
    let (all, chunked) = try await db.recordingExecutedSQL {
      try await db.find(Membership.self, ids: reversed.map(\.id))
    }
    #expect(all == reversed)
    #expect(chunked.count == 4)
    #expect(chunked.first == "BEGIN DEFERRED TRANSACTION")
    #expect(chunked.last == "COMMIT TRANSACTION")
    let lists = chunked.dropFirst().dropLast()
    #expect(lists.map(SpSupport.placeholders) == [1000, 2])
    #expect(lists.allSatisfy { $0.hasPrefix("\(select) \(keys)(VALUES (?, ?)") && !$0.contains("IN ((") })
    #expect(lists.last == "\(select) \(keys)(VALUES (?, ?))")
  }

  /// `02` §11 `deleteIDsRowValueIN`: three ids, one unknown, delete two rows with the same `VALUES` form.
  @Test func deleteIDsRowValueIN() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let memberships = try await SpSupport.insertMemberships(4, on: db)
    let ids = [memberships[0].id, Membership.ID(userID: 77, groupID: 78), memberships[2].id]
    let (deleted, recording) = try await db.recordingExecutedSQL { try await db.delete(Membership.self, ids: ids) }
    #expect(deleted == 2)
    // Three keys padded to the bucket of four.
    #expect(
      recording == [
        #"DELETE FROM "membership" WHERE ("membership"."user_id", "membership"."group_id") IN "#
          + "(VALUES (?, ?), (?, ?), (?, ?), (?, ?)) RETURNING 1"
      ]
    )
    #expect(try await db.find(Membership.self, ids: memberships.map(\.id)) == [memberships[1], memberships[3]])
  }

  /// `02` §11 `keyColumnsNamedLikeBindParameters` (`01` §6.8): a key made of `index`, `stmt` and `result` round-trips.
  @Test func keyColumnsNamedLikeBindParametersRoundTrip() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let slots = try await db.insert(contentsOf: [
      Slot.Draft(index: 1, stmt: "a", result: 2, value: "one"),
      Slot.Draft(index: 1, stmt: "b", result: 2, value: "two"),
      Slot.Draft(index: 2, stmt: "a", result: 3, value: "three"),
    ])
    #expect(slots[1].id == Slot.ID(index: 1, stmt: "b", result: 2))
    #expect(try await db.find(Slot.self, id: slots[1].id) == slots[1])
    #expect(try await db.find(Slot.self, id: Slot.ID(index: 2, stmt: "b", result: 2)) == nil)
    let (found, recording) = try await db.recordingExecutedSQL {
      try await db.find(Slot.self, ids: [slots[2].id, slots[0].id])
    }
    #expect(found == [slots[2], slots[0]])
    #expect(
      recording.allSatisfy {
        $0.hasSuffix(#"WHERE ("slot"."index", "slot"."stmt", "slot"."result") IN (VALUES (?, ?, ?), (?, ?, ?))"#)
      }
    )
    #expect(recording.count == 1)
    var changed = slots[0]
    changed.value = "uno"
    #expect(try await db.update(changed).value == "uno")
    #expect(try await db.delete(Slot.self, ids: slots.map(\.id)) == 3)
  }

  // MARK: FindByIDsTests

  /// `02` §6.7 rule 1: empty input prepares no statement and opens no transaction.
  @Test func emptyInputNoStatement() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await db.insert(User.Draft(name: "ada"))
    let before = db.statementStatistics
    let (counts, recording) = try await db.recordingExecutedSQL {
      let users = try await db.find(User.self, ids: [User.ID]())
      let userFiles = try await db.find(UserFile.self, ids: Set<UserFile.ID>())
      let usages = try await db.find(FileUsage.self, ids: [File.ID]())
      let deleted = try await db.delete(User.self, ids: [User.ID]())
      let composite = try await db.delete(Membership.self, ids: [Membership.ID]())
      return [users.count, userFiles.count, usages.count, deleted, composite]
    }
    #expect(counts == [0, 0, 0, 0, 0])
    #expect(recording.isEmpty)
    #expect(db.statementStatistics == before)
    #expect(try await Support.count("user", on: db) == 1)
  }

  /// `02` §6.7 rule 1 and rule 4: duplicates are dropped, the first occurrence gives the position.
  @Test func deduplicatesAndPreservesOrder() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(5, on: db)
    let ids: [User.ID] = [users[3].id, users[0].id, users[3].id, users[4].id, users[0].id, users[1].id]
    let (found, recording) = try await db.recordingExecutedSQL { try await db.find(User.self, ids: ids) }
    #expect(found == [users[3], users[0], users[4], users[1]])
    // Four distinct keys: a list of four, not of six.
    #expect(recording == [SpSupport.userSelect(4)])

    // `delete(ids:)` counts rows, so a repeated key counts once.
    let (deleted, deletion) = try await db.recordingExecutedSQL {
      try await db.delete(User.self, ids: [users[2].id, users[2].id, users[2].id])
    }
    #expect(deleted == 1)
    #expect(deletion == [SpSupport.userDelete(1)])
  }

  /// `02` §6.7 rule 4: ids with no row are skipped.
  @Test func missingIDsOmitted() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    #expect(
      try await db.find(User.self, ids: [900, rows.users[1].id, 901, rows.users[0].id]) == [
        rows.users[1], rows.users[0],
      ]
    )
    #expect(try await db.find(User.self, ids: [900, 901]).isEmpty)
    let found = try await db.find(UserFile.self, ids: [UserFile.ID(), rows.userFiles[2].id, UserFile.ID()])
    #expect(found.map(\.id) == [rows.userFiles[2].id])
    #expect(found.first?.file == rows.files[0])
  }

  /// `02` §6.7 rule 2: 1 001 ids are three `SELECT` statements with lists of 500, 500 and 1.
  @Test func chunksAt500() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(1001, on: db)
    let ids = users.map(\.id).reversed()
    let (found, recording) = try await db.recordingExecutedSQL { try await db.find(User.self, ids: Array(ids)) }
    #expect(found == users.reversed())
    #expect(
      recording == [
        "BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(500), SpSupport.userSelect(500), SpSupport.userSelect(1),
        "COMMIT TRANSACTION",
      ]
    )
  }

  /// `02` §6.7 rule 2: three ids render a list of four. The fourth parameter is the last id again; a list bound
  /// short would hold `NULL` there and a list bound long would fail, and neither changes the rows, so the case
  /// asserts the text and the result.
  @Test func paddingRepeatsLastID() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(6, on: db)
    let ids = [users[4].id, users[1].id, users[2].id]
    let (found, recording) = try await db.recordingExecutedSQL { try await db.find(User.self, ids: ids) }
    #expect(found == [users[4], users[1], users[2]])
    #expect(recording == [SpSupport.userSelect(4)])
    #expect(recording.map(SpSupport.placeholders) == [4])

    let (deleted, deletion) = try await db.recordingExecutedSQL { try await db.delete(User.self, ids: ids) }
    #expect(deleted == 3)
    #expect(deletion == [SpSupport.userDelete(4)])
    #expect(try await db.find(User.self, ids: users.map(\.id)) == [users[0], users[3], users[5]])
  }

  /// `02` §6.7 rule 2 and rule 6: every chunk is padded to one of ten sizes, so a table has at most ten `IN`-list
  /// texts per statement shape in the statement cache.
  @Test func listsArePaddedToTheTenBucketSizes() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(3, on: db)
    let buckets = [1, 2, 4, 8, 16, 32, 64, 128, 256, 500]
    let ids = (1...500).map { User.ID(rawValue: $0) }

    let before = db.statementStatistics.prepares
    var sizes: [Int] = []
    for count in 1...500 {
      let (found, recording) = try await db.recordingExecutedSQL {
        try await db.find(User.self, ids: ids.prefix(count))
      }
      #expect(found == Array(users.prefix(count)))
      #expect(recording.count == 1)
      let size = recording.first.map(SpSupport.placeholders) ?? 0
      #expect(recording == [SpSupport.userSelect(size)])
      #expect(size == buckets.first { $0 >= count })
      sizes.append(size)
    }
    #expect(Set(sizes) == Set(buckets))
    // Ten texts, each prepared once.
    #expect(db.statementStatistics.prepares - before == 10)

    // The first count of each bucket and the last, for `delete(ids:)`: ids no row has.
    var deleteSizes: [Int] = []
    for count in [1, 2, 3, 4, 5, 8, 9, 16, 17, 32, 33, 64, 65, 128, 129, 256, 257, 500] {
      let missing = (0..<count).map { User.ID(rawValue: 10_000 + $0) }
      let (deleted, recording) = try await db.recordingExecutedSQL { try await db.delete(User.self, ids: missing) }
      #expect(deleted == 0)
      let size = recording.first.map(SpSupport.placeholders) ?? 0
      #expect(recording == [SpSupport.userDelete(size)])
      #expect(size == buckets.first { $0 >= count })
      deleteSizes.append(size)
    }
    #expect(Set(deleteSizes) == Set(buckets))
    #expect(try await Support.count("user", on: db) == 3)
  }

  /// `02` §6.7 rule 4: one `loadRelationships` over the union of all chunks, so one `file` batch.
  @Test func relationshipsLoadedOnce() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let (files, userFiles) = try await SpSupport.insertUserFiles(1001, on: db)
    let (found, recording) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, ids: userFiles.map(\.id))
    }
    #expect(found.map(\.id) == userFiles.map(\.id))
    #expect(found.enumerated().allSatisfy { $0.element.file == files[$0.offset % 2] })
    #expect(found[0].attributes.map(\.key) == ["a", "b"])
    #expect(found[1000].attributes.map(\.key) == ["z"])
    #expect(found[1...999].allSatisfy { $0.attributes.isEmpty })

    let parents = recording.filter { $0.contains(#"FROM "user_file""#) }
    #expect(parents.map(SpSupport.placeholders) == [500, 500, 1])
    // Two distinct files over 1 001 parents: one statement with the bucket of two.
    let fileBatches = recording.filter { $0.contains(#"FROM "file""#) }
    #expect(fileBatches == [#"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN (?, ?)"#])
    // The to-many batch has 1 001 parent keys of its own to chunk.
    let attributeBatches = recording.filter { $0.contains(#"FROM "attributes""#) }
    #expect(attributeBatches.map(SpSupport.placeholders) == [500, 500, 1])
    #expect(recording.count == 9)
  }

  /// `02` §6.7 rule 5: the sum of the `RETURNING 1` rows; one chunk is one autocommit statement.
  @Test func deleteIDsReturnsCount() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(1001, on: db)
    let some = [users[1].id, 5000, users[3].id, users[1].id]
    let (deleted, single) = try await db.recordingExecutedSQL { try await db.delete(User.self, ids: some) }
    #expect(deleted == 2)
    #expect(single == [SpSupport.userDelete(4)])
    #expect(try await db.delete(User.self, ids: some) == 0)

    // Several chunks run inside `write {}`: 999 of the 1 001 keys still have a row.
    let (rest, chunked) = try await db.recordingExecutedSQL { try await db.delete(User.self, ids: users.map(\.id)) }
    #expect(rest == 999)
    #expect(
      chunked == [
        "BEGIN IMMEDIATE TRANSACTION", SpSupport.userDelete(500), SpSupport.userDelete(500), SpSupport.userDelete(1),
        "COMMIT TRANSACTION",
      ]
    )
    #expect(try await Support.count("user", on: db) == 0)
  }

  /// `02` §6.7 rule 4: every chunk and the relationship batches between one `BEGIN DEFERRED TRANSACTION` and one
  /// `COMMIT TRANSACTION`, the texts LoomCore issues, and no second pair.
  @Test func runsInsideOneTransaction() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let (_, userFiles) = try await SpSupport.insertUserFiles(501, on: db)
    let (found, recording) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, ids: userFiles.map(\.id))
    }
    #expect(found.count == 501)
    #expect(recording.first == "BEGIN DEFERRED TRANSACTION")
    #expect(recording.last == "COMMIT TRANSACTION")
    #expect(SpSupport.transactionStatements(recording) == ["BEGIN DEFERRED TRANSACTION", "COMMIT TRANSACTION"])
    let between = recording.dropFirst().dropLast()
    // Two parent chunks, one `file` batch, two `attributes` batches.
    #expect(between.count == 5)
    #expect(between.allSatisfy { $0.hasPrefix("SELECT ") })
    #expect(between.prefix(2).allSatisfy { $0.contains(#"FROM "user_file""#) })

    // A single chunk of a type with relationships is a transaction as well.
    let (_, small) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, ids: [userFiles[0].id, userFiles[1].id])
    }
    #expect(small.count == 5)
    #expect(SpSupport.transactionStatements(small) == ["BEGIN DEFERRED TRANSACTION", "COMMIT TRANSACTION"])
    // No row found: the parent statement alone, still inside the transaction that was opened for it.
    let (none, empty) = try await db.recordingExecutedSQL { try await db.find(UserFile.self, ids: [UserFile.ID()]) }
    #expect(none.isEmpty)
    #expect(empty.count == 3)
  }

  /// `02` §6.7 rule 4: inside a transaction of the calling task `find(ids:)` opens nothing, not even a savepoint.
  @Test func noSavepointInsideCallerTransaction() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let (_, userFiles) = try await SpSupport.insertUserFiles(501, on: db)
    let ids = userFiles.map(\.id)

    let (readCount, inRead) = try await db.read { db in
      try await db.recordingExecutedSQL { try await db.find(UserFile.self, ids: ids).count }
    }
    let (writeCount, inWrite) = try await db.write { db in
      try await db.recordingExecutedSQL { try await db.find(UserFile.self, ids: ids).count }
    }
    let (transactionCount, inTransaction) = try await db.transaction(kind: .deferred) { db in
      try await db.recordingExecutedSQL { try await db.find(UserFile.self, ids: ids).count }
    }
    let counts: [Int] = [readCount, writeCount, transactionCount]
    #expect(counts == [501, 501, 501])
    for recording in [inRead, inWrite, inTransaction] {
      #expect(recording.count == 5)
      #expect(SpSupport.transactionStatements(recording).isEmpty)
      #expect(recording.allSatisfy { $0.hasPrefix("SELECT ") })
    }
  }

  /// `02` §6.7 rule 4: one chunk of a type without relationships is a single statement and opens no transaction.
  @Test func singleChunkWithoutRelationshipsOpensNothing() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(3, on: db)
    let (found, recording) = try await db.recordingExecutedSQL {
      try await db.find(User.self, ids: users.map(\.id))
    }
    #expect(found == users)
    #expect(recording == [SpSupport.userSelect(4)])
    // 500 ids are still one chunk.
    let (_, full) = try await db.recordingExecutedSQL {
      try await db.find(User.self, ids: (1...500).map { User.ID(rawValue: $0) })
    }
    #expect(full == [SpSupport.userSelect(500)])
  }

  /// `02` §3, §11 `acceptsSendableCollections`: every standard collection of ids crosses to `DatabaseActor`. (The
  /// non-`Sendable` collection type is a `CompileFailTests` case and not part of this suite.)
  @Test func acceptsSendableCollections() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(8, on: db)
    let array: [User.ID] = [users[1].id, users[0].id]
    let set: Set<User.ID> = [users[0].id, users[1].id]
    let slice: ArraySlice<User.ID> = users.map(\.id)[0..<2]
    let dictionary: [User.ID: String] = [users[0].id: "a", users[1].id: "b"]

    let expected = Set(users[0..<2].map(\.id))
    #expect(try await db.find(User.self, ids: array) == [users[1], users[0]])
    #expect(Set(try await db.find(User.self, ids: set).map(\.id)) == expected)
    #expect(try await db.find(User.self, ids: slice) == [users[0], users[1]])
    #expect(Set(try await db.find(User.self, ids: dictionary.keys).map(\.id)) == expected)
    #expect(try await db.find(User.self, ids: set).count == 2)

    #expect(try await db.delete(User.self, ids: array) == 2)
    #expect(try await db.delete(User.self, ids: Set([users[2].id, users[3].id])) == 2)
    #expect(try await db.delete(User.self, ids: users.map(\.id)[4..<6]) == 2)
    #expect(try await db.delete(User.self, ids: [users[6].id: 1, users[7].id: 2].keys) == 2)
    #expect(try await Support.count("user", on: db) == 0)
  }

  /// `02` §6.7 rule 5: several chunks run inside `write {}`, so a failing second chunk undoes the first; inside a
  /// transaction of the caller the scope is a savepoint.
  @Test func deleteIDsSeveralChunksIsAtomic() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let users = try await SpSupport.insertUsers(501, on: db)
    let file = try await db.insert(File.Draft(path: "/a"))
    // The row that makes the second chunk fail: `user_file.user_id` restricts the delete of user 501.
    _ = try await db.insert(UserFile.Draft(userID: users[500].id, fileID: file.id, size: 1, count: 1))
    let ids = users.map(\.id)
    let restricted = LoomORMError.foreignKeyViolation(message: "FOREIGN KEY constraint failed")

    let (error, recording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.delete(User.self, ids: ids) }
    }
    #expect(error as? LoomORMError == restricted)
    #expect(
      recording == [
        "BEGIN IMMEDIATE TRANSACTION", SpSupport.userDelete(500), SpSupport.userDelete(1), "ROLLBACK TRANSACTION",
      ]
    )
    #expect(try await Support.count("user", on: db) == 501)

    // Inside the caller's `write {}`: a savepoint, rolled back alone; the caller's own row stays.
    let (inner, nested) = try await db.write { db in
      _ = try await db.insert(User.Draft(name: "outer"))
      return await db.recordingExecutedSQL {
        await Support.error { _ = try await db.delete(User.self, ids: ids) }
      }
    }
    #expect(inner as? LoomORMError == restricted)
    #expect(nested.count == 5)
    #expect(nested.first?.hasPrefix("SAVEPOINT ") == true)
    #expect(Array(nested[1...2]) == [SpSupport.userDelete(500), SpSupport.userDelete(1)])
    #expect(nested[3].hasPrefix("ROLLBACK TO SAVEPOINT "))
    #expect(nested[4].hasPrefix("RELEASE SAVEPOINT "))
    #expect(nested.allSatisfy { !$0.hasPrefix("BEGIN") })
    #expect(try await Support.count("user", on: db) == 502)

    // The first chunk alone is one autocommit statement and deletes its rows.
    let (deleted, single) = try await db.recordingExecutedSQL { try await db.delete(User.self, ids: ids.prefix(500)) }
    #expect(deleted == 500)
    #expect(single == [SpSupport.userDelete(500)])
  }

  /// `02` §6.7 rule 6: one renderer, so `find(File.self, ids:)` with two ids and the to-one batch that loads two
  /// `File` rows execute the same text and share one cache entry. (The plan's "`UserFile` fetch" is a `Query` of
  /// Phase 4; `find(UserFile.self, ids:)` runs the same relationship batch.)
  @Test func sharesStatementWithRelationshipBatch() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let text = #"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN (?, ?)"#

    let before = db.statementStatistics.prepares
    let (files, first) = try await db.recordingExecutedSQL {
      try await db.find(File.self, ids: [rows.files[0].id, rows.files[1].id])
    }
    #expect(files == rows.files)
    #expect(first == [text])
    #expect(db.statementStatistics.prepares - before == 1)

    // Two parents that reference the two files.
    let (userFiles, second) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, ids: [rows.userFiles[0].id, rows.userFiles[1].id])
    }
    #expect(userFiles.map(\.file) == [rows.files[0], rows.files[1]])
    #expect((first + second).filter { $0 == text }.count == 2)
    // The parent statement and the `attributes` batch are new; the `file` text is not prepared again.
    #expect(second.count == 5)
    #expect(db.statementStatistics.prepares - before == 3)
  }

  // MARK: ForeignKeyInferenceTests

  /// `02` §11 `selfReferenceSpellings`: a child inserts through `Draft(parentID: root.id)`; deleting a node that
  /// has children is refused. (The three spellings of the column type are compared in Phase 1.)
  @Test func selfReferenceInsertsAndRestrictsTheParentDelete() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let root = try await db.insert(SpNode.Draft(parentID: nil, name: "root"))
    let child = try await db.insert(SpNode.Draft(parentID: root.id, name: "child"))
    #expect(child.parentID == root.id)
    #expect(child.children.isEmpty)
    #expect(try await db.find(SpNode.self, id: root.id)?.children.map(\.name) == ["child"])

    let error = await Support.error { _ = try await db.delete(SpNode.self, id: root.id) }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    let orphan = await Support.error { _ = try await db.insert(SpNode.Draft(parentID: 99, name: "orphan")) }
    #expect(orphan as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    #expect(try await db.delete(child))
    #expect(try await db.delete(root))
  }

  /// `02` §6.9, §11 `sharedKeyIsAForeignKey`: a table keyed by another record's id.
  @Test func sharedKeyIsAForeignKey() async throws {
    #expect(SpFileMeta.primaryKeyColumns == ["id"])
    #expect(SpFileMeta.foreignKeys.count == 1)
    #expect(SpFileMeta.foreignKeys.first.map { ObjectIdentifier($0.target) } == ObjectIdentifier(File.self))
    #expect(SpFileMeta.foreignKeys.first?.column == "id")

    let db = try await SpSupport.open()
    defer { db.close() }
    let files = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
    let meta = try await db.insert(SpFileMeta.Draft(id: files[0].id, note: "first"))
    #expect(meta.id == files[0].id)
    #expect(meta.file == nil)
    // The row is stored under the file's key, and `file` loads through the key column itself.
    let found = try #require(try await db.find(SpFileMeta.self, id: files[0].id))
    #expect(found.note == "first")
    #expect(found.file == files[0])
    #expect(try await db.exists(SpFileMeta.self, id: files[1].id) == false)
    #expect(try await db.find(SpFileMeta.self, ids: [files[1].id, files[0].id]).map(\.note) == ["first"])

    // No file with that key: the foreign key refuses the row.
    let error = await Support.error { _ = try await db.insert(SpFileMeta.Draft(id: File.ID(), note: "none")) }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    #expect(try await db.delete(SpFileMeta.self, ids: [files[0].id, files[1].id]) == 1)
    #expect(try await Support.count("file", on: db) == 2)
  }

  /// `02` §6.4 rule 6, §11 `sharedIntegerKeyIsExplicit`: `insert(UserProfile.Draft(id: user.id, …))` stores the row
  /// under the user's key.
  @Test func sharedIntegerKeyIsExplicit() async throws {
    #expect(UserProfile.primaryKeyIsRowID == false)
    #expect(UserProfile.rowID(of: 40) == nil)
    #expect(try UserProfile.schema.createTableSQL().contains(#""id" INTEGER PRIMARY KEY"#))

    let db = try await SpSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(id: 40, name: "ada"))
    let profile = try await db.insert(UserProfile.Draft(id: user.id, bio: "hello"))
    #expect(profile.id == user.id)
    #expect(try await db.find(UserProfile.self, id: 40) == profile)
    #expect(try await db.require(UserProfile.self, id: user.id).bio == "hello")
    #expect(try await Support.scalar(Int.self, #"SELECT "id" FROM "user_profile""#, on: db) == 40)
    // The key is the user's: a profile for a user that does not exist is refused, never assigned a rowid.
    let error = await Support.error { _ = try await db.insert(UserProfile.Draft(id: 41, bio: "nobody")) }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    let patched = try await db.update(UserProfile.self, id: user.id) { $0.bio = .set("changed") }
    #expect(patched.bio == "changed")
    #expect(try await db.find(User.self, id: user.id)?.name == "ada")
  }

  /// `02` §6.9, §11 `referencesNoneStillLoadsToOne`: the column has no foreign key and still loads `file`; it is not
  /// accepted as a to-many inverse.
  @Test func referencesNoneStillLoadsToOne() async throws {
    #expect(SpSoftLink.foreignKeys.isEmpty)
    #expect(SpSoftLink.schema.foreignKeys.isEmpty)

    // The schema leaves `SpCollector` out: DEBUG validation resolves every relationship of the schema at `open`.
    let db = try await SpSupport.open()
    defer { db.close() }
    let file = try await db.insert(File.Draft(path: "/a"))
    let link = try await db.insert(SpSoftLink.Draft(fileID: file.id, collectorID: nil))
    // No constraint: a link to a file that does not exist is stored, and loads `nil`.
    let dangling = try await db.insert(SpSoftLink.Draft(fileID: File.ID(), collectorID: nil))
    #expect(try await db.find(SpSoftLink.self, id: link.id)?.file == file)
    #expect(try await db.require(SpSoftLink.self, id: dangling.id).file == nil)
    #expect(try await db.find(SpSoftLink.self, ids: [dangling.id, link.id]).map(\.file) == [nil, file])

    // The to-many side, on a database opened with LoomCore alone, where nothing validated the schema.
    let plain = try Database.openInMemory()
    defer { plain.close() }
    for table in [SpCollector.schema, SpSoftLink.schema] {
      try await plain.exec(raw: try table.createTableSQL())
    }
    let collector = try await plain.insert(SpCollector.Draft())
    let error = await Support.error { _ = try await plain.find(SpCollector.self, id: collector.id) }
    #expect(error as? LoomORMError == .unresolvedRelationship(parent: "sp_collector", property: "links"))
  }

  /// `02` §11 `restrictBlocksParentDelete`: the default action is `RESTRICT`.
  @Test func restrictBlocksParentDelete() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let restricted = LoomORMError.foreignKeyViolation(message: "FOREIGN KEY constraint failed")
    let byID = await Support.error { _ = try await db.delete(User.self, id: rows.users[0].id) }
    #expect(byID as? LoomORMError == restricted)
    let byRow = await Support.error { _ = try await db.delete(rows.files[0]) }
    #expect(byRow as? LoomORMError == restricted)
    let byIDs = await Support.error { _ = try await db.delete(File.self, ids: rows.files.map(\.id)) }
    #expect(byIDs as? LoomORMError == restricted)
    #expect(try await Support.count("user", on: db) == 3)
    #expect(try await Support.count("file", on: db) == 2)
    // A user without files is deleted.
    #expect(try await db.delete(User.self, id: rows.users[2].id))
  }

  /// `02` §6.4, §11 `rowidKeyAssignedOnInsert`: a draft without a key gets the next rowid; `insert(row)` keeps the
  /// key it is given.
  @Test func rowidKeyAssignedOnInsert() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    #expect(try await db.insert(User.Draft(name: "a")).id == 1)
    #expect(try await db.insert(User.Draft(name: "b")).id == 2)
    #expect(try await db.insert(User(id: 10, name: "c")).id == 10)
    #expect(try await db.insert(User.Draft(id: 20, name: "d")).id == 20)
    #expect(try await db.insert(User.Draft(name: "e")).id == 21)
    #expect(try await db.find(User.self, ids: [10, 1, 21]).map(\.name) == ["c", "a", "e"])
    // Bare integer keys behave the same.
    #expect(try await db.insert(Counter.Draft(hits: 1)).id == 1)
    #expect(try await db.insert(Counter(id: 7, hits: 2)).id == 7)
    #expect(try await db.find(Counter.self, id: 7)?.hits == 2)
  }

  /// `02` §6.3 rule 5, §11 `uuidKeyDefaultFollowsSpelling`: the two spellings the macro recognises get a fresh key
  /// by default; the three it does not each insert with an explicit key. (Building those drafts without a key is a
  /// `CompileFailTests` case.)
  @Test func uuidKeyDefaultFollowsSpelling() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let qualified = try await db.insert(contentsOf: [SpQualifiedUUID.Draft(label: "a"), .init(label: "b")])
    #expect(qualified[0].id != qualified[1].id)
    #expect(try await db.find(SpQualifiedUUID.self, id: qualified[1].id) == qualified[1])
    let plain = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
    #expect(plain[0].id != plain[1].id)

    let key = UUID()
    let aliased = try await db.insert(SpAliasedKey.Draft(id: SpAliasedKey.ID(rawValue: key), label: "aliased"))
    #expect(aliased.id.rawValue == key)
    #expect(try await db.find(SpAliasedKey.self, id: aliased.id) == aliased)
    let bare = try await db.insert(SpBareUUID.Draft(id: key, label: "bare"))
    #expect(try await db.find(SpBareUUID.self, id: key) == bare)
    #expect(try await db.find(SpBareUUID.self, ids: [UUID(), key]) == [bare])
    let token = try await db.insert(SpTokenKey.Draft(token: key, label: "token"))
    #expect(token.id == key)
    #expect(try await db.require(SpTokenKey.self, id: key) == token)
    #expect(try await db.delete(SpTokenKey.self, ids: [key]) == 1)
    // Each key is stored as a 16-byte blob.
    for table in ["sp_qualified_uuid", "sp_aliased_key", "sp_bare_uuid"] {
      let stored = try await Support.strings(
        #"SELECT DISTINCT typeof("id") || length("id") FROM \#(quotedSQLIdentifier(table))"#,
        on: db
      )
      #expect(stored == ["blob16"])
    }
  }

  // MARK: IdentifiedViewTests

  /// `02` §6.13 rule 1, §11 `findOnView`: `find` returns the aggregated row; `exists` and `require` behave as for
  /// tables, and so does `find(ids:)`.
  @Test func findOnView() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let unused = try await db.insert(File.Draft(path: "/unused"))

    let (usage, recording) = try await db.recordingExecutedSQL {
      try await db.find(FileUsage.self, id: rows.files[0].id)
    }
    #expect(usage == FileUsage(id: rows.files[0].id, totalSize: 50))
    // A view has no relationships: one statement, no transaction.
    #expect(recording == [FileUsage.selectByIDSQL])
    #expect(try await db.find(FileUsage.self, id: unused.id) == nil)

    #expect(try await db.exists(FileUsage.self, id: rows.files[1].id))
    #expect(try await db.exists(FileUsage.self, id: unused.id) == false)
    let (_, probe) = try await db.recordingExecutedSQL { try await db.exists(FileUsage.self, id: unused.id) }
    #expect(probe == [FileUsage.existsByIDSQL])

    #expect(try await db.require(FileUsage.self, id: rows.files[1].id).totalSize == 20)
    let missing = await Support.error { _ = try await db.require(FileUsage.self, id: unused.id) }
    #expect(missing as? LoomORMError == .notFound(entity: "v_file_usage", id: "\(unused.id)"))

    let ids = [rows.files[1].id, unused.id, rows.files[0].id, rows.files[1].id]
    let (usages, list) = try await db.recordingExecutedSQL { try await db.find(FileUsage.self, ids: ids) }
    #expect(usages.map(\.totalSize) == [20, 50])
    #expect(usages.map(\.id) == [rows.files[1].id, rows.files[0].id])
    #expect(
      list == [
        #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" "#
          + #"WHERE "v_file_usage"."id" IN (?, ?, ?, ?)"#
      ]
    )
  }

  /// `02` §6.13 rule 2, §11 `duplicateKeyReturnsFirst`: a view that yields two rows per key. `find` and `require`
  /// return one row, and DEBUG builds log one fault per view type, which names the view and its key column and
  /// never the key value. (The fault is logged once per type in a process: this is the only case that reads
  /// `SpFileRows` and `SpFileCounts` through `find`.)
  @Test func duplicateKeyReturnsFirst() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let key = rows.files[0].id
    // `rows.userFiles[0]` and `[2]` are on the first file.
    let sizes = [rows.userFiles[0].size, rows.userFiles[2].size]
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sp_v_file_rows""#, on: db) == 3)

    let (found, warnings) = try await Support.recordingWarnings {
      let first = try await db.find(SpFileRows.self, id: key)
      let second = try await db.require(SpFileRows.self, id: key)
      // A key with one row is no fault.
      let single = try await db.find(SpFileRows.self, id: rows.files[1].id)
      return [first, second, single]
    }
    let first = try #require(found[0])
    #expect(first.id == key)
    #expect(sizes.contains(first.size))
    #expect(found[1] == first)
    #expect(found[2] == SpFileRows(id: rows.files[1].id, size: rows.userFiles[1].size))
    #expect(try await db.exists(SpFileRows.self, id: key))

    // A second view type logs its own fault, once.
    let (counts, more) = try await Support.recordingWarnings {
      let first = try await db.find(SpFileCounts.self, id: key)
      let second = try await db.find(SpFileCounts.self, id: key)
      let again = try await db.find(SpFileRows.self, id: key)
      return (first, second, again?.id)
    }
    #expect(counts.0 != nil && counts.0 == counts.1)
    #expect(counts.2 == key)

    #if DEBUG
    #expect(warnings.count == 1)
    #expect(more.count == 1)
    let fault = try #require(warnings.first)
    #expect(fault.contains("sp_v_file_rows"))
    #expect(fault.contains("(id)"))
    #expect(more.first?.contains("sp_v_file_counts") == true)
    for text in warnings + more {
      let lowered = text.lowercased()
      #expect(!lowered.contains(key.rawValue.uuidString.lowercased()))
      #expect(!lowered.contains(key.rawValue.uuidString.lowercased().replacingOccurrences(of: "-", with: "")))
      #expect(!text.contains("\(key)"))
      #expect(!text.contains("File#"))
    }
    #else
    #expect(warnings.isEmpty && more.isEmpty)
    #endif
  }

  /// `02` §6.13 rule 2: `find(ids:)` keeps the first row per key, in input order.
  @Test func findIDsOnAViewKeepsTheFirstRowPerKey() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let ids = [rows.files[1].id, File.ID(), rows.files[0].id]
    let (found, recording) = try await db.recordingExecutedSQL { try await db.find(SpFileSizes.self, ids: ids) }
    #expect(found.map(\.id) == [rows.files[1].id, rows.files[0].id])
    #expect(found.first?.size == rows.userFiles[1].size)
    #expect([rows.userFiles[0].size, rows.userFiles[2].size].contains(try #require(found.last).size))
    #expect(recording.count == 1)
    // What SQLite produces first for that key is what `find(ids:)` kept.
    let padded = ids + [rows.files[0].id]
    let binder: Database.ManagedBinder = { stmt, index in
      for id in padded {
        try id.bind(to: stmt, at: &index)
      }
    }
    let sql = #"SELECT "size" FROM "sp_v_file_sizes" WHERE "sp_v_file_sizes"."id" IN (?, ?, ?, ?)"#
    let firstProduced = try await db.query(raw: sql, binder: binder) { stmt, index, _ in
      try Int.column(of: stmt, at: &index)
    }
    #expect(firstProduced.count == 3)
    let sizesOfFirstFile = firstProduced.filter { $0 != rows.userFiles[1].size }
    #expect(found.last?.size == sizesOfFirstFile.first)
  }
}

// MARK: - Support

/// The rows of the running example that the Phase 3 suites of this part of the plan share.
struct SpRows: Sendable {
  var users: [User]
  var files: [File]
  var userFiles: [UserFile]
  var attributes: [Attributes]
}

/// What the suites `IdentifierWriteTests`, `ModelWriteTests`, `RelationshipFindTests`, `SeedWriteTests` and
/// `DatabaseWriteTests` share.
@DatabaseActor
enum SpSupport {
  static let tables: [any TableRecord.Type] = [
    User.self, File.self, UserFile.self, Attributes.self, Group.self, Membership.self, Slot.self, Counter.self,
    UserProfile.self, AuditEntry.self, SpNode.self, SpNames.Owner.self, SpNames.Pet.self, SpFileMeta.self,
    SpQualifiedUUID.self, SpAliasedKey.self, SpBareUUID.self, SpTokenKey.self, SpSoftLink.self,
  ]
  static let views: [any ViewRecord.Type] = [
    CustomerEvent.self, FileUsage.self, SpFileRows.self, SpFileCounts.self, SpFileSizes.self,
  ]
  static let schema = Schema(tables: tables, views: views)

  /// An in-memory database opened by Loom with every table and view of `schema`.
  static func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  /// The number of parameters of a statement.
  nonisolated static func placeholders(_ sql: String) -> Int {
    sql.count { $0 == "?" }
  }

  /// The statements LoomCore issues for a transaction or a savepoint.
  nonisolated static func transactionStatements(_ recording: [String]) -> [String] {
    recording.filter { sql in
      ["BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE"].contains { sql.hasPrefix($0) }
    }
  }

  /// The text of `find(User.self, ids:)` for a list of `count` (`02` §5.3).
  nonisolated static func userSelect(_ count: Int) -> String {
    #"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (\#(list(count)))"#
  }

  /// The text of `delete(User.self, ids:)` for a list of `count`.
  nonisolated static func userDelete(_ count: Int) -> String {
    #"DELETE FROM "user" WHERE "user"."id" IN (\#(list(count))) RETURNING 1"#
  }

  nonisolated private static func list(_ count: Int) -> String {
    [String](repeating: "?", count: count).joined(separator: ", ")
  }

  /// `count` users named `u0`, `u1`, …; on an empty table their keys are 1, 2, ….
  static func insertUsers(_ count: Int, on db: Database) async throws -> [User] {
    try await db.insert(contentsOf: (0..<count).map { User.Draft(name: "u\($0)") })
  }

  /// One user in `count` groups.
  static func insertMemberships(_ count: Int, on db: Database) async throws -> [Membership] {
    let user = try await db.insert(User.Draft(name: "ada"))
    let groups = try await db.insert(contentsOf: (0..<count).map { Group.Draft(name: "g\($0)") })
    return try await db.insert(
      contentsOf: groups.map { Membership.Draft(userID: user.id, groupID: $0.id, role: "r\($0.id.rawValue)") }
    )
  }

  /// One user, two files and `count` user files that alternate between the files. The first user file has the
  /// attributes `a` and `b`, the last one `z`.
  static func insertUserFiles(_ count: Int, on db: Database) async throws -> (files: [File], userFiles: [UserFile]) {
    let user = try await db.insert(User.Draft(name: "ada"))
    let files = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
    let userFiles = try await db.insert(
      contentsOf: (0..<count).map { UserFile.Draft(userID: user.id, fileID: files[$0 % 2].id, size: $0, count: 1) }
    )
    if let first = userFiles.first, let last = userFiles.last {
      _ = try await db.insert(contentsOf: [
        Attributes.Draft(userFileID: first.id, key: "a", value: "1"),
        Attributes.Draft(userFileID: first.id, key: "b", value: "2"),
        Attributes.Draft(userFileID: last.id, key: "z", value: "3"),
      ])
    }
    return (files, userFiles)
  }

  /// Three users, two files, three user files (the first and the third on the first file) and three attributes
  /// (two on the first user file, one on the third). `v_file_usage` is 50 for the first file and 20 for the second.
  /// The third user has no file.
  static func insertRunningRows(on db: Database) async throws -> SpRows {
    let users = try await db.insert(contentsOf: ["ada", "grace", "edsger"].map { User.Draft(name: $0) })
    let files = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
    let userFiles = try await db.insert(contentsOf: [
      UserFile.Draft(userID: users[0].id, fileID: files[0].id, size: 10, count: 2),
      UserFile.Draft(userID: users[0].id, fileID: files[1].id, size: 5, count: 4),
      UserFile.Draft(userID: users[1].id, fileID: files[0].id, size: 30, count: 1),
    ])
    let attributes = try await db.insert(contentsOf: [
      Attributes.Draft(userFileID: userFiles[0].id, key: "color", value: "red"),
      Attributes.Draft(userFileID: userFiles[0].id, key: "shape", value: "round"),
      Attributes.Draft(userFileID: userFiles[2].id, key: "color", value: "blue"),
    ])
    return SpRows(users: users, files: files, userFiles: userFiles, attributes: attributes)
  }
}
