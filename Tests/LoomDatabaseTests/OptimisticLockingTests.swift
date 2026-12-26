import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `04-writes.md` §11 `OptimisticLockingTests`: `@Column(version: true)` on `AuditEntry` (`04` §6.4, §6.5).
@DatabaseActor
@Suite struct OptimisticLockingTests {
  static let versionPredicate = #" AND "audit_log"."revision" = ?"#
  static let payloadPatchSQL =
    #"UPDATE "audit_log" SET "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ?"#
  static let returning = #" RETURNING \#(AuditEntry.selectList)"#

  /// The stored version of the row with key `id`, read with raw SQL.
  static func storedRevision(_ id: AuditEntry.ID, on db: Database) async throws -> Int {
    try await Support.scalar(Int.self, #"SELECT "revision" FROM "audit_log" WHERE "id" = \#(id.rawValue)"#, on: db)
  }

  // MARK: Full-row writes

  /// `04` §6.5 (`insertSQL`): the version is the literal `0`.
  @Test func insertStartsAtZero() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }

    let entry = try await db.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "ada"))
    #expect(entry.revision == 0)
    #expect(try await Self.storedRevision(entry.id, on: db) == 0)
    #expect(AuditEntry.insertSQL.contains("?, 0) RETURNING"))
    #expect(AuditEntry.versionColumn == "revision")
  }

  /// `04` §6.3 rules 1 and 2, §6.5 (`updateSQL`): the binder appends `row.revision`; the result carries the bump.
  @Test func updateRowIncrements() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let entry = try await PtSupport.entry(on: db)

    // The recording holds text only: the values are read from the binder `update(row)` executes `updateSQL` with.
    let bound = try await PtSupport.boundValues(AuditEntry.updateBinder(entry), count: 4, on: db)
    #expect(bound.count == 4)
    #expect(bound[1] == "'{}'")
    #expect(bound[2] == "\(entry.id.rawValue)")
    #expect(bound.last == "0")

    let (updated, recording) = try await db.recordingExecutedSQL {
      try await db.update(entry)
    }
    #expect(updated.revision == 1)
    #expect(recording == [AuditEntry.updateSQL])
    #expect(AuditEntry.updateSQL.contains(#""revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ?"#))
    #expect(AuditEntry.updateSQL.contains(#"WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING"#))
    #expect(try await Self.storedRevision(entry.id, on: db) == 1)

    let next = try await PtSupport.boundValues(AuditEntry.updateBinder(updated), count: 4, on: db)
    #expect(next.last == "1")
    #expect(try await db.update(updated).revision == 2)
  }

  /// `04` §6.4 rule 2, §6.5 (returned row): only the returned value can be updated again.
  @Test func staleRowThrows() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }

    let a = try await PtSupport.entry(on: db)
    #expect(a.id == 1)
    let b = try await db.update(a)
    let (error, recording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(a) }
    }
    #expect(error as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(recording == [AuditEntry.updateSQL, AuditEntry.existsByIDSQL])
    #expect(try await Self.storedRevision(a.id, on: db) == 1)

    #expect(try await db.update(b).revision == 2)
  }

  /// `04` §6.4 rule 2: the probe finds no row, so the versioned update reports `.notFound`.
  @Test func missingVersionedRowThrowsNotFound() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let entry = try await PtSupport.entry(on: db)
    #expect(try await db.delete(entry))

    let before = db.statementStatistics
    let (error, recording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(entry) }
    }
    #expect(error as? LoomORMError == .notFound(entity: "audit_log", id: "AuditEntry#1"))
    #expect(recording == [AuditEntry.updateSQL, AuditEntry.existsByIDSQL])
    // Neither text ran on this database before: both were prepared now.
    #expect(db.statementStatistics.prepares == before.prepares + 2)
    #expect(db.statementStatistics.cacheHits == before.cacheHits)
  }

  /// `04` §6.4 rule 3: inside `write {}` the update and its probe are one transaction; no other task's statement
  /// runs between them.
  @Test func probeExactInsideWrite() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let stale = try await PtSupport.entry(on: db)
    _ = try await db.update(stale)

    @DatabaseActor final class Progress {
      var inserted = 0
      var stop = false
    }
    let progress = Progress()

    let (outcome, recording) = try await db.recordingExecutedSQL(allTasks: true) {
      // A second task that keeps inserting into `audit_log` until told to stop. It is created outside the
      // `write {}` below, so it is not part of that transaction.
      let other = Task { @DatabaseActor in
        while !progress.stop {
          _ = try await db.insert(AuditEntry.Draft(payload: [:], actor: "other"))
          progress.inserted += 1
          await Task.yield()
        }
      }
      while progress.inserted == 0 {
        await Task.yield()
      }
      let error = try await db.write { db in
        // Let the other task reach the gate of its next insert while this transaction is open.
        for _ in 0..<10 {
          await Task.yield()
        }
        return await Support.error { _ = try await db.update(stale) } as? LoomORMError
      }
      let atCommit = progress.inserted
      while progress.inserted < atCommit + 2 {
        await Task.yield()
      }
      progress.stop = true
      try await other.value
      return (error: error, insertedAtCommit: atCommit)
    }

    #expect(outcome.error == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    let begin = try #require(recording.firstIndex(of: "BEGIN IMMEDIATE TRANSACTION"))
    #expect(recording.filter { $0 == "BEGIN IMMEDIATE TRANSACTION" }.count == 1)
    #expect(
      Array(recording[begin...].prefix(4)) == [
        "BEGIN IMMEDIATE TRANSACTION", AuditEntry.updateSQL, AuditEntry.existsByIDSQL, "COMMIT TRANSACTION",
      ]
    )
    // The other task did write to the same table, before the transaction and after it, and nowhere in between.
    let others = recording.indices.filter { recording[$0] == AuditEntry.insertSQL }
    #expect(others.count == progress.inserted)
    #expect(others.contains { $0 < begin })
    #expect(others.contains { $0 > begin + 3 })
    #expect(!others.contains { $0 > begin && $0 < begin + 3 })
    #expect(recording.count == others.count + 4)
    #expect(outcome.insertedAtCommit == others.filter { $0 < begin }.count)
  }

  // MARK: Patches

  /// `04` §6.5 (patch path, `expectedVersion: nil`), §5.3: the bump without the check.
  @Test func patchBumpsWithoutCheck() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    var entry = try await PtSupport.entry(on: db)
    entry = try await db.update(entry)
    #expect(entry.revision == 1)

    let (patched, recording) = try await db.recordingExecutedSQL {
      try await db.update(entry.id) { $0.payload = .set(["k": "v"]) }
    }
    #expect(patched.revision == entry.revision + 1)
    #expect(patched.payload == ["k": "v"])
    #expect(recording.map(normalizedSQL) == [Self.payloadPatchSQL + Self.returning])
    let sql = try #require(recording.first)
    #expect(sql.contains(#""revision" = "audit_log"."revision" + 1"#))
    #expect(!sql.contains(#""audit_log"."revision" = ?"#))
    #expect(try await Self.storedRevision(entry.id, on: db) == 2)

    // No check: a second patch by a caller that never read the row succeeds as well.
    #expect(try await db.update(entry.id) { $0.createdAt = .set(nil) }.revision == 3)
  }

  /// `04` §6.5 (patch path, `expectedVersion: n`), §6.4 rule 2.
  @Test func patchWithExpectedVersion() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let entry = try await PtSupport.entry(on: db)
    let versioned = Self.payloadPatchSQL + Self.versionPredicate + Self.returning

    let (matching, matchingRecording) = try await db.recordingExecutedSQL {
      try await db.update(entry.id, expectedVersion: 0) { $0.payload = .set(["n": "1"]) }
    }
    #expect(matching.revision == 1)
    #expect(matching.payload == ["n": "1"])
    #expect(matchingRecording.map(normalizedSQL) == [versioned])

    let (stale, staleRecording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(entry.id, expectedVersion: 0) { $0.payload = .set(["n": "2"]) } }
    }
    #expect(stale as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(staleRecording.map(normalizedSQL) == [versioned, AuditEntry.existsByIDSQL])
    #expect(try await db.find(AuditEntry.self, id: entry.id)?.payload == ["n": "1"])
    #expect(try await Self.storedRevision(entry.id, on: db) == 1)

    // The patch-value form carries the same check.
    var patch = AuditEntry.Patch()
    patch.payload = .set(["n": "3"])
    #expect(try await db.update(entry.id, patch, expectedVersion: 1).revision == 2)
    let valueStale = await Support.error { _ = try await db.update(entry.id, patch, expectedVersion: 1) }
    #expect(valueStale as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))

    #expect(try await db.delete(AuditEntry.self, id: entry.id))
    let (missing, missingRecording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(entry.id, expectedVersion: 2) { $0.payload = .set([:]) } }
    }
    #expect(missing as? LoomORMError == .notFound(entity: "audit_log", id: "AuditEntry#1"))
    #expect(missingRecording.map(normalizedSQL) == [versioned, AuditEntry.existsByIDSQL])
  }

  /// `04` §6.5 (why the patch path bumps): a full-row updater holding an older snapshot sees `.staleEntity`.
  @Test func patchStaleMakesFullRowUpdateStale() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.entry(on: db)
    let fetched = try #require(try await db.find(AuditEntry.self, id: created.id))

    _ = try await db.update(created.id) { $0.payload = .set(["by": "patch"]) }
    let error = await Support.error { _ = try await db.update(fetched) }
    #expect(error as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(try await db.find(AuditEntry.self, id: created.id)?.payload == ["by": "patch"])

    let current = try await db.require(AuditEntry.self, id: created.id)
    #expect(try await db.update(current).revision == 2)
  }

  /// `04` §6.5 (empty patch), §5.4: no `UPDATE` and no bump; with `expectedVersion` the read carries the predicate.
  @Test func emptyPatchWithExpectedVersion() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    var entry = try await PtSupport.entry(payload: ["k": "v"], on: db)
    entry = try await db.update(entry)
    let select = AuditEntry.selectByIDSQL + Self.versionPredicate
    #expect(
      normalizedSQL(select)
        == #"SELECT \#(AuditEntry.selectList) FROM "audit_log" WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ?"#
    )

    let (current, matchingRecording) = try await db.recordingExecutedSQL {
      try await db.update(entry.id, expectedVersion: 1) { _ in }
    }
    #expect(matchingRecording == [select])
    #expect(current.revision == 1)
    #expect(current.payload == ["k": "v"])
    #expect(try await Self.storedRevision(entry.id, on: db) == 1)

    let (stale, staleRecording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(entry.id, AuditEntry.Patch(), expectedVersion: 0) }
    }
    #expect(stale as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(staleRecording == [select, AuditEntry.existsByIDSQL])
    #expect(try await Self.storedRevision(entry.id, on: db) == 1)

    // Without `expectedVersion`: `selectByIDSQL` as it is, and still no bump.
    let (unchecked, uncheckedRecording) = try await db.recordingExecutedSQL {
      try await db.update(entry.id) { _ in }
    }
    #expect(uncheckedRecording == [AuditEntry.selectByIDSQL])
    #expect(unchecked.revision == 1)

    #expect(try await db.delete(entry))
    let (missing, missingRecording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(entry.id, expectedVersion: 1) { _ in } }
    }
    #expect(missing as? LoomORMError == .notFound(entity: "audit_log", id: "AuditEntry#1"))
    #expect(missingRecording == [select, AuditEntry.existsByIDSQL])
    let (uncheckedMissing, uncheckedMissingRecording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(entry.id) { _ in } }
    }
    #expect(uncheckedMissing as? LoomORMError == .notFound(entity: "audit_log", id: "AuditEntry#1"))
    #expect(uncheckedMissingRecording == [AuditEntry.selectByIDSQL])
  }

  /// `04` §6.5 (patch path on a type without a version column): `.unsupported` before any statement.
  @Test func expectedVersionOnUnversionedTypeThrowsUnsupported() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let userFile = try await PtSupport.userFile(size: 5, on: db)
    #expect(UserFile.versionColumn == nil)

    let before = db.statementStatistics
    let (errors, recording) = await db.recordingExecutedSQL {
      var patch = UserFile.Patch()
      patch.size = .set(9)
      return [
        await Support.error { _ = try await db.update(userFile.id, expectedVersion: 0) { $0.size = .set(9) } },
        await Support.error { _ = try await db.update(UserFile.self, id: userFile.id, expectedVersion: 0) { _ in } },
        await Support.error { _ = try await db.update(userFile.id, patch, expectedVersion: 0) },
      ].map { $0 as? LoomORMError }
    }
    #expect(errors == Array(repeating: .unsupported("user_file has no version column"), count: 3))
    #expect(recording.isEmpty)
    #expect(db.statementStatistics == before)
    #expect(try await db.find(UserFile.self, id: userFile.id)?.size == 5)
  }

  // MARK: Upsert, delete, DDL

  /// `04` §6.5 (`upsert`): the insert branch stores `0`, the conflict branch increments; `row.revision` is neither
  /// bound nor checked.
  @Test func upsertIncrementsOnConflict() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let entry = try await PtSupport.entry(on: db)

    var row = entry
    row.revision = 41
    row.payload = ["n": "1"]
    let first = try await db.upsert(row)
    #expect(first.revision == 1)
    #expect(first.payload == ["n": "1"])
    row.revision = -5
    #expect(try await db.upsert(row).revision == 2)
    #expect(try await db.upsert(entry).revision == 3)
    #expect(try await Self.storedRevision(entry.id, on: db) == 3)

    let fresh = AuditEntry(id: 50, createdAt: nil, payload: [:], actor: "ada", revision: 7)
    let inserted = try await db.upsert(fresh)
    #expect(inserted.id == 50)
    #expect(inserted.revision == 0)
    #expect(try await Self.storedRevision(50, on: db) == 0)
    #expect(AuditEntry.upsertUpdatesOnConflict)
  }

  /// `04` §6.5 (`delete`), §3.2: only the key is compared.
  @Test func deleteIgnoresVersion() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let stale = try await PtSupport.entry(on: db)
    _ = try await db.update(stale)
    _ = try await db.update(stale.id) { $0.payload = .set(["k": "v"]) }
    #expect(try await Self.storedRevision(stale.id, on: db) == 2)

    let (deleted, recording) = try await db.recordingExecutedSQL {
      try await db.delete(stale)
    }
    #expect(deleted)
    #expect(recording == [AuditEntry.deleteByIDSQL])
    #expect(!AuditEntry.deleteByIDSQL.contains("revision"))
    #expect(try await Support.count("audit_log", on: db) == 0)
  }

  /// `04` §6.5 (DDL), §5.2.
  @Test func ddlHasNotNullDefaultZero() async throws {
    #expect(try AuditEntry.schema.createTableSQL().contains(#""revision" INTEGER NOT NULL DEFAULT 0"#))

    // The migrated table has it too: a raw insert that names no version starts at `0`.
    let db = try await PtSupport.database()
    defer { db.close() }
    try await db.exec(raw: #"INSERT INTO "audit_log" ("payload", "actor") VALUES ('{}', 'raw')"#)
    #expect(try await Support.scalar(Int.self, #"SELECT "revision" FROM "audit_log""#, on: db) == 0)
    let stored = try #require(try await Support.storedSQL("audit_log", on: db))
    #expect(stored.contains(#""revision" INTEGER NOT NULL DEFAULT 0"#))
  }
}
