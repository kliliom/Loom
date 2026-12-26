import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// The repositories of `06-repositories.md` §11 over the running example, declared with the real macro.

/// The repository of `06` §4, with the custom methods the suites call.
@Repository(UserFile.self)
final class RpUserFileRepository: WritableIdentifiedRepository, ObservableRepository {
  /// `06` §4: a DSL query from `all()`.
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }

  /// `06` §4: a transaction of its own, returning rows of another entity.
  func attach(_ attribute: Attributes.Draft, to file: UserFile.ID) async throws -> Attributes {
    try await database.write { db in
      guard try await db.exists(UserFile.self, id: file) else {
        throw LoomORMError.notFound(entity: UserFile.tableName, id: String(describing: file))
      }
      return try await db.insert(attribute)
    }
  }

  /// `06` §6.2 rule 3: `self.find` called from the body of `database.write` joins the transaction.
  /// With `rollBack` the transaction ends with `RpRolledBack`, which carries what `find` returned.
  func insertAndFind(_ draft: UserFile.Draft, rollBack: Bool = false) async throws -> UserFile? {
    try await database.write { db in
      let row = try await db.insert(draft)
      let found = try await self.find(row.id)
      if rollBack { throw RpRolledBack(found: found) }
      return found
    }
  }

  // The four calls of the `06` §3.2 table, each written inline as one expression.

  func observePositiveSizes() -> ValueObservation<[UserFile]> {
    observe(all().where { $0.size > 0 })
  }

  func observeSizes() -> ValueObservation<[Int]> {
    observe(all().select(\.size))
  }

  func observePaths() -> ValueObservation<[String]> {
    observe(all().join(File.self) { $0.fileID == $1.id }.select { $1.path })
  }

  func observeSizesAndCounts() -> ValueObservation<[(Int, Int)]> {
    observe(all().select(\.size, \.count))
  }
}

/// What `RpUserFileRepository.insertAndFind(_:rollBack:)` throws to roll its transaction back.
struct RpRolledBack: Error {
  var found: UserFile?
}

@Repository(User.self)
struct RpUserRepository: WritableIdentifiedRepository {}

@Repository(Attributes.self)
struct RpAttributesRepository: WritableIdentifiedRepository {}

/// A view without a key: reads and observation only.
@Repository(CustomerEvent.self)
struct RpCustomerEventRepository: ObservableRepository {}

/// A view with a key (`02-identifiers.md` §4.6): by-key reads, observation and live objects.
@Repository(FileUsage.self)
final class RpFileUsageRepository: IdentifiedRepository {}

/// A composite key.
@Repository(Membership.self)
struct RpMembershipRepository: WritableIdentifiedRepository {}

/// The rows `RpSupport.seed` wrote. `userFiles` are as `find` returns them, relationships loaded.
struct RpRows: Sendable {
  var ada: User
  var bob: User
  /// `/a` and `/b`.
  var files: [File]
  /// `(/a, 10 × 1)` with two attributes, `(/a, 30 × 2)` and `(/b, 5 × 3)`.
  var userFiles: [UserFile]
  /// `color` and `tag`, both of `userFiles[0]`.
  var attributes: [Attributes]
}

/// What the repository suites share.
@DatabaseActor
enum RpSupport {
  static let schema = Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self, Group.self, Membership.self],
    views: [CustomerEvent.self, FileUsage.self]
  )

  /// The running example with the keyed view and the composite-key table, migrated in memory
  /// (`06` §6.5 rule 10).
  static func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  static func seed(_ db: Database) async throws -> RpRows {
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))
    let a = try await db.insert(File.Draft(path: "/a"))
    let b = try await db.insert(File.Draft(path: "/b"))
    let inserted = try await db.insert(contentsOf: [
      UserFile.Draft(userID: ada.id, fileID: a.id, size: 10, count: 1),
      UserFile.Draft(userID: ada.id, fileID: a.id, size: 30, count: 2),
      UserFile.Draft(userID: ada.id, fileID: b.id, size: 5, count: 3),
    ])
    let attributes = try await db.insert(contentsOf: [
      Attributes.Draft(userFileID: inserted[0].id, key: "color", value: "red"),
      Attributes.Draft(userFileID: inserted[0].id, key: "tag", value: "x"),
    ])
    let userFiles = try await db.find(UserFile.self, ids: inserted.map(\.id))
    return RpRows(ada: ada, bob: bob, files: [a, b], userFiles: userFiles, attributes: attributes)
  }

  /// Three groups and `ada`'s membership in each.
  static func seedMemberships(_ db: Database, user: User) async throws -> [Membership] {
    var memberships: [Membership] = []
    for name in ["one", "two", "three"] {
      let group = try await db.insert(Group.Draft(name: name))
      memberships.append(try await db.insert(Membership(userID: user.id, groupID: group.id, role: name)))
    }
    return memberships
  }

  /// What `body` returns inside a transaction that is rolled back afterwards: how a suite learns
  /// what a `Database` delete returns without deleting.
  static func rolledBack<T: Sendable>(
    on db: Database,
    _ body: @DatabaseActor @Sendable (Database) async throws -> T
  ) async throws -> T {
    do {
      _ = try await db.write { db -> Int in throw RpUndo(value: try await body(db)) }
    } catch let undo as RpUndo {
      if let value = undo.value as? T { return value }
    }
    throw Collector<Int>.Timeout(description: "the transaction did not roll back")
  }

  /// The statements among `recorded` that are not LoomCore's own transaction statements.
  nonisolated static func work(_ recorded: [String]) -> [String] {
    recorded.filter { sql in
      !["BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE"].contains { sql.hasPrefix($0) }
    }
  }
}

/// What `RpSupport.rolledBack` throws to roll its transaction back.
private struct RpUndo: Error {
  var value: any Sendable
}

/// Expects `body` to throw `LoomError.core(.databaseClosed)` (`06` §6.4 rule 9). `body` runs in the
/// caller's isolation.
func rpExpectClosed(
  _ what: String,
  isolation: isolated (any Actor)? = #isolation,
  sourceLocation: SourceLocation = #_sourceLocation,
  _ body: () async throws -> Void
) async {
  do {
    try await body()
    Issue.record("\(what) did not throw on a closed database", sourceLocation: sourceLocation)
  } catch {
    #expect(
      (error as? LoomError)?.core == .databaseClosed,
      "\(what) threw \(String(describing: error))",
      sourceLocation: sourceLocation
    )
  }
}
