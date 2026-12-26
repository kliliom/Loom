import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Full-row `update`, and the types with nothing to update (`04-writes.md` §6.3, §6.4, §11 `WritesTests`).
extension WritesTests {
  /// `04` §6.3 rules 1, 2 and 4: every updatable column is written, the key never.
  @Test func updateRowWritesAllUpdatableColumns() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)

    var row = seed.userFile
    row.size = 10
    row.count = 20
    let (updated, recorded) = try await db.recordingExecutedSQL { try await db.update(row) }
    #expect(recorded == [UserFile.updateSQL])
    #expect(
      UserFile.updateSQL
        == #"UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? "#
        + #"WHERE "user_file"."id" = ? RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "#
        + #""user_file"."size", "user_file"."count""#
    )
    #expect(updated.id == row.id)
    #expect(updated.size == 10)
    #expect(updated.count == 20)
    #expect(updated.userID == seed.user.id)
    #expect(updated.fileID == seed.file.id)
    let found = try #require(try await db.find(UserFile.self, id: row.id))
    #expect(found.size == updated.size)
    #expect(found.count == updated.count)
    #expect(found.userID == seed.user.id)
    #expect(found.fileID == updated.fileID)
    // The write return is unloaded, the read is not (§6.12).
    #expect(updated.file == nil)
    #expect(updated.attributes == [])
    #expect(found.attributes.count == 2)

    // The foreign-key columns are updatable columns like the others.
    let other = try await db.insert(File.Draft(path: "/b"))
    row.fileID = other.id
    #expect(try await db.update(row).fileID == other.id)
    #expect(try await db.find(UserFile.self, id: row.id)?.file == other)
    #expect(try await Support.count("user_file", on: db) == 1)
  }

  /// `04` §6.4 rule 1: without a version column an empty `RETURNING` is a missing row, and no probe runs.
  @Test func updateRowMissingThrowsNotFound() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let row = try await db.insert(UserFile.Draft(userID: seed.user.id, fileID: seed.file.id, size: 1, count: 1))
    #expect(try await db.delete(row))

    let (error, recorded) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(row) }
    }
    #expect(error as? LoomORMError == .notFound(entity: "user_file", id: "\(row.id)"))
    #expect("\(row.id)".hasPrefix("UserFile#"))
    #expect(recorded == [UserFile.updateSQL])
    #expect(!recorded.contains(UserFile.existsByIDSQL))
  }

  /// `04` §6.3 rule 5: an `update: false` column is not in `SET`; what the row holds for it is ignored.
  @Test func updateFalseColumnIgnored() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let entry = try await db.insert(AuditEntry.Draft(payload: ["k": "old"], actor: "original"))
    let changed = AuditEntry(
      id: entry.id,
      createdAt: entry.createdAt,
      payload: ["k": "new"],
      actor: "changed",
      revision: entry.revision
    )
    let updated = try await db.update(changed)
    #expect(updated.actor == "original")
    #expect(updated.payload == ["k": "new"])
    #expect(updated.revision == 1)
    #expect(try await Support.strings(#"SELECT "actor" FROM "audit_log""#, on: db) == ["original"])
    #expect(!AuditEntry.updateSQL.contains(#""actor" = "#))
    // `upsert` keeps it on conflict as well (§6.7 rule 2).
    #expect(try await db.upsert(changed).actor == "original")
  }

  /// `04` §6.3 rule 7, §7: a type with nothing to update gets statements that prepare, a read in place of the
  /// `UPDATE`.
  @Test func nothingToUpdateStatementsAreValid() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)

    /// Executes the seven static statements once each, with the binders the write methods use.
    func executeAll<T: IdentifiedTableRecord>(_ row: T) async throws -> [String] {
      let key = db.keyBinder(row.id)
      let steps: [(sql: String, binder: Database.ManagedBinder)] = [
        (T.insertSQL, T.insertBinder(row)),
        (T.insertIfAbsentSQL, T.insertBinder(row)),
        (T.updateSQL, T.updateBinder(row)),
        (T.upsertSQL, T.insertBinder(row)),
        (T.selectByIDSQL, key),
        (T.existsByIDSQL, key),
        (T.deleteByIDSQL, key),
      ]
      let (_, recorded) = try await db.recordingExecutedSQL {
        for step in steps {
          _ = try await db.query(raw: step.sql, binder: step.binder) { _, _, _ in true }
        }
      }
      return recorded
    }

    // A statement that fails to prepare throws, and is not recorded.
    let favorite = Favorite(userID: seed.user.id, fileID: seed.file.id)
    #expect(try await executeAll(favorite) == WrSupport.statements(of: Favorite.self))
    #expect(try await Support.count("favorite", on: db) == 0)
    let badge = WrBadge(id: 1, label: "l")
    #expect(try await executeAll(badge) == WrSupport.statements(of: WrBadge.self))
    #expect(try await Support.count("wr_badge", on: db) == 0)

    #expect(Favorite.updateSQL == Favorite.selectByIDSQL)
    #expect(
      Favorite.updateSQL
        == #"SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" "#
        + #"WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
    )
    #expect(WrBadge.updateSQL == WrBadge.selectByIDSQL)
    #expect(WrSeal.updateSQL == WrSeal.selectByIDSQL)
    // Six cache slots for such a type, seven for the others (§6.11 rule 2).
    #expect(Set(WrSupport.statements(of: Favorite.self)).count == 6)
    #expect(Set(WrSupport.statements(of: UserFile.self)).count == 7)

    // No static statement of any example type has an empty `SET` list.
    for type in WrSupport.identifiedTypes {
      for sql in WrSupport.statements(of: type) {
        #expect(!sql.contains("SET WHERE"), "\(type): \(sql)")
        #expect(!sql.contains("SET  WHERE"), "\(type): \(sql)")
      }
    }
    #expect(!LogLine.insertSQL.contains("SET WHERE"))
    #expect(!LogLine.insertIfAbsentSQL.contains("SET WHERE"))
  }

  /// `04` §6.3 rule 7: `update(row)` of a type with nothing to update is a read of the stored row. The plan's
  /// clause about a running observation of `Favorite` is in `WriteObservationTests`. LoomCore 1.1.0 has
  /// no `withUnsafeHandle`; `sqlite3_total_changes` is read with the SQL function `total_changes()`.
  @Test func updateRowWithNothingToUpdateReadsStoredRow() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let favorite = try await db.insert(Favorite(userID: seed.user.id, fileID: seed.file.id))

    // The service sees row changes: an insert is reported.
    let counter = db.getService(WrChangeCounter.self)
    _ = try await db.insert(User.Draft(name: "probe"))
    #expect(counter.changes == 1)
    counter.changes = 0

    let changes = try await WrSupport.totalChanges(db)
    let (updated, recorded) = try await db.recordingExecutedSQL { try await db.update(favorite) }
    #expect(updated == favorite)
    #expect(recorded == [Favorite.selectByIDSQL])
    #expect(recorded.count == 1)
    #expect(recorded.allSatisfy { $0.hasPrefix("SELECT ") })
    #expect(!recorded.contains { $0.contains("UPDATE") })
    #expect(try await WrSupport.totalChanges(db) == changes)
    #expect(counter.changes == 0)

    // The `update: false`-only table: the stored value comes back, not the argument's.
    let badge = try await db.insert(WrBadge.Draft(label: "stored"))
    counter.changes = 0
    let badgeChanges = try await WrSupport.totalChanges(db)
    let (returned, badgeRecorded) = try await db.recordingExecutedSQL {
      try await db.update(WrBadge(id: badge.id, label: "argument"))
    }
    #expect(returned == badge)
    #expect(returned.label == "stored")
    #expect(badgeRecorded == [WrBadge.selectByIDSQL])
    #expect(try await WrSupport.totalChanges(db) == badgeChanges)
    #expect(counter.changes == 0)
    #expect(try await Support.strings(#"SELECT "label" FROM "wr_badge""#, on: db) == ["stored"])
  }

  /// `04` §6.3 rule 7, §6.4 rule 1: no row from the read is `.notFound`; the type has no version, so no probe.
  @Test func updateRowWithNothingToUpdateMissingThrowsNotFound() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let favorite = try await db.insert(Favorite(userID: seed.user.id, fileID: seed.file.id))
    #expect(try await db.delete(favorite))

    let (error, recorded) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(favorite) }
    }
    #expect(error as? LoomORMError == .notFound(entity: "favorite", id: String(describing: favorite.id)))
    #expect(recorded == [Favorite.selectByIDSQL])
    #expect(!recorded.contains(Favorite.existsByIDSQL))
  }

  /// `04` §6.3 rule 7: the call is a read, so it succeeds on a database opened with `readOnly: true`, where a
  /// real write fails with LoomCore's own error.
  @Test func updateRowWithNothingToUpdateOnReadOnlyDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }

    let writable = try await Database.open(url: url, configuration: Support.configuration(WrSupport.migrator()))
    let seed = try await WrSupport.seed(writable)
    let other = try await writable.insert(File.Draft(path: "/b"))
    let favorite = try await writable.insert(Favorite(userID: seed.user.id, fileID: seed.file.id))
    let badge = try await writable.insert(WrBadge.Draft(label: "stored"))
    writable.close()

    var configuration = Support.configuration(WrSupport.migrator())
    configuration.readOnly = true
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }

    #expect(try await db.update(favorite) == favorite)
    #expect(try await db.update(WrBadge(id: badge.id, label: "argument")) == badge)
    let error = await Support.error { _ = try await db.insert(Favorite(userID: seed.user.id, fileID: other.id)) }
    #expect(!(error is LoomORMError))
    #expect((error as? LoomError)?.sqlite == .readOnly)
    #expect(try await Support.count("favorite", on: db) == 1)
  }

  /// `04` §6.3 rule 7 (last paragraph): a type whose only updatable column is its version is not the
  /// nothing-to-update case; its `UPDATE` checks and bumps the version.
  @Test func versionOnlyTypeStillUpdates() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    #expect(
      WrCounter.updateSQL
        == #"UPDATE "counter" SET "revision" = "counter"."revision" + 1 WHERE "counter"."id" = ? "#
        + #"AND "counter"."revision" = ? RETURNING "counter"."id", "counter"."revision""#
    )
    #expect(WrCounter.updateSQL != WrCounter.selectByIDSQL)

    let first = try await db.insert(WrCounter.Draft())
    #expect(first.revision == 0)
    let (updated, recorded) = try await db.recordingExecutedSQL { try await db.update(first) }
    #expect(updated.revision == 1)
    #expect(recorded == [WrCounter.updateSQL])
    let (error, staleRecorded) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(first) }
    }
    #expect(error as? LoomORMError == .staleEntity(entity: "counter", id: String(describing: first.id)))
    #expect(staleRecorded == [WrCounter.updateSQL, WrCounter.existsByIDSQL])
    #expect(try await db.require(WrCounter.self, id: first.id).revision == 1)
    #expect(try await db.update(updated).revision == 2)
  }

  /// `04` §5.6, §6.3 rule 7, §6.7 rule 4: a patch without members is always the empty-patch read.
  @Test func emptyPatchType() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let favorite = try await db.insert(Favorite(userID: seed.user.id, fileID: seed.file.id))

    #expect(Favorite.Patch().assignments.isEmpty)
    #expect(Favorite.Patch().isEmpty)
    #expect(Mirror(reflecting: Favorite.Patch()).children.isEmpty)

    let (patched, patchRecorded) = try await db.recordingExecutedSQL {
      try await db.update(Favorite.self, id: favorite.id) { _ in }
    }
    #expect(patched == favorite)
    #expect(patchRecorded.map(normalizedSQL) == [normalizedSQL(Favorite.selectByIDSQL)])
    #expect(patchRecorded.count == 1)
    #expect(patchRecorded.allSatisfy { $0.hasPrefix("SELECT ") })
    let viaValue = try await db.update(favorite.id, Favorite.Patch())
    #expect(viaValue == favorite)

    #expect(Favorite.upsertUpdatesOnConflict == false)
    let (upserted, upsertRecorded) = try await db.recordingExecutedSQL { try await db.upsert(favorite) }
    #expect(upserted == favorite)
    #expect(upsertRecorded == [Favorite.upsertSQL, Favorite.selectByIDSQL])
    #expect(upsertRecorded.first?.contains("DO NOTHING") == true)
    #expect(try await Support.count("favorite", on: db) == 1)
  }
}
