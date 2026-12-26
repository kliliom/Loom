import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What `PatchTests` and `OptimisticLockingTests` share.
@DatabaseActor
enum PtSupport {
  static let schema = Schema(
    tables: [
      User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Group.self, Membership.self,
      PtFileNote.self, PtWide.self,
    ]
  )

  /// An in-memory database with the tables of `schema`.
  static func database() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  /// A `UserFile` with a user and a file of its own.
  static func userFile(size: Int = 1, count: Int = 2, on db: Database) async throws -> UserFile {
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/\(UUID().uuidString)"))
    return try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: size, count: count))
  }

  /// An `AuditEntry` at revision `0`.
  static func entry(payload: [String: String] = [:], on db: Database) async throws -> AuditEntry {
    try await db.insert(AuditEntry.Draft(payload: payload, actor: "ada"))
  }

  /// `quote(…)` of each of the `count` values `binder` binds, in parameter order: what the binder hands to SQLite.
  static func boundValues(_ binder: Database.ManagedBinder, count: Int, on db: Database) async throws -> [String] {
    let sql = "SELECT " + Array(repeating: "quote(?)", count: count).joined(separator: ", ")
    let rows = try await db.query(raw: sql, binder: binder) { stmt, index, _ in
      var values: [String] = []
      for _ in 0..<count {
        values.append(try String.column(of: stmt, at: &index))
      }
      return values
    }
    return try #require(rows.first)
  }

  /// The values the assignments of `patch` bind, in assignment order.
  static func boundValues<P: PatchProtocol>(of patch: P, on db: Database) async throws -> [String] {
    let assignments = patch.assignments
    let binder: Database.ManagedBinder = { stmt, index in
      for assignment in assignments {
        try assignment.binder(stmt, &index)
      }
    }
    return try await boundValues(binder, count: assignments.count, on: db)
  }

  /// The names of the stored properties of `value`.
  nonisolated static func memberNames(of value: Any) -> [String] {
    Mirror(reflecting: value).children.compactMap(\.label)
  }
}

/// `04-writes.md` §11 `PatchTests`: `Field`, the generated `Patch` and the three `update` overloads that take one.
@DatabaseActor
@Suite struct PatchTests {
  static let userFileUpdatePrefix = #"UPDATE "user_file" SET "#
  static let userFileUpdateSuffix = #" WHERE "user_file"."id" = ? RETURNING \#(UserFile.selectList)"#

  // MARK: Rendering

  /// `04` §5.3: one assignment, the key predicate and the select list; the binders are the assignment's, then the id.
  @Test func singleFieldPatchSQL() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.userFile(on: db)
    let other = try await PtSupport.userFile(on: db)

    let (patched, recording) = try await db.recordingExecutedSQL {
      try await db.update(created.id) { $0.size = .set(4096) }
    }
    let expected =
      #"UPDATE "user_file" SET "size" = ? WHERE "user_file"."id" = ? RETURNING "user_file"."id", "#
      + #""user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
    #expect(recording.map(normalizedSQL) == [expected])
    #expect(recording == [Self.userFileUpdatePrefix + #""size" = ?"# + Self.userFileUpdateSuffix])

    // The recording holds text only (`12` §3.15). The first parameter is read from the patch's own binder; that
    // the id follows it is shown by which row changed.
    var patch = UserFile.Patch()
    patch.size = .set(4096)
    #expect(try await PtSupport.boundValues(of: patch, on: db) == ["4096"])
    #expect(patched.id == created.id)
    #expect(patched.size == 4096)
    #expect(patched.count == created.count)
    #expect(try await db.find(UserFile.self, id: created.id)?.size == 4096)
    #expect(try await db.find(UserFile.self, id: other.id)?.size == other.size)
  }

  /// `04` §4.2 (`assignments` in member order), §6.11 rule 3: one set of fields is one text.
  @Test func declarationOrderIndependentOfAssignmentOrder() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.userFile(on: db)

    let (patched, recording) = try await db.recordingExecutedSQL {
      try await db.update(created.id) {
        $0.count = .set(2)
        $0.size = .set(1)
      }
    }
    #expect(recording == [Self.userFileUpdatePrefix + #""size" = ?, "count" = ?"# + Self.userFileUpdateSuffix])
    #expect(patched.size == 1)
    #expect(patched.count == 2)

    var patch = UserFile.Patch()
    patch.count = .set(22)
    patch.size = .set(11)
    #expect(patch.assignments.map(\.column) == [#""size""#, #""count""#])
    #expect(try await PtSupport.boundValues(of: patch, on: db) == ["11", "22"])

    // The other assignment order is the same text: a cache hit, no prepare.
    let before = db.statementStatistics
    _ = try await db.update(created.id) {
      $0.size = .set(3)
      $0.count = .set(4)
    }
    #expect(db.statementStatistics.prepares == before.prepares)
    #expect(db.statementStatistics.cacheHits == before.cacheHits + 1)
  }

  /// `04` §3.1, §5.3: `.set(nil)` binds `NULL`; an `UPDATE` has no `COALESCE`.
  @Test func setNilWritesNull() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let entry = try await PtSupport.entry(on: db)
    #expect(entry.createdAt != nil)

    let (patched, recording) = try await db.recordingExecutedSQL {
      try await db.update(entry.id) { $0.createdAt = .set(nil) }
    }
    #expect(patched.createdAt == nil)
    #expect(
      recording.map(normalizedSQL) == [
        #"UPDATE "audit_log" SET "created_at" = ?, "revision" = "audit_log"."revision" + 1 "#
          + #"WHERE "audit_log"."id" = ? RETURNING \#(AuditEntry.selectList)"#
      ]
    )
    #expect(try await Support.scalar(String.self, #"SELECT typeof("created_at") FROM "audit_log""#, on: db) == "null")
    #expect(try await db.find(AuditEntry.self, id: entry.id)?.createdAt == nil)
  }

  /// `04` §6.5 (empty patch): no `UPDATE`; the current row is read with `selectByIDSQL`; empty → `.notFound`.
  @Test func unsetLeavesColumn() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.userFile(size: 5, count: 6, on: db)

    var patch = UserFile.Patch()
    patch.userID = .unset
    patch.fileID = .unset
    patch.size = .unset
    patch.count = .unset
    #expect(patch.isEmpty)
    #expect(patch.assignments.isEmpty)

    let (current, recording) = try await db.recordingExecutedSQL {
      try await db.update(created.id, patch)
    }
    #expect(recording == [UserFile.selectByIDSQL])
    #expect(current.id == created.id)
    #expect(current.size == 5)
    #expect(current.count == 6)

    // The closure forms take the same path.
    let (_, closureRecording) = try await db.recordingExecutedSQL {
      _ = try await db.update(created.id) { $0.size = .unset }
      _ = try await db.update(UserFile.self, id: created.id) { _ in }
    }
    #expect(closureRecording == [UserFile.selectByIDSQL, UserFile.selectByIDSQL])

    #expect(try await db.delete(created))
    let (missing, missingRecording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(created.id, patch) }
    }
    #expect(missing as? LoomORMError == .notFound(entity: "user_file", id: "\(created.id)"))
    #expect(missingRecording == [UserFile.selectByIDSQL])
  }

  /// `04` §4.2 (binder): `Repr(value).managedBinder`, through `map` for an optional property.
  @Test func representationConversion() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let entry = try await PtSupport.entry(on: db)
    let date = Date(timeIntervalSince1970: 1_000_000_000)

    var patch = AuditEntry.Patch()
    patch.payload = .set(["k": "v"])
    patch.createdAt = .set(date)
    #expect(patch.assignments.map(\.column) == [#""created_at""#, #""payload""#])
    #expect(try await PtSupport.boundValues(of: patch, on: db) == ["'2001-09-09 01:46:40.000'", #"'{"k":"v"}'"#])

    let patched = try await db.update(entry.id, patch)
    #expect(patched.payload == ["k": "v"])
    #expect(patched.createdAt == date)
    let stored = try await Support.strings(
      #"SELECT typeof("payload") || ':' || "payload" || '|' || typeof("created_at") || ':' || "created_at" "#
        + #"FROM "audit_log""#,
      on: db
    )
    #expect(stored == [#"text:{"k":"v"}|text:2001-09-09 01:46:40.000"#])
  }

  // MARK: The generated type

  /// `04` §4.2 (members): primary-key columns, single or composite, are not in `Patch`.
  ///
  /// Compile time: `\Membership.Patch.userID` and `\Membership.Patch.groupID` do not exist, so a patch cannot name a
  /// key column at all. Run time: a patch with every field set has one assignment.
  @Test func keyColumnsAbsent() async throws {
    var patch = Membership.Patch()
    #expect(PtSupport.memberNames(of: patch) == ["role"])
    patch.role = .set("admin")
    #expect(patch.assignments.count == 1)
    #expect(patch.assignments.map(\.column) == [#""role""#])

    var userFile = UserFile.Patch()
    #expect(PtSupport.memberNames(of: userFile) == ["userID", "fileID", "size", "count"])
    userFile.userID = .set(1)
    userFile.fileID = .set(File.ID(UUID()))
    userFile.size = .set(1)
    userFile.count = .set(1)
    #expect(userFile.assignments.map(\.column) == [#""user_id""#, #""file_id""#, #""size""#, #""count""#])
  }

  /// `04` §4.2 (members): `update: false` columns and the version column are not in `Patch`.
  @Test func updateFalseAbsent() async throws {
    var patch = AuditEntry.Patch()
    #expect(PtSupport.memberNames(of: patch) == ["createdAt", "payload"])
    patch.createdAt = .set(nil)
    patch.payload = .set([:])
    #expect(patch.assignments.map(\.column) == [#""created_at""#, #""payload""#])
  }

  // MARK: The overloads

  /// `04` §3.2, §6.13 rule 1: the closure forms build the patch and call the patch-value overload.
  @Test func patchValueOverload() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let first = try await PtSupport.userFile(on: db)
    let second = try await PtSupport.userFile(on: db)

    var patch = UserFile.Patch()
    patch.size = .set(77)
    patch.count = .set(88)
    let (byValue, valueRecording) = try await db.recordingExecutedSQL {
      try await db.update(first.id, patch)
    }
    let (byClosure, closureRecording) = try await db.recordingExecutedSQL {
      try await db.update(second.id) {
        $0.size = .set(77)
        $0.count = .set(88)
      }
    }
    #expect(valueRecording == closureRecording)
    #expect(valueRecording.count == 1)
    #expect(byValue.id == first.id)
    #expect(byClosure.id == second.id)
    #expect(byValue.size == 77 && byValue.count == 88)
    #expect(byClosure.size == 77 && byClosure.count == 88)
    #expect(byValue.userID == first.userID)
    #expect(byValue.fileID == first.fileID)
    let stored = try await Support.strings(#"SELECT "size" || '/' || "count" FROM "user_file""#, on: db)
    #expect(stored == ["77/88", "77/88"])
  }

  /// `04` §3.2, §5.3: a composite key does not name its entity, so the type is given.
  @Test func explicitTypeOverloadForCompositeKey() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let group = try await db.insert(Group.Draft(name: "staff"))
    let other = try await db.insert(Group.Draft(name: "guests"))
    let membership = try await db.insert(Membership(userID: user.id, groupID: group.id, role: "member"))
    let untouched = try await db.insert(Membership(userID: user.id, groupID: other.id, role: "member"))

    let (patched, recording) = try await db.recordingExecutedSQL {
      try await db.update(Membership.self, id: membership.id) { $0.role = .set("admin") }
    }
    #expect(
      recording.map(normalizedSQL) == [
        #"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? "#
          + #"RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
      ]
    )
    #expect(patched.userID == user.id)
    #expect(patched.groupID == group.id)
    #expect(patched.role == "admin")
    #expect(try await db.find(Membership.self, id: membership.id)?.role == "admin")
    #expect(try await db.find(Membership.self, id: untouched.id)?.role == "member")
  }

  /// `04` §3.2: an `EntityID` key names its entity; no type is written.
  @Test func entityIDOverloadInfers() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.userFile(size: 9, on: db)

    let patched = try await db.update(created.id) { $0.size = .set(1) }
    #expect(type(of: patched) == UserFile.self)
    #expect(patched.id == created.id)
    #expect(patched.size == 1)
  }

  /// `04` §6.14 rules 1 to 3: the id-inferring closure form addresses the table the id's type names.
  ///
  /// `PtFileNote` is the spec's `FileNote` (table `file_note`). The compile-time half is in
  /// `Tests/CompileFail/SharedKeyClosure_ResultIsTheIdsOwner.swift` (`let _: FileNote = try await db.update(note.id)
  /// { $0.path = .set("x") }`) and `Tests/CompileFail/SharedKeyClosure_PatchIsTheIdsOwners.swift`
  /// (`db.update(note.id) { $0.text = .set("x") }`).
  @Test func sharedKeyClosureAddressesTheIdsOwner() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let file = try await db.insert(File.Draft(path: "/a"))
    let note = try await db.insert(PtFileNote(id: file.id, text: "t"))
    #expect(note.id == file.id)
    let notes = #"SELECT "text" FROM "file_note""#
    let files = #"SELECT "path" FROM "file""#

    // The id's type is `File.ID`: the `file` table.
    let (owner, ownerRecording) = try await db.recordingExecutedSQL {
      try await db.update(note.id) { $0.path = .set("x") }
    }
    #expect(type(of: owner) == File.self)
    #expect(owner.path == "x")
    #expect(ownerRecording.count == 1)
    #expect(ownerRecording.first?.hasPrefix(#"UPDATE "file" "#) == true)
    #expect(try await Support.strings(notes, on: db) == ["t"])
    #expect(try await Support.strings(files, on: db) == ["x"])

    // The explicit type: the `file_note` table.
    let (typed, typedRecording) = try await db.recordingExecutedSQL {
      try await db.update(PtFileNote.self, id: note.id) { $0.text = .set("y") }
    }
    #expect(type(of: typed) == PtFileNote.self)
    #expect(typed.text == "y")
    #expect(typedRecording.count == 1)
    #expect(typedRecording.first?.hasPrefix(#"UPDATE "file_note" "#) == true)
    #expect(try await Support.strings(notes, on: db) == ["y"])
    #expect(try await Support.strings(files, on: db) == ["x"])

    // The patch value: the table of the patch's `OwningRecord`.
    var patch = PtFileNote.Patch()
    patch.text = .set("z")
    let (valued, valuedRecording) = try await db.recordingExecutedSQL {
      try await db.update(note.id, patch)
    }
    #expect(type(of: valued) == PtFileNote.self)
    #expect(valued.text == "z")
    #expect(valuedRecording.count == 1)
    #expect(valuedRecording.first?.hasPrefix(#"UPDATE "file_note" "#) == true)
    #expect(try await Support.strings(notes, on: db) == ["z"])
    #expect(try await Support.strings(files, on: db) == ["x"])
  }

  @MainActor final class Model { var size = 7 }
  final class Box { var value = 3 }

  /// `04` §6.13 rule 1: `build` is called where it was written; it may read `@MainActor` state and capture a
  /// non-`Sendable` local. Both closure forms.
  @MainActor @Test func buildRunsInCallerIsolation() async throws {
    let db = try await PtSupport.database()
    let created = try await PtSupport.userFile(on: db)
    let id = created.id
    let model = Model()
    let box = Box()

    let patched = try await db.update(id) {
      MainActor.assertIsolated()
      $0.size = .set(model.size + box.value)
    }
    #expect(patched.size == 10)

    box.value = 5
    let typed = try await db.update(UserFile.self, id: id) {
      MainActor.assertIsolated()
      $0.size = .set(model.size + box.value)
    }
    #expect(typed.size == 12)
    await db.close()
  }

  // MARK: Errors

  /// `04` §6.4 rule 1: no version check, so an empty `RETURNING` is a missing row; there is no probe.
  @Test func patchMissingRowThrowsNotFound() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.userFile(on: db)
    #expect(try await db.delete(created))

    let (error, recording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.update(created.id) { $0.size = .set(1) } }
    }
    #expect(error as? LoomORMError == .notFound(entity: "user_file", id: "\(created.id)"))
    #expect(recording == [Self.userFileUpdatePrefix + #""size" = ?"# + Self.userFileUpdateSuffix])
    #expect(!recording.contains(UserFile.existsByIDSQL))

    let typed = await Support.error {
      _ = try await db.update(Membership.self, id: Membership.ID(userID: 1, groupID: 2)) { $0.role = .set("x") }
    }
    guard case .notFound(entity: "membership", id: _)? = typed as? LoomORMError else {
      Issue.record("expected .notFound for membership, got \(String(describing: typed))")
      return
    }
  }

  /// `04` §3.2: constraint failures of a patch are mapped like those of `insert`; nothing was written.
  @Test func patchConstraintMapped() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let created = try await PtSupport.userFile(on: db)
    let unknownUser: User.ID = 999

    let error = await Support.error { _ = try await db.update(created.id) { $0.userID = .set(unknownUser) } }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    #expect(try await db.find(UserFile.self, id: created.id)?.userID == created.userID)
  }

  // MARK: Field

  /// `04` §3.1: `Field` is not `ExpressibleByNilLiteral`; `patch.createdAt = nil` does not compile.
  ///
  /// A compile-time case: the fixture is `Tests/CompileFail/FieldHasNoNilLiteral.swift`, run by `.bin/compile-fail`.
  /// Here the two spellings that do compile are pinned as different values.
  @Test func fieldHasNoNilLiteral() async throws {
    var patch = AuditEntry.Patch()
    patch.createdAt = .set(nil)
    #expect(patch.createdAt.isSet)
    #expect(patch.assignments.count == 1)
    patch.createdAt = .unset
    #expect(!patch.createdAt.isSet)
    #expect(patch.isEmpty)
  }

  /// `04` §3.1: `Equatable` and `Hashable` where the value is; `map` keeps the state.
  @Test func fieldEquatableAndMap() async throws {
    #expect(Field<Int>.set(1) == .set(1))
    #expect(Field<Int>.set(1) != .set(2))
    #expect(Field<Int>.set(1) != .unset)
    #expect(Field<Int>.unset == .unset)
    #expect(Field<Int>.unset.map { $0 + 1 } == .unset)
    #expect(Field<Int>.set(1).map { $0 + 1 } == .set(2))
    #expect(Field<Int>.set(1).map { "\($0)" } == Field<String>.set("1"))
    #expect(Set<Field<Int>>([.unset, .set(1), .set(1), .unset]).count == 2)
  }

  /// `04` §3.1: `.unset` and `.set` are the only states; for an optional column `.set(nil)` is a third outcome.
  @Test func fieldStates() async throws {
    let plain: [Field<Int>] = [.unset, .set(1)]
    #expect(plain.map(\.isSet) == [false, true])
    for field in plain {
      switch field {
      case .unset: #expect(!field.isSet)
      case .set(let value): #expect(value == 1)
      }
    }

    let optional: [Field<Int?>] = [.unset, .set(nil), .set(1)]
    #expect(optional.map(\.isSet) == [false, true, true])
    #expect(Set(optional).count == 3)
    #expect(Field<Int?>.set(nil) != .unset)
    #expect(Field<Int?>.set(nil) != .set(1))
    #expect(Field<Int?>.set(nil) == .set(nil))
  }

  // MARK: Statement cache

  /// `04` §6.11 rule 3: patch shapes are cache entries like any other; the LRU evicts cold ones.
  ///
  /// `PtWide` has nine patchable columns beside its key (511 non-empty shapes; eight would give 255). LoomCore
  /// publishes no cache size, so the bound is asserted through `statementStatistics`: entries added since a point
  /// minus entries evicted since then never exceeds the capacity, and once the cache is full every prepare evicts
  /// exactly one entry.
  @Test func cacheVariantsBounded() async throws {
    let db = try await PtSupport.database()
    defer { db.close() }
    let capacity = DatabaseConfiguration().statementCacheCapacity
    #expect(capacity == 256)
    let row = try await db.insert(PtWide.Draft(c1: 0, c2: 0, c3: 0, c4: 0, c5: 0, c6: 0, c7: 0, c8: 0, c9: 0))

    func patch(_ shape: Int) -> PtWide.Patch {
      var patch = PtWide.Patch()
      if shape & 1 != 0 { patch.c1 = .set(shape) }
      if shape & 2 != 0 { patch.c2 = .set(shape) }
      if shape & 4 != 0 { patch.c3 = .set(shape) }
      if shape & 8 != 0 { patch.c4 = .set(shape) }
      if shape & 16 != 0 { patch.c5 = .set(shape) }
      if shape & 32 != 0 { patch.c6 = .set(shape) }
      if shape & 64 != 0 { patch.c7 = .set(shape) }
      if shape & 128 != 0 { patch.c8 = .set(shape) }
      if shape & 256 != 0 { patch.c9 = .set(shape) }
      return patch
    }

    let start = db.statementStatistics
    var texts = Set<String>()
    var evictionsAtFirst: (prepares: Int, evictions: Int)?
    for shape in 1...300 {
      let (updated, recording) = try await db.recordingExecutedSQL {
        try await db.update(row.id, patch(shape))
      }
      texts.formUnion(recording)
      // Every set column holds the shape's number: the statement that ran is the one for this shape.
      let values = [
        updated.c1, updated.c2, updated.c3, updated.c4, updated.c5, updated.c6, updated.c7, updated.c8, updated.c9,
      ]
      for bit in 0..<9 where shape & (1 << bit) != 0 {
        #expect(values[bit] == shape)
      }

      let now = db.statementStatistics
      let prepares = now.prepares - start.prepares
      let evictions = now.cacheEvictions - start.cacheEvictions
      #expect(prepares == shape)
      #expect(prepares - evictions <= capacity)
      if let first = evictionsAtFirst {
        #expect(prepares - first.prepares == evictions - first.evictions)
      } else if evictions > 0 {
        evictionsAtFirst = (prepares, evictions)
      }
    }
    #expect(texts.count == 300)
    let end = db.statementStatistics
    #expect(end.cacheHits == start.cacheHits)
    #expect(end.cacheEvictions - start.cacheEvictions >= 300 - capacity)
    #expect(evictionsAtFirst != nil)

    // The newest shape is cached; the oldest was evicted and is prepared again, with the right result.
    _ = try await db.update(row.id, patch(300))
    #expect(db.statementStatistics.cacheHits == end.cacheHits + 1)
    #expect(db.statementStatistics.prepares == end.prepares)
    let again = try await db.update(row.id, patch(1))
    #expect(again.c1 == 1)
    #expect(db.statementStatistics.prepares == end.prepares + 1)
    #expect(db.statementStatistics.cacheEvictions == end.cacheEvictions + 1)
  }
}
