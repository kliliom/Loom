// expect-success
//
// Positive control of `06-repositories.md`: `@Repository` on a final class and on structs compiles
// without a warning, with every capability the entity supports and none stated twice (§3, §4); a type
// may declare `database` and `init(database:)` itself (§4 rule 2: a `let` in a class, a `var` in a
// struct; the macro's notes are not warnings); a class with mutable state declares
// `@unchecked Sendable` (§4 rule 6); the named protocols are usable as `some` and `any` types (§11
// "Named protocols as types"); `find(ids:)` and `delete(ids:)` take an `Array`, an `ArraySlice` and a
// `Set` of keys from a nonisolated and from a `@MainActor` function (§3.3, §6.6 rule 14).

import Foundation
import Loom

@Table
public struct User {
  public typealias RawID = Int
  public var id: ID
  public var name: String
}

@Table
struct File {
  typealias RawID = Int
  var id: ID
  var path: String
}

@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var file: File?
  var attributes: [Attributes]
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

@Table
struct Group {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var role: String
}

@Table
struct LogLine {
  var message: String
  var at: Double
}

@View("customer_event")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}

@View("v_file_usage")
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#
  )
}

// MARK: Repositories

/// The repository of `06` §4, with its custom methods.
@Repository(UserFile.self)
final class UserFileRepository: WritableIdentifiedRepository, ObservableRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }

  func attach(_ attribute: Attributes.Draft, to file: UserFile.ID) async throws -> Attributes {
    try await database.write { db in
      guard try await db.exists(UserFile.self, id: file) else {
        throw LoomORMError.notFound(entity: UserFile.tableName, id: String(describing: file))
      }
      return try await db.insert(attribute)
    }
  }
}

/// A public repository of a public model: the generated members are `public`.
@Repository(User.self)
public struct UserRepository: IdentifiedRepository {}

/// No protocol stated: the macro adds `Repository`, and the capabilities follow from the entity.
@Repository(Membership.self)
struct MembershipRepository {}

@Repository(LogLine.self)
struct LogLineRepository: WritableRepository {}

@Repository(CustomerEvent.self)
struct CustomerEventRepository {}

@Repository(FileUsage.self)
struct FileUsageRepository: IdentifiedRepository {}

/// `database` declared by the type: a `let` in a class.
@Repository(File.self)
final class FileRepository {
  let database: Database
}

/// `database` and `init(database:)` declared by the type: a `var` in a struct.
@Repository(Group.self)
struct GroupRepository {
  var database: Database
  let prefix: String

  init(database: Database) {
    self.database = database
    self.prefix = "g"
  }
}

/// Mutable state behind a lock, declared `@unchecked Sendable`.
@Repository(User.self)
final class CachingUserRepository: @unchecked Sendable {
  private let lock = NSLock()
  private var cache: [User.ID: User] = [:]

  func cached(_ id: User.ID) async throws -> User? {
    if let hit = lock.withLock({ cache[id] }) {
      return hit
    }
    let row = try await find(id)
    lock.withLock { cache[id] = row }
    return row
  }
}

/// A `private` type: the generated members get no modifier.
@Repository(File.self)
private struct PrivateFiles {}

enum Scope {
  /// Nested and `private`, with `Repository` itself stated: the compiler then asks the macro for no
  /// conformance, and no extension has to name the type from file scope
  /// (`Repository_PrivateNestedInType.swift` is the other case).
  @Repository(File.self)
  private struct Files: Repository {}

  static func count(on database: Database) async throws -> Int {
    try await Files(database: database).count() + PrivateFiles(database: database).count()
  }
}

// MARK: Capabilities

func useEveryRecord(_ events: CustomerEventRepository) async throws -> ValueObservation<[CustomerEvent]> {
  _ = try await events.fetchAll()
  _ = try await events.count()
  _ = events.observe(events.all().select(\.name))
  return events.observeAll()
}

func useKeyedView(_ usages: FileUsageRepository, id: FileUsage.ID) async throws -> ValueObservation<FileUsage?> {
  _ = try await usages.find(id)
  _ = try await usages.require(id)
  _ = try await usages.exists(id)
  _ = try await usages.find(ids: [id])
  let live: Live<FileUsage>? = try await usages.live(id)
  let lives: [FileUsage.Live] = try await usages.live(ids: [id])
  _ = (live, lives)
  return usages.observe(id)
}

func useKeylessTable(_ lines: LogLineRepository) async throws -> Int {
  _ = try await lines.insert(LogLine.Draft(message: "m", at: 0))
  _ = try await lines.insert(LogLine(message: "m", at: 0))
  _ = try await lines.insert(contentsOf: [LogLine.Draft(message: "m", at: 0)])
  _ = try await lines.insertIfAbsent(LogLine.Draft(message: "m", at: 0))
  return try await lines.deleteAll()
}

func useTable(_ files: UserFileRepository, row: UserFile) async throws -> Bool {
  _ = try await files.update(row)
  _ = try await files.update(row.id, UserFile.Patch(), expectedVersion: nil)
  _ = try await files.update(row.id) { $0.size = .set(1) }
  _ = try await files.upsert(row)
  _ = try await files.save(row)
  _ = try await files.delete(row.id)
  _ = files.observe(files.all().where { $0.size > 0 })
  _ = files.observe(files.all().select(\.size, \.count))
  _ = files.observe(files.all().join(File.self) { $0.fileID == $1.id }.select { $1.path })
  return try await files.delete(row)
}

func useDeclaredMembers(database: Database) async throws -> Int {
  let files = FileRepository(database: database)
  let groups = GroupRepository(database: database)
  let users = CachingUserRepository(database: database)
  _ = try await users.cached(1)
  _ = try await Scope.count(on: files.database)
  return try await files.count() + groups.count() + groups.prefix.count
}

// MARK: Named protocols as types

func store(
  _ draft: UserFile.Draft,
  in repository: some WritableIdentifiedRepository<UserFile>
) async throws -> UserFile? {
  let row = try await repository.insert(draft)
  _ = try await repository.update(row)
  return try await repository.find(row.id)
}

struct UserDirectory {
  var users: any IdentifiedRepository<User>

  func user(_ id: User.ID) async throws -> User? {
    try await users.find(id)
  }
}

func watch<R: ObservableRepository<UserFile>>(_ repository: R) -> ValueObservation<[UserFile]> {
  repository.observeAll()
}

func useNamedProtocols(database: Database, draft: UserFile.Draft) async throws {
  let files = UserFileRepository(database: database)
  _ = try await store(draft, in: files)
  _ = try await UserDirectory(users: UserRepository(database: database)).user(1)
  _ = watch(files)
  let writable: any WritableRepository<LogLine> = LogLineRepository(database: database)
  _ = try await writable.deleteAll()
}

// MARK: Collections of keys

func keyCollections(users: UserRepository, files: UserFileRepository, ids: [UserFile.ID]) async throws -> Int {
  let array: [User.ID] = [1, 2, 3]
  _ = try await users.find(ids: array)
  _ = try await users.find(ids: array[1...])
  _ = try await users.find(ids: Set(array))
  let removed = try await files.delete(ids: ids)
  return try await removed + files.delete(ids: ids.dropFirst()) + files.delete(ids: Set(ids))
}

@MainActor
func keyCollectionsOnMainActor(
  memberships: MembershipRepository,
  files: UserFileRepository,
  ids: [Membership.ID]
) async throws -> Int {
  _ = try await memberships.find(ids: ids)
  _ = try await memberships.find(ids: ids[...])
  _ = try await memberships.find(ids: Set(ids))
  _ = try await files.live(ids: [UserFile.ID]())
  let removed = try await memberships.delete(ids: ids)
  return try await removed + memberships.delete(ids: ids.prefix(1)) + memberships.delete(ids: Set(ids))
}

// MARK: The closure-form update in the caller's isolation

@MainActor
final class Editor {
  var size = 0
  let files: UserFileRepository

  init(files: UserFileRepository) {
    self.files = files
  }

  func apply(to id: UserFile.ID) async throws -> UserFile {
    try await files.update(id) { $0.size = .set(self.size) }
  }
}

final class Scratch {
  var count = 0
}

func applyScratch(to id: UserFile.ID, in files: UserFileRepository) async throws -> UserFile {
  let scratch = Scratch()
  scratch.count = 2
  return try await files.update(id) { $0.count = .set(scratch.count) }
}
