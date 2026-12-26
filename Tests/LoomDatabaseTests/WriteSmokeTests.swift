import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// One pass through every Phase 3 entry point on the running example (`04-writes.md` §3.2).
@DatabaseActor
@Suite struct WriteSmokeTests {
  static let schema = Schema(
    tables: [
      User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Membership.self, Group.self,
      Favorite.self, Stamp.self,
    ],
    views: [CustomerEvent.self, FileUsage.self]
  )

  @Test func everyEntryPoint() async throws {
    let db = try await Support.memory(Migrator(migrations: [], schema: Self.schema))
    defer { db.close() }

    let user = try await db.insert(User.Draft(name: "ada"))
    #expect(user.id == 1)
    let file = try await db.insert(File.Draft(path: "/a"))
    let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
    _ = try await db.insert(contentsOf: [
      Attributes.Draft(userFileID: created.id, key: "a", value: "1"),
      Attributes.Draft(userFileID: created.id, key: "b", value: "2"),
    ])
    let patched = try await db.update(created.id) { $0.size = .set(4096) }
    #expect(patched.size == 4096)
    let found = try #require(try await db.find(UserFile.self, id: created.id))
    #expect(found.file == file)
    #expect(found.attributes.count == 2)
    #expect(try await db.find(UserFile.self, ids: [created.id, UserFile.ID()]).count == 1)
    #expect(try await db.exists(User.self, id: user.id))
    #expect(try await db.find(FileUsage.self, id: file.id)?.totalSize == 8192)

    let duplicate = await Support.error { _ = try await db.insert(user) }
    #expect(duplicate as? LoomORMError == .uniqueViolation(table: "user", columns: ["id"]))
    let restricted = await Support.error { _ = try await db.delete(user) }
    #expect(restricted as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))

    var entry = try await db.insert(AuditEntry.Draft(payload: [:], actor: "x"))
    #expect(entry.revision == 0)
    let stale = entry
    entry = try await db.update(entry)
    #expect(entry.revision == 1)
    let staleError = await Support.error { _ = try await db.update(stale) }
    #expect(staleError as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(try await db.upsert(stale).revision == 2)
    #expect(try await db.insertIfAbsent(AuditEntry.Draft(id: entry.id, payload: [:], actor: "y")) == nil)

    let favorite = try await db.insert(Favorite(userID: user.id, fileID: file.id))
    #expect(try await db.upsert(favorite) == favorite)
    #expect(try await db.update(favorite) == favorite)
    #expect(try await db.delete(Attributes.self, ids: [1, 2, 3]) == 2)
    #expect(try await db.delete(created))
    #expect(try await db.delete(UserFile.self, id: created.id) == false)
    let missing = await Support.error { _ = try await db.require(UserFile.self, id: created.id) }
    #expect(missing as? LoomORMError == .notFound(entity: "user_file", id: "\(created.id)"))
  }

  @MainActor final class Model { var size = 7 }
  final class Box { var value = 3 }

  @MainActor @Test func buildRunsInCallerIsolation() async throws {
    let db = try await Support.memory(Migrator(migrations: [], schema: Self.schema))
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
    let model = Model()
    let box = Box()
    let patched = try await db.update(created.id) {
      MainActor.assertIsolated()
      $0.size = .set(model.size + box.value)
    }
    #expect(patched.size == 10)
    await db.close()
  }
}
