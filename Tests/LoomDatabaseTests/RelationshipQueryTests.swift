import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The cases of `05-relationships.md` §11 marked **[query]** (`13-roadmap.md` §2): relationship loading through
/// `Query.fetch()`. `RelationshipFindTests` holds the **[find]** siblings. The database is opened with
/// `Database.openInMemory(configuration:)` and the running schema, as the plan says for a marked case.
@DatabaseActor
@Suite struct RelationshipQueryTests {
  static let parentSelect = #"SELECT \#(QrSQL.uf) FROM "user_file""#

  /// `toOneLoads` **[query]**: three `UserFile`s over two `File`s through `db.from(UserFile.self).fetch()`. The
  /// recording holds `BEGIN DEFERRED TRANSACTION`, the parent statement, the two child statements and
  /// `COMMIT TRANSACTION`, five entries.
  @Test func toOneLoads() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (fetched, recording) = try await db.recordingExecutedSQL { try await db.from(UserFile.self).fetch() }
    #expect(fetched.count == 3)
    let byID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
    #expect(rows.userFiles.map { byID[$0.id]?.file } == [rows.files[0], rows.files[1], rows.files[0]])
    #expect(
      rows.userFiles.map { byID[$0.id]?.attributes } == [Array(rows.attributes[0...1]), [], [rows.attributes[2]]]
    )
    #expect(recording.count == 5)
    #expect(
      recording.map(normalizedSQL) == [
        "BEGIN DEFERRED TRANSACTION",
        Self.parentSelect,
        // One statement per relationship: two distinct files, and three parents in a bucket of four.
        QrSQL.fileLoad(2),
        QrSQL.attributesLoad(4),
        "COMMIT TRANSACTION",
      ]
    )
    // The child texts are the loader's own, verbatim (`05` §5.1).
    #expect(Array(recording[2...3]) == [QrSQL.fileLoad(2), QrSQL.attributesLoad(4)])
    #expect(!db.isInTransaction)
  }

  /// `parentOrderPreserved` **[query]**: parents read with `order(\.size, .desc)` are in that order after loading.
  @Test func parentOrderPreserved() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let fetched = try await db.from(UserFile.self).order(\.size, .desc).fetch()
    #expect(fetched.map(\.size) == [30, 10, 5])
    #expect(fetched.map(\.id) == [rows.userFiles[2].id, rows.userFiles[0].id, rows.userFiles[1].id])
    // Each parent has its own children.
    #expect(fetched.map(\.file) == [rows.files[0], rows.files[0], rows.files[1]])
    #expect(fetched.map(\.attributes) == [[rows.attributes[2]], Array(rows.attributes[0...1]), []])
  }

  /// `emptyParents` **[query]**: `where { $0.size < 0 }` records `BEGIN DEFERRED TRANSACTION`, the parent
  /// statement and `COMMIT TRANSACTION`, and no child statement.
  @Test func emptyParents() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let (fetched, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.size < 0 }.fetch()
    }
    #expect(fetched.isEmpty)
    #expect(
      recording.map(normalizedSQL) == [
        "BEGIN DEFERRED TRANSACTION",
        Self.parentSelect + #" WHERE ("user_file"."size" < ?)"#,
        "COMMIT TRANSACTION",
      ]
    )
    let (one, single) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.size < 0 }.fetchOne()
    }
    #expect(one == nil)
    #expect(single.count == 3)
  }

  /// `consistencyInsideTransaction` **[query]**: inside `db.read {}`, the insert of a child from another task is
  /// blocked by the gate until the read returns, so the fetched parents and children are from one snapshot. A
  /// counter row written with the child shows which state the fetch saw.
  @Test func consistencyInsideTransaction() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    _ = try await db.insert(Counter(id: 1, hits: 0))
    let hits = db.from(Counter.self).select(\.hits).where { $0.id == 1 }
    let childless = rows.userFiles[1].id
    let events = MDEvents()

    let writer = try await db.read { db in
      #expect(try await hits.fetchOne() == 0)
      let writer = Task.detached {
        try await db.write { db in
          _ = try await db.insert(Attributes.Draft(userFileID: childless, key: "late", value: "x"))
          _ = try await db.from(Counter.self).where { $0.id == 1 }.update(\.hits, to: 1)
        }
        events.append("child inserted")
      }
      // Time for the writer to reach the gate; it cannot pass it before the read returns, however long this is.
      try await Task.sleep(for: .milliseconds(50))
      let (parents, recording) = try await db.recordingExecutedSQL {
        try await db.from(UserFile.self).order(\.size).fetch()
      }
      #expect(events.all.isEmpty)
      #expect(parents.map(\.attributes) == [[], Array(rows.attributes[0...1]), [rows.attributes[2]]])
      #expect(SpSupport.transactionStatements(recording).isEmpty)
      #expect(try await hits.fetchOne() == 0)
      #expect(try await db.from(Attributes.self).fetchCount() == 3)
      events.append("read returns")
      return writer
    }
    try await writer.value
    #expect(events.all == ["read returns", "child inserted"])
    // After the read the writer's transaction is visible as a whole: the child and the counter.
    let after = try await db.from(UserFile.self).order(\.size).fetch()
    #expect(after[0].attributes.map(\.key) == ["late"])
    #expect(try await hits.fetchOne() == 1)
  }

  /// `noTransactionWithoutRelationships` **[query]**: fetching `User` opens no transaction; the recording holds
  /// one statement, the `SELECT`.
  @Test func noTransactionWithoutRelationships() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (users, recording) = try await db.recordingExecutedSQL { try await db.from(User.self).order(\.id).fetch() }
    #expect(users == rows.users)
    #expect(recording.map(normalizedSQL) == [#"SELECT \#(QrSQL.user) FROM "user" ORDER BY "user"."id" ASC"#])
    let (_, files) = try await db.recordingExecutedSQL { try await db.from(File.self).fetchOne() }
    #expect(files.map(normalizedSQL) == [#"SELECT \#(QrSQL.file) FROM "file" LIMIT 1"#])
  }

  /// `nestedUsesEnclosing` **[query]**: a fetch recorded inside the body of `write {}` and of `read {}` holds no
  /// statement that starts with `BEGIN` or with `SAVEPOINT`.
  @Test func nestedUsesEnclosing() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let expected = [Self.parentSelect, QrSQL.fileLoad(2), QrSQL.attributesLoad(4)]

    let (inWrite, writeRecording) = try await db.write { db in
      try await db.recordingExecutedSQL { try await db.from(UserFile.self).fetch() }
    }
    #expect(!writeRecording.contains { $0.hasPrefix("BEGIN") || $0.hasPrefix("SAVEPOINT") })
    #expect(writeRecording.map(normalizedSQL) == expected)
    #expect(inWrite.count == 3 && inWrite.allSatisfy { $0.file != nil })

    let (inRead, readRecording) = try await db.read { db in
      try await db.recordingExecutedSQL { try await db.from(UserFile.self).fetch() }
    }
    #expect(!readRecording.contains { $0.hasPrefix("BEGIN") || $0.hasPrefix("SAVEPOINT") })
    #expect(readRecording.map(normalizedSQL) == expected)
    #expect(Set(inRead.map(\.id)) == Set(rows.userFiles.map(\.id)))

    // The enclosing scope is the one transaction of the whole body.
    let (_, whole) = try await db.recordingExecutedSQL {
      try await db.read { db in try await db.from(UserFile.self).fetch() }
    }
    #expect(whole.map(normalizedSQL) == ["BEGIN DEFERRED TRANSACTION"] + expected + ["COMMIT TRANSACTION"])
  }

  /// `otherTasksTransactionDoesNotCount` **[query]**: while another task holds `write {}`, a fetch from this task
  /// waits at the gate and then records its own `BEGIN DEFERRED TRANSACTION`, its statements and
  /// `COMMIT TRANSACTION`.
  @Test func otherTasksTransactionDoesNotCount() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let entered = MDSignal()
    let release = MDSignal()
    let events = MDEvents()

    let holder = Task {
      try await db.write { db in
        _ = try await db.insert(Attributes.Draft(userFileID: rows.userFiles[1].id, key: "held", value: "x"))
        entered.fire()
        await release.wait()
        events.append("holder returns")
      }
    }
    await entered.wait()
    // This task is not in the holder's transaction.
    #expect(!db.isInTransaction)

    let fetcher = Task {
      let result = try await db.recordingExecutedSQL { try await db.from(UserFile.self).order(\.size).fetch() }
      events.append("fetch returns")
      return result
    }
    // Time for the fetch to reach the gate; it cannot pass it before the holder returns, however long this is.
    try await Task.sleep(for: .milliseconds(50))
    #expect(events.all.isEmpty)
    release.fire()

    let (fetched, recording) = try await fetcher.value
    try await holder.value
    #expect(events.all == ["holder returns", "fetch returns"])
    #expect(
      recording.map(normalizedSQL) == [
        "BEGIN DEFERRED TRANSACTION",
        Self.parentSelect + #" ORDER BY "user_file"."size" ASC"#,
        QrSQL.fileLoad(2),
        QrSQL.attributesLoad(4),
        "COMMIT TRANSACTION",
      ]
    )
    // The fetch ran after the holder's commit.
    #expect(fetched[0].attributes.map(\.key) == ["held"])
  }

  /// `excludingRelationships` **[query]**: properties stay `nil` / `[]`; the recording holds one statement, the
  /// `SELECT`.
  @Test func excludingRelationships() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let (fetched, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).excludingRelationships().order(\.size).fetch()
    }
    #expect(fetched.map(\.size) == [5, 10, 30])
    #expect(fetched.allSatisfy { $0.file == nil && $0.attributes.isEmpty })
    #expect(recording.map(normalizedSQL) == [Self.parentSelect + #" ORDER BY "user_file"."size" ASC"#])

    let (one, single) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).order(\.size).excludingRelationships().fetchOne()
    }
    #expect(one?.size == 5 && one?.file == nil && one?.attributes.isEmpty == true)
    #expect(single.count == 1)
  }

  /// `projectionsDoNotLoad` **[query]**: `select(\.size, \.count)` and, on a joined query, `selectAll()` issue one
  /// statement.
  @Test func projectionsDoNotLoad() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (pairs, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).select(\.size, \.count).order(\.size).fetch()
    }
    #expect(pairs.map(\.0) == [5, 10, 30] && pairs.map(\.1) == [4, 2, 1])
    #expect(
      recording.map(normalizedSQL) == [
        #"SELECT "user_file"."size", "user_file"."count" FROM "user_file" ORDER BY "user_file"."size" ASC"#
      ]
    )

    let (tuples, joined) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.selectAll().order(\.size).fetch()
    }
    #expect(
      joined.map(normalizedSQL) == [
        #"SELECT \#(QrSQL.uf), \#(QrSQL.file) FROM "user_file" \#(QrSQL.joinFile) "#
          + #"ORDER BY "user_file"."size" ASC"#
      ]
    )
    #expect(tuples.map(\.1) == [rows.files[1], rows.files[0], rows.files[0]])
    // The records of the tuple are plain rows: nothing was loaded into them.
    #expect(tuples.allSatisfy { $0.0.file == nil && $0.0.attributes.isEmpty })

    // A left-joined `selectAll()` and a single-value projection likewise.
    let (_, left) = try await db.recordingExecutedSQL {
      try await db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.selectAll().fetch()
    }
    #expect(left.count == 1)
    let (_, single) = try await db.recordingExecutedSQL { try await db.from(UserFile.self).select(\.id).fetchOne() }
    #expect(single.count == 1)
    // No `observe` case here: `observationReloads` is in `RelationshipObservationTests`.
  }
}
