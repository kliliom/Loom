import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Counts the connection hooks a write fires (`04-writes.md` §6.1 rule 8).
@DatabaseActor
final class TgHookCounter: Database.Service {
  var rowChanges = 0
  var commits = 0

  override class var usesChangeTracking: Bool { true }

  override func rowDidChange(_ change: Database.RowChange) { rowChanges += 1 }
  override func connectionWillCommit() { commits += 1 }

  func reset() {
    rowChanges = 0
    commits = 0
  }
}

/// How row writes fail (`04-writes.md` §11; §6.1 rule 8, §8, `11-errors.md` requirement 7 and §6.3).
@DatabaseActor
@Suite struct WriteFailureTests {
  // MARK: Drifted tables

  /// Every row of `table` as one text, for "nothing changed".
  static func dump(_ table: String, columns: [String], on db: Database) async throws -> [String] {
    let list = columns.map { "quote(\(quotedSQLIdentifier($0)))" }.joined(separator: " || ',' || ")
    return try await Support.strings("SELECT \(list) FROM \(quotedSQLIdentifier(table)) ORDER BY rowid", on: db)
  }

  /// `01` §5 rule 1, `04` §7: key and version predicates are table-qualified, so a by-key statement against a
  /// table that lacks the column fails at prepare, also where SQLite still reads unknown double-quoted names as
  /// strings.
  @Test func byKeyStatementsFailAtPrepareOnDriftedTable() async throws {
    // LoomCore alone: no migrator, no validation, SQLite's defaults.
    let db = try Database.openInMemory()
    defer { db.close() }
    try await db.setDoubleQuotedStringLiterals(dml: true, ddl: true)
    // `tg_item` without its key column `id`, `tg_doc` without its version column `revision`.
    try await db.exec(
      raw: #"CREATE TABLE "tg_item" ("ident" INTEGER PRIMARY KEY, "n" INTEGER NOT NULL, "label" TEXT NOT NULL)"#
    )
    try await db.exec(raw: #"CREATE TABLE "tg_doc" ("id" INTEGER PRIMARY KEY, "title" TEXT NOT NULL)"#)
    try await db.exec(raw: #"INSERT INTO "tg_item" VALUES (1, 10, 'a'), (2, 20, 'b')"#)
    try await db.exec(raw: #"INSERT INTO "tg_doc" VALUES (1, 'one'), (2, 'two')"#)
    // The setting is at work: an unqualified unknown name is a string here.
    #expect(try await Support.count("tg_item", on: db) == 2)
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "tg_item" WHERE "id" = 'id'"#, on: db) == 2)

    let items = try await Self.dump("tg_item", columns: ["ident", "n", "label"], on: db)
    let docs = try await Self.dump("tg_doc", columns: ["id", "title"], on: db)

    let item = TgItem(id: 1, n: 99, label: "changed")
    let doc = TgDoc(id: 1, title: "changed", revision: 0)
    var failures: [(String, (any Error)?)] = []
    // The key column is missing.
    failures.append(("find", await Support.error { _ = try await db.find(TgItem.self, id: 1) }))
    failures.append(("require", await Support.error { _ = try await db.require(TgItem.self, id: 1) }))
    failures.append(("exists", await Support.error { _ = try await db.exists(TgItem.self, id: 1) }))
    failures.append(("update(row)", await Support.error { _ = try await db.update(item) }))
    failures.append(("patch", await Support.error { _ = try await db.update(item.id) { $0.n = .set(99) } }))
    failures.append(("empty patch", await Support.error { _ = try await db.update(item.id) { _ in } }))
    failures.append(("delete(id)", await Support.error { _ = try await db.delete(TgItem.self, id: 1) }))
    failures.append(("delete(row)", await Support.error { _ = try await db.delete(item) }))
    failures.append(("delete(ids)", await Support.error { _ = try await db.delete(TgItem.self, ids: [1, 2]) }))
    // The version column is missing.
    failures.append(("versioned update(row)", await Support.error { _ = try await db.update(doc) }))
    failures.append(
      (
        "patch with expectedVersion",
        await Support.error { _ = try await db.update(doc.id, expectedVersion: 0) { $0.title = .set("changed") } }
      )
    )
    failures.append(
      (
        "empty patch with expectedVersion",
        await Support.error { _ = try await db.update(doc.id, expectedVersion: 0) { _ in } }
      )
    )
    failures.append(("versioned find", await Support.error { _ = try await db.find(TgDoc.self, id: 1) }))

    for (name, error) in failures {
      let loomError = try #require(error as? LoomError, "\(name): \(String(describing: error))")
      #expect(loomError.sqlite == .error, "\(name)")
      #expect(loomError.message.hasPrefix("no such column:"), "\(name): \(loomError.message)")
    }
    #expect(try await Self.dump("tg_item", columns: ["ident", "n", "label"], on: db) == items)
    #expect(try await Self.dump("tg_doc", columns: ["id", "title"], on: db) == docs)
  }

  // MARK: Leaks

  static let sentinel = "S3NTINEL-7f3a"

  /// Every text an error offers.
  static func texts(of error: any Error) -> [String] {
    [
      (error as? any LocalizedError)?.errorDescription ?? "",
      error.localizedDescription,
      String(describing: error),
      String(reflecting: error),
    ]
  }

  /// Replaces `table` by the same table with `old` in its definition exchanged for `new`: schema drift made after
  /// the open, whose DEBUG validation would refuse it. The table must be empty of anything worth keeping.
  static func redefine(_ table: String, replacing old: String, with new: String, on db: Database) async throws {
    let sql = try #require(try await Support.storedSQL(table, on: db))
    try #require(sql.contains(old), "\(sql)")
    try await db.exec(raw: "DROP TABLE \(quotedSQLIdentifier(table))")
    try await db.exec(raw: sql.replacingOccurrences(of: old, with: new))
  }

  /// The `LoomORMError` `body` throws, which must be `expected`.
  static func failure(_ expected: LoomORMError, _ body: () async throws -> Void) async throws -> LoomORMError {
    let error = try #require(await Support.error(of: body) as? LoomORMError)
    #expect(error == expected)
    return error
  }

  /// `11` requirement 7, `04` §8: no text composed on the write path holds a bound column value; a primary key in
  /// `.notFound` is the documented exception.
  @Test func failedWritesDoNotLeakValues() async throws {
    let sentinel = Self.sentinel
    let db = try await Support.memory(
      Migrator(migrations: [], schema: Schema(tables: [User.self, TgSecret.self, Setting.self]))
    )
    defer { db.close() }
    // The drifted column: the model says `String?`, the table `NOT NULL`.
    try await Self.redefine("tg_secret", replacing: #""note" TEXT"#, with: #""note" TEXT NOT NULL"#, on: db)
    let owner = try await db.insert(User.Draft(name: "ada"))

    let (errors, warnings) = try await Support.recordingWarnings { () -> [LoomORMError] in
      var errors: [LoomORMError] = []

      let first = try await db.insert(TgSecret.Draft(code: sentinel, note: sentinel, quantity: 1, ownerID: owner.id))
      let other = try await db.insert(TgSecret.Draft(code: "other", note: "n", quantity: 1, ownerID: owner.id))

      // The insert, failing four ways.
      errors.append(
        try await Self.failure(.uniqueViolation(table: "tg_secret", columns: ["code"])) {
          _ = try await db.insert(TgSecret.Draft(code: sentinel, note: sentinel, quantity: 1, ownerID: owner.id))
        }
      )
      errors.append(
        try await Self.failure(.checkViolation(message: "quantity")) {
          _ = try await db.insert(
            TgSecret.Draft(code: "\(sentinel)-2", note: sentinel, quantity: -1, ownerID: owner.id)
          )
        }
      )
      errors.append(
        try await Self.failure(.notNullViolation(table: "tg_secret", column: "note")) {
          _ = try await db.insert(TgSecret.Draft(code: "\(sentinel)-3", note: nil, quantity: 1, ownerID: owner.id))
        }
      )
      errors.append(
        try await Self.failure(.foreignKeyViolation(message: "FOREIGN KEY constraint failed")) {
          _ = try await db.insert(TgSecret.Draft(code: "\(sentinel)-4", note: sentinel, quantity: 1, ownerID: 999))
        }
      )
      errors.append(
        try await Self.failure(.uniqueViolation(table: "tg_secret", columns: ["code"])) {
          _ = try await db.insert(contentsOf: [
            TgSecret.Draft(code: "\(sentinel)-5", note: sentinel, quantity: 1, ownerID: owner.id),
            TgSecret.Draft(code: sentinel, note: sentinel, quantity: 1, ownerID: owner.id),
          ])
        }
      )

      // A failing update(row): a constraint, and a row that is not there.
      var clash = other
      clash.code = sentinel
      clash.note = sentinel
      errors.append(
        try await Self.failure(.uniqueViolation(table: "tg_secret", columns: ["code"])) {
          _ = try await db.update(clash)
        }
      )
      errors.append(
        try await Self.failure(.notFound(entity: "tg_secret", id: "TgSecret#4040")) {
          _ = try await db.update(
            TgSecret(id: 4040, code: "\(sentinel)-6", note: sentinel, quantity: 1, ownerID: owner.id)
          )
        }
      )
      errors.append(
        try await Self.failure(.uniqueViolation(table: "tg_secret", columns: ["code"])) {
          _ = try await db.upsert(TgSecret(id: 4040, code: sentinel, note: sentinel, quantity: 1, ownerID: owner.id))
        }
      )

      // A failing patch.
      errors.append(
        try await Self.failure(.checkViolation(message: "quantity")) {
          _ = try await db.update(other.id) {
            $0.note = .set(sentinel)
            $0.quantity = .set(-1)
          }
        }
      )
      errors.append(
        try await Self.failure(.notNullViolation(table: "tg_secret", column: "note")) {
          _ = try await db.update(other.id) {
            $0.code = .set("\(sentinel)-7")
            $0.note = .set(nil)
          }
        }
      )
      errors.append(
        try await Self.failure(.notFound(entity: "tg_secret", id: "TgSecret#4040")) {
          let missing: TgSecret.ID = 4040
          _ = try await db.update(missing) { $0.note = .set(sentinel) }
        }
      )

      // Nothing of the failed writes was stored.
      #expect(try await Support.count("tg_secret", on: db) == 2)
      #expect(try await db.find(TgSecret.self, id: other.id) == other)
      #expect(try await db.find(TgSecret.self, id: first.id) == first)
      return errors
    }

    #expect(errors.count == 11)
    for error in errors {
      for text in Self.texts(of: error) {
        #expect(!text.isEmpty)
        #expect(!text.contains(sentinel), "\(text)")
      }
    }
    #expect(!warnings.contains { $0.contains(sentinel) }, "\(warnings)")

    // The exception: the sentinel as the primary key of a `String`-keyed table.
    let (keyed, keyedWarnings) = try await Support.recordingWarnings { () -> [LoomORMError] in
      _ = try await db.insert(Setting(id: sentinel, value: "v"))
      let duplicate = await Support.error { _ = try await db.insert(Setting(id: sentinel, value: "w")) }
      #expect(try await db.delete(Setting.self, id: sentinel))
      let missing = await Support.error { _ = try await db.require(Setting.self, id: sentinel) }
      return [try #require(duplicate as? LoomORMError), try #require(missing as? LoomORMError)]
    }
    // A constraint error names the table and the column, also when the value is a key.
    #expect(keyed[0] == .uniqueViolation(table: "setting", columns: ["id"]))
    #expect(!Self.texts(of: keyed[0]).contains { $0.contains(sentinel) })
    #expect(keyed[1] == .notFound(entity: "setting", id: sentinel))
    for text in Self.texts(of: keyed[1]) {
      #expect(text.contains(sentinel), "\(text)")
    }
    #expect(!keyedWarnings.contains { $0.contains(sentinel) }, "\(keyedWarnings)")
  }

  /// `04` §8, `11` §6.3: a value `JSONEncoder` rejects throws while it is bound, before the statement executes.
  @Test func jsonEncodingFailurePropagates() async throws {
    let db = try await Support.memory(Migrator(migrations: [], schema: Schema(tables: [TgRatio.self])))
    defer { db.close() }

    let (error, statements) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.insert(TgRatio.Draft(ratio: .nan)) }
    }
    #expect(error is EncodingError, "\(String(describing: error))")
    #expect(!(error is LoomORMError))
    #expect(!(error is LoomError))
    #expect(statements.isEmpty)
    #expect(try await Support.count("tg_ratio", on: db) == 0)

    // The same value through the other binding paths.
    let stored = try await db.insert(TgRatio.Draft(ratio: 0.5))
    var changed = stored
    changed.ratio = .infinity
    let (others, later) = await db.recordingExecutedSQL {
      [
        await Support.error { _ = try await db.update(changed) },
        await Support.error { _ = try await db.update(stored.id) { $0.ratio = .set(.nan) } },
        await Support.error { _ = try await db.upsert(changed) },
        await Support.error {
          _ = try await db.insert(contentsOf: [TgRatio.Draft(ratio: 1), TgRatio.Draft(ratio: .nan)])
        },
      ].map { $0 is EncodingError }
    }
    #expect(others == [true, true, true, true])
    // Only the batch executed anything: its scope and its first draft.
    #expect(
      later == ["BEGIN IMMEDIATE TRANSACTION", TgRatio.insertSQL, "ROLLBACK TRANSACTION"]
    )
    #expect(try await db.find(TgRatio.self, id: stored.id) == stored)
    #expect(try await Support.count("tg_ratio", on: db) == 1)
  }

  // MARK: A returned row that cannot be decoded

  /// One way a stored value is unreadable for a model.
  struct Defect: Sendable {
    /// Schema drift applied after the open (`redefine` arguments), `nil` when the declared table already takes
    /// the unreadable value.
    var drift: (old: String, new: String)?
    /// The `SET` clause that makes the stored rows unreadable.
    var corruption: String
    /// Whether an error is the one decoding the value throws.
    var matches: @Sendable (any Error) -> Bool
  }

  static func isCore(_ code: LoomCoreErrorCode) -> @Sendable (any Error) -> Bool {
    { ($0 as? LoomError)?.core == code }
  }

  /// A file database holding `T`'s table, and a second connection to the same file opened with LoomCore alone.
  static func openPair<T: TableRecord>(
    _ type: T.Type,
    drift: (old: String, new: String)?
  ) async throws -> (db: Database, second: Database, url: URL) {
    let url = Support.temporaryURL()
    let migrator = Migrator(migrations: [], schema: Schema(tables: [T.self]))
    let db = try await Database.open(url: url, configuration: Support.configuration(migrator))
    if let drift {
      try await redefine(T.tableName, replacing: drift.old, with: drift.new, on: db)
    }
    return (db, try Database.open(url: url), url)
  }

  static func size(of table: String, on db: Database) async throws -> Int {
    try await Support.scalar(Int.self, "SELECT \"size\" FROM \(quotedSQLIdentifier(table))", on: db)
  }

  /// The three scopes of rule 8 for one write of `size = 9` to the single row of `table`, whose returned row
  /// cannot be decoded: outside a transaction scope, inside `write {}` with the error leaving, and inside
  /// `write {}` with the error caught.
  static func checkScopes(
    table: String,
    statement: String,
    defect: Defect,
    db: Database,
    second: Database,
    write: @DatabaseActor (Database) async throws -> Void
  ) async throws {
    let counter = db.getService(TgHookCounter.self)
    defer { db.shutdownService(TgHookCounter.self) }
    func reset() async throws {
      try await db.exec(raw: "UPDATE \(quotedSQLIdentifier(table)) SET \"size\" = 1")
      #expect(try await size(of: table, on: second) == 1)
      counter.reset()
    }

    // Outside a transaction scope: the write is committed.
    try await reset()
    let (outside, statements) = await db.recordingExecutedSQL {
      await Support.error { try await write(db) }
    }
    let (rowChanges, commits) = (counter.rowChanges, counter.commits)
    let thrown = try #require(outside, "\(table): the write did not throw")
    #expect(defect.matches(thrown), "\(table): \(thrown)")
    #expect(!(thrown is LoomORMError))
    #expect(rowChanges == 1, "\(table)")
    #expect(commits == 1, "\(table)")
    #expect(statements.map(normalizedSQL) == [normalizedSQL(statement)], "\(table)")
    #expect(try await size(of: table, on: db) == 9)
    #expect(try await size(of: table, on: second) == 9)

    // Inside `write {}`, the error leaving the block: the write rolls back with the scope.
    try await reset()
    let (leaving, rolledBack) = await db.recordingExecutedSQL {
      await Support.error { try await db.write { db in try await write(db) } }
    }
    #expect(defect.matches(try #require(leaving)), "\(table): \(String(describing: leaving))")
    #expect(
      rolledBack.map(normalizedSQL) == [
        "BEGIN IMMEDIATE TRANSACTION", normalizedSQL(statement), "ROLLBACK TRANSACTION",
      ],
      "\(table)"
    )
    #expect(counter.rowChanges == 1, "\(table)")
    #expect(counter.commits == 0, "\(table)")
    #expect(try await size(of: table, on: db) == 1)
    #expect(try await size(of: table, on: second) == 1)

    // Inside `write {}`, the error caught: the block commits the write.
    try await reset()
    let (caught, committed) = try await db.recordingExecutedSQL {
      try await db.write { db in
        let error = await Support.error { try await write(db) }
        // The scope is intact: the write is visible to the statements that follow in it.
        let visible = try await size(of: table, on: db)
        #expect(visible == 9)
        return error.map(defect.matches)
      }
    }
    #expect(caught == true, "\(table)")
    #expect(committed.first == "BEGIN IMMEDIATE TRANSACTION")
    #expect(committed.last == "COMMIT TRANSACTION")
    #expect(counter.rowChanges == 1, "\(table)")
    #expect(counter.commits == 1, "\(table)")
    #expect(try await size(of: table, on: db) == 9)
    #expect(try await size(of: table, on: second) == 9)
  }

  /// The patch of the case, on the plain model: `db.update(id) { $0.size = .set(9) }`.
  static func checkPatch<T: IdentifiedTableRecord>(
    _ type: T.Type,
    draft: T.Draft,
    defect: Defect
  ) async throws where T.ID == EntityID<T, Int>, T.Patch: TgSizedPatch {
    let (db, second, url) = try await openPair(T.self, drift: defect.drift)
    defer {
      second.close()
      db.close()
      Support.removeDirectory(of: url)
    }
    let table = quotedSQLIdentifier(T.tableName)
    let id = try await db.insert(draft).id
    try await db.exec(raw: "UPDATE \(table) SET \(defect.corruption)")

    // The same value fails a read of the row.
    let read = await Support.error { _ = try await db.find(T.self, id: id) }
    #expect(defect.matches(try #require(read)), "\(T.tableName): \(String(describing: read))")

    try await checkScopes(
      table: T.tableName,
      statement: "UPDATE \(table) SET \"size\" = ? WHERE \(T.primaryKeyPredicate) RETURNING \(T.selectList)",
      defect: defect,
      db: db,
      second: second
    ) { db in
      _ = try await db.update(id) { $0.size = .set(9) }
    }
  }

  /// `update(row)`, `upsert(row)` and `save(row)` on the variant whose unreadable column is `update: false`.
  static func checkFullRowWrites<T: IdentifiedTableRecord & TgSized>(
    _ type: T.Type,
    draft: T.Draft,
    defect: Defect
  ) async throws {
    let (db, second, url) = try await openPair(T.self, drift: defect.drift)
    defer {
      second.close()
      db.close()
      Support.removeDirectory(of: url)
    }
    var row = try await db.insert(draft)
    row.size = 9
    let changed = row
    try await db.exec(raw: "UPDATE \(quotedSQLIdentifier(T.tableName)) SET \(defect.corruption)")

    try await checkScopes(table: T.tableName, statement: T.updateSQL, defect: defect, db: db, second: second) { db in
      _ = try await db.update(changed)
    }
    try await checkScopes(table: T.tableName, statement: T.upsertSQL, defect: defect, db: db, second: second) { db in
      _ = try await db.upsert(changed)
    }
    try await checkScopes(table: T.tableName, statement: T.upsertSQL, defect: defect, db: db, second: second) { db in
      _ = try await db.save(changed)
    }
  }

  /// `insert(draft)` and `insert(contentsOf:)` on the variant whose unreadable column is `insert: false` and
  /// filled by the database.
  static func checkInserts<T: TableRecord>(
    _ type: T.Type,
    draft: T.Draft,
    defect: Defect
  ) async throws {
    let migrator = Migrator(migrations: [], schema: Schema(tables: [T.self]))
    let drift = try #require(defect.drift)

    // One draft: the row is written and stays.
    let single = try await Support.memory(migrator)
    defer { single.close() }
    try await redefine(T.tableName, replacing: drift.old, with: drift.new, on: single)
    let (one, statements) = await single.recordingExecutedSQL {
      await Support.error { _ = try await single.insert(draft) }
    }
    #expect(defect.matches(try #require(one)), "\(T.tableName): \(String(describing: one))")
    #expect(!(one is LoomORMError))
    #expect(statements == [T.insertSQL])
    #expect(
      try await Support.scalar(Int.self, "SELECT COUNT(*) FROM \(quotedSQLIdentifier(T.tableName))", on: single) == 1
    )

    // Three drafts: the batch runs inside `write {}` and rolls back.
    let batch = try await Support.memory(migrator)
    defer { batch.close() }
    try await redefine(T.tableName, replacing: drift.old, with: drift.new, on: batch)
    let (three, batchStatements) = await batch.recordingExecutedSQL {
      await Support.error { _ = try await batch.insert(contentsOf: [draft, draft, draft]) }
    }
    #expect(defect.matches(try #require(three)), "\(T.tableName): \(String(describing: three))")
    #expect(!(three is LoomORMError))
    #expect(batchStatements == ["BEGIN IMMEDIATE TRANSACTION", T.insertSQL, "ROLLBACK TRANSACTION"])
    #expect(
      try await Support.scalar(Int.self, "SELECT COUNT(*) FROM \(quotedSQLIdentifier(T.tableName))", on: batch) == 0
    )

    // Inside a caller's `write {}` the single insert rolls back with the scope, too.
    let scoped = await Support.error { try await single.write { db in _ = try await db.insert(draft) } }
    #expect(defect.matches(try #require(scoped)))
    #expect(try await Support.count(T.tableName, on: single) == 1)
  }

  /// `04` §6.1 rule 8, `11` §6.3: an error thrown while the `RETURNING` row is decoded leaves the write in place;
  /// it is committed outside a transaction scope and rolls back with a scope the error leaves.
  @Test func returnedRowDecodeFailureLeavesTheWrite() async throws {
    // A `String`-backed enum whose stored text no case has: `LoomError.core(.typeMappingFailed)`.
    let unknownCase = Defect(
      drift: nil,
      corruption: #""status" = 'archived'"#,
      matches: Self.isCore(.typeMappingFailed)
    )
    try await Self.checkPatch(TgJob.self, draft: TgJob.Draft(size: 1, status: .queued), defect: unknownCase)
    try await Self.checkFullRowWrites(
      TgFrozenJob.self,
      draft: TgFrozenJob.Draft(size: 1, status: .queued),
      defect: unknownCase
    )
    var unknownDefault = unknownCase
    unknownDefault.drift = (old: "DEFAULT 'queued'", new: "DEFAULT 'archived'")
    try await Self.checkInserts(TgDefaultedJob.self, draft: TgDefaultedJob.Draft(size: 1), defect: unknownDefault)

    // A JSON-valued column whose stored text does not match the property type: `DecodingError`.
    let otherShape = Defect(
      drift: nil,
      corruption: #""tags" = '{"a":1}'"#,
      matches: { $0 is DecodingError }
    )
    try await Self.checkPatch(TgJSONJob.self, draft: TgJSONJob.Draft(size: 1, tags: ["a"]), defect: otherShape)
    try await Self.checkFullRowWrites(
      TgFrozenJSONJob.self,
      draft: TgFrozenJSONJob.Draft(size: 1, tags: ["a"]),
      defect: otherShape
    )
    var otherShapeDefault = otherShape
    otherShapeDefault.drift = (old: "DEFAULT '[]'", new: #"DEFAULT '{"a":1}'"#)
    try await Self.checkInserts(
      TgDefaultedJSONJob.self,
      draft: TgDefaultedJSONJob.Draft(size: 1),
      defect: otherShapeDefault
    )

    // `NULL` in a column the model declares non-optional, after schema drift: `LoomError.core(.nullValue)`.
    let null = Defect(
      drift: (old: #""label" TEXT NOT NULL"#, new: #""label" TEXT"#),
      corruption: #""label" = NULL"#,
      matches: Self.isCore(.nullValue)
    )
    try await Self.checkPatch(TgNullJob.self, draft: TgNullJob.Draft(size: 1, label: "a"), defect: null)
    try await Self.checkFullRowWrites(
      TgFrozenNullJob.self,
      draft: TgFrozenNullJob.Draft(size: 1, label: "a"),
      defect: null
    )
    var nullDefault = null
    nullDefault.drift = (old: #""label" TEXT NOT NULL DEFAULT 'x'"#, new: #""label" TEXT"#)
    try await Self.checkInserts(TgDefaultedNullJob.self, draft: TgDefaultedNullJob.Draft(size: 1), defect: nullDefault)
  }
}
