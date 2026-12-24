import Foundation
import Loom
@_spi(Testing) import LoomCore
import Testing

/// `GeneratedSQLTests` (`01-models-and-macros.md` §11): every static statement of the
/// hand-written expansions, executed through LoomCore on tables created with
/// `createTableSQL()`. The texts are compared verbatim with §5 of `01`, `02` and `04`.
@DatabaseActor
@Suite struct GeneratedSQLTests {
  // MARK: Statement texts

  @Test func userFileStatementTexts() {
    let list =
      #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
    #expect(UserFile.tableName == "user_file")
    #expect(UserFile.columnNames == ["id", "user_id", "file_id", "size", "count"])
    #expect(UserFile.selectList == list)
    #expect(UserFile.selectByIDSQL == #"SELECT \#(list) FROM "user_file" WHERE "user_file"."id" = ?"#)
    #expect(UserFile.existsByIDSQL == #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#)
    #expect(UserFile.deleteByIDSQL == #"DELETE FROM "user_file" WHERE "user_file"."id" = ? RETURNING 1"#)
    #expect(
      UserFile.insertSQL
        == #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING \#(list)"#
    )
    #expect(
      UserFile.insertIfAbsentSQL
        == #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING \#(list)"#
    )
    #expect(
      UserFile.updateSQL
        == #"UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING \#(list)"#
    )
    #expect(
      UserFile.upsertSQL
        == #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "file_id" = "excluded"."file_id", "size" = "excluded"."size", "count" = "excluded"."count" RETURNING \#(list)"#
    )
    #expect(UserFile.upsertUpdatesOnConflict)
    #expect(UserFile.versionColumn == nil)
  }

  @Test func auditEntryStatementTexts() {
    let list =
      #""audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
    #expect(AuditEntry.selectList == list)
    #expect(
      AuditEntry.insertSQL
        == #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING \#(list)"#
    )
    #expect(
      AuditEntry.updateSQL
        == #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING \#(list)"#
    )
    #expect(
      AuditEntry.upsertSQL
        == #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 RETURNING \#(list)"#
    )
    #expect(AuditEntry.deleteByIDSQL == #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ? RETURNING 1"#)
    #expect(AuditEntry.versionColumn == "revision")
    #expect(AuditEntry.upsertUpdatesOnConflict)
  }

  @Test func linkTableHasNothingToUpdate() {
    // `Favorite` (`04` §5.6): every column is a key column.
    #expect(Favorite.updateSQL == Favorite.selectByIDSQL)
    #expect(
      Favorite.upsertSQL.hasSuffix(
        #"ON CONFLICT ("user_id", "file_id") DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id""#
      )
    )
    #expect(Favorite.upsertUpdatesOnConflict == false)
    #expect(Favorite.Patch().assignments.isEmpty)
    #expect(Favorite.Patch().isEmpty)
  }

  @Test func insertFalseColumnUpdatesButDoesNotUpsert() {
    // `Stamp` (`04` §5.7): a real UPDATE beside a DO NOTHING upsert.
    #expect(Stamp.insertSQL == #"INSERT INTO "stamp" ("id") VALUES (?) RETURNING "stamp"."id", "stamp"."tag""#)
    #expect(
      Stamp.updateSQL == #"UPDATE "stamp" SET "tag" = ? WHERE "stamp"."id" = ? RETURNING "stamp"."id", "stamp"."tag""#
    )
    #expect(
      Stamp.upsertSQL
        == #"INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#
    )
    #expect(Stamp.upsertUpdatesOnConflict == false)
  }

  @Test func versionOnlyTypeBumpsTheVersionAlone() {
    #expect(
      Marker.updateSQL
        == #"UPDATE "marker" SET "v" = "marker"."v" + 1 WHERE "marker"."id" = ? AND "marker"."v" = ? RETURNING "marker"."id", "marker"."v""#
    )
    #expect(Marker.upsertUpdatesOnConflict)
  }

  // MARK: UserFile

  @Test func userFileStatementsExecute() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    let user = try await TestDatabase.insert(User.Draft(name: "ada"), on: db)
    let other = try await TestDatabase.insert(User.Draft(name: "bob"), on: db)
    let file = try await TestDatabase.insert(File.Draft(path: "/a"), on: db)

    // insertSQL with the draft binder; the draft's key defaults to a fresh UUID.
    let draft = UserFile.Draft(userID: user.id, fileID: file.id, size: 3, count: 4)
    let inserted = try await TestDatabase.insert(draft, on: db)
    #expect(inserted == UserFile(id: draft.id, userID: user.id, fileID: file.id, size: 3, count: 4))
    #expect(inserted.total == 12)
    #expect(inserted.file == nil)
    #expect(inserted.attributes.isEmpty)

    // selectByIDSQL and existsByIDSQL.
    #expect(try await TestDatabase.find(UserFile.self, id: inserted.id, on: db) == inserted)
    #expect(try await TestDatabase.exists(UserFile.self, id: inserted.id, on: db))
    #expect(try await TestDatabase.find(UserFile.self, id: UserFile.ID(), on: db) == nil)
    #expect(try await TestDatabase.exists(UserFile.self, id: UserFile.ID(), on: db) == false)

    // insertIfAbsentSQL returns no row on a key conflict and the stored row stays.
    var conflicting = draft
    conflicting.size = 99
    #expect(try await TestDatabase.insertIfAbsent(conflicting, on: db) == nil)
    #expect(try await TestDatabase.find(UserFile.self, id: inserted.id, on: db)?.size == 3)
    let absent = try await TestDatabase.insertIfAbsent(
      UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1),
      on: db
    )
    #expect(absent?.size == 1)

    // updateSQL writes every non-key column and returns the row.
    var changed = inserted
    changed.userID = other.id
    changed.size = 30
    changed.count = 40
    #expect(try await TestDatabase.update(changed, on: db) == changed)
    #expect(try await TestDatabase.find(UserFile.self, id: inserted.id, on: db) == changed)
    var unknown = changed
    unknown.id = UserFile.ID()
    #expect(try await TestDatabase.update(unknown, on: db) == nil)

    // upsertSQL updates on conflict and inserts otherwise; both return the row.
    changed.size = 31
    #expect(try await TestDatabase.upsert(changed, on: db) == changed)
    #expect(try await TestDatabase.upsert(unknown, on: db) == unknown)
    #expect(try await TestDatabase.scalar(Int.self, #"SELECT COUNT(*) FROM "user_file""#, on: db) == 3)

    // The row binder of insertSQL keeps an explicit key.
    let explicit = UserFile(id: UserFile.ID(), userID: user.id, fileID: file.id, size: 5, count: 6)
    #expect(try await TestDatabase.insert(row: explicit, on: db) == explicit)

    // deleteByIDSQL tells whether a row existed.
    #expect(try await TestDatabase.delete(UserFile.self, id: inserted.id, on: db))
    #expect(try await TestDatabase.delete(UserFile.self, id: inserted.id, on: db) == false)
    #expect(try await TestDatabase.exists(UserFile.self, id: inserted.id, on: db) == false)
  }

  @Test func draftInitFromRowCopiesEveryColumn() {
    let row = UserFile(id: UserFile.ID(), userID: 4, fileID: File.ID(), size: 1, count: 2)
    let draft = UserFile.Draft(row)
    #expect(draft.id == row.id)
    #expect(draft.userID == row.userID)
    #expect(draft.fileID == row.fileID)
    #expect(draft.size == 1)
    #expect(draft.count == 2)
    // An existing integer key is kept, not reset to nil.
    #expect(User.Draft(User(id: 7, name: "x")).id == 7)
  }

  // MARK: User

  @Test func userStatementsExecuteAndTheRowidIsAssigned() async throws {
    let db = try await TestDatabase.open([User.self])
    let first = try await TestDatabase.insert(User.Draft(name: "ada"), on: db)
    let second = try await TestDatabase.insert(User.Draft(name: "bob"), on: db)
    #expect(first == User(id: 1, name: "ada"))
    #expect(second.id == 2)
    // An explicit key is kept, through the draft and through the row binder.
    #expect(try await TestDatabase.insert(User.Draft(id: 10, name: "cy"), on: db).id == 10)
    #expect(try await TestDatabase.insert(row: User(id: 20, name: "di"), on: db).id == 20)

    #expect(try await TestDatabase.find(User.self, id: 2, on: db) == second)
    #expect(try await TestDatabase.exists(User.self, id: 10, on: db))
    #expect(try await TestDatabase.update(User(id: 2, name: "bobby"), on: db) == User(id: 2, name: "bobby"))
    #expect(try await TestDatabase.upsert(User(id: 2, name: "rob"), on: db)?.name == "rob")
    #expect(try await TestDatabase.upsert(User(id: 30, name: "eve"), on: db) == User(id: 30, name: "eve"))
    #expect(try await TestDatabase.delete(User.self, id: 1, on: db))
    #expect(
      try await TestDatabase.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["rob", "cy", "di", "eve"]
    )
  }

  // MARK: AuditEntry

  @Test func auditEntryCoalesceDefaultFillsTheTimestamp() async throws {
    let db = try await TestDatabase.open([AuditEntry.self])
    let before = Date().addingTimeInterval(-2)
    let entry = try await TestDatabase.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "ada"), on: db)
    let createdAt = try #require(entry.createdAt)
    #expect(createdAt > before)
    #expect(createdAt < Date().addingTimeInterval(2))
    #expect(
      try await TestDatabase.scalar(String.self, #"SELECT typeof("created_at") FROM "audit_log""#, on: db) == "text"
    )

    // An explicit date is stored as given, to the millisecond.
    let moment = Date(timeIntervalSince1970: 1_700_000_000.25)
    let dated = try await TestDatabase.insert(AuditEntry.Draft(createdAt: moment, payload: [:], actor: "bob"), on: db)
    #expect(dated.createdAt == moment)
  }

  @Test func auditEntryVersionStartsAtZeroAndUpdatesCheckIt() async throws {
    let db = try await TestDatabase.open([AuditEntry.self])
    let entry = try await TestDatabase.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "ada"), on: db)
    #expect(entry.id == 1)
    #expect(entry.revision == 0)
    #expect(entry.payload == ["k": "v"])
    #expect(entry.actor == "ada")
    #expect(entry.isSelected == false)

    // updateSQL bumps the version and leaves `actor` (`update: false`) alone.
    var changed = entry
    changed.payload = ["k": "w"]
    let updated = try #require(try await TestDatabase.update(changed, on: db))
    #expect(updated.revision == 1)
    #expect(updated.payload == ["k": "w"])
    #expect(updated.actor == "ada")

    // The same row again carries the old version: no row comes back and nothing is written.
    changed.payload = ["k": "x"]
    #expect(try await TestDatabase.update(changed, on: db) == nil)
    #expect(try await TestDatabase.find(AuditEntry.self, id: entry.id, on: db)?.payload == ["k": "w"])
  }

  @Test func auditEntryUpsertReusesTheBoundTimestamp() async throws {
    let db = try await TestDatabase.open([AuditEntry.self])
    let moment = Date(timeIntervalSince1970: 1_700_000_000)
    let entry = try await TestDatabase.insert(AuditEntry.Draft(createdAt: moment, payload: [:], actor: "ada"), on: db)

    // The conflict branch writes what `update(row)` would: a nil property stores NULL, not the default.
    var cleared = entry
    cleared.createdAt = nil
    cleared.payload = ["a": "b"]
    let first = try #require(try await TestDatabase.upsert(cleared, on: db))
    #expect(first.createdAt == nil)
    #expect(first.payload == ["a": "b"])
    #expect(first.revision == 1)
    #expect(try await TestDatabase.upsert(cleared, on: db)?.revision == 2)

    // The insert branch applies the default and starts the version at 0.
    let fresh = AuditEntry(id: 50, createdAt: nil, payload: [:], actor: "new", revision: 9)
    let inserted = try #require(try await TestDatabase.upsert(fresh, on: db))
    #expect(inserted.createdAt != nil)
    #expect(inserted.revision == 0)
    #expect(try await TestDatabase.delete(AuditEntry.self, id: 50, on: db))
  }

  @Test func patchAssignmentsListSetFieldsInColumnOrder() async throws {
    var patch = AuditEntry.Patch()
    #expect(patch.isEmpty)
    patch.payload = .set(["k": "v"])
    patch.createdAt = .set(nil)
    #expect(patch.assignments.map(\.column) == [#""created_at""#, #""payload""#])
    #expect(patch.isEmpty == false)

    // The binders bind the stored form: a patch rendered by hand writes NULL and JSON text.
    let db = try await TestDatabase.open([AuditEntry.self])
    let entry = try await TestDatabase.insert(AuditEntry.Draft(payload: [:], actor: "ada"), on: db)
    let assignments = patch.assignments
    let set = assignments.map { "\($0.column) = ?" }.joined(separator: ", ")
    let id = entry.id
    try await db.exec(
      raw: "UPDATE \"audit_log\" SET \(set) WHERE \(AuditEntry.primaryKeyPredicate)",
      binder: { stmt, index in
        for assignment in assignments {
          try assignment.binder(stmt, &index)
        }
        try id.bind(to: stmt, at: &index)
      }
    )
    let stored = try #require(try await TestDatabase.find(AuditEntry.self, id: entry.id, on: db))
    #expect(stored.createdAt == nil)
    #expect(stored.payload == ["k": "v"])
    #expect(try await TestDatabase.scalar(String.self, #"SELECT "payload" FROM "audit_log""#, on: db) == #"{"k":"v"}"#)
  }

  // MARK: Other shapes

  @Test func linkTableUpdateReadsTheStoredRow() async throws {
    let db = try await TestDatabase.open([User.self, File.self, Favorite.self])
    let user = try await TestDatabase.insert(User.Draft(name: "ada"), on: db)
    let file = try await TestDatabase.insert(File.Draft(path: "/a"), on: db)
    let favorite = try await TestDatabase.insert(Favorite.Draft(userID: user.id, fileID: file.id), on: db)
    #expect(try await TestDatabase.update(favorite, on: db) == favorite)
    // DO NOTHING: the upsert of a stored row returns no row.
    #expect(try await TestDatabase.upsert(favorite, on: db) == nil)
    #expect(try await TestDatabase.delete(Favorite.self, id: favorite.id, on: db))
    #expect(try await TestDatabase.update(favorite, on: db) == nil)
  }

  @Test func stampUsesTheSchemaDefaultAndUpdates() async throws {
    let db = try await TestDatabase.open([Stamp.self])
    let stamp = try await TestDatabase.insert(Stamp.Draft(), on: db)
    #expect(stamp == Stamp(id: 1, tag: "x"))
    #expect(try await TestDatabase.update(Stamp(id: 1, tag: "y"), on: db)?.tag == "y")
    #expect(try await TestDatabase.upsert(Stamp(id: 1, tag: "z"), on: db) == nil)
    #expect(try await TestDatabase.find(Stamp.self, id: 1, on: db)?.tag == "y")
  }

  @Test func versionOnlyTypeUpdates() async throws {
    let db = try await TestDatabase.open([Marker.self])
    let marker = try await TestDatabase.insert(Marker.Draft(), on: db)
    #expect(marker.v == 0)
    #expect(try await TestDatabase.update(marker, on: db)?.v == 1)
    #expect(try await TestDatabase.update(marker, on: db) == nil)
  }

  @Test func keylessTableInsertsAndReturnsTheRow() async throws {
    let db = try await TestDatabase.open([LogLine.self])
    let line = try await TestDatabase.insert(LogLine.Draft(message: "hello", at: 1.5), on: db)
    #expect(line == LogLine(message: "hello", at: 1.5))
    #expect(try await TestDatabase.loadAll(LogLine.self, on: db) == [line])
  }

  @Test func everySupportedColumnTypeRoundTrips() async throws {
    let db = try await TestDatabase.open([EveryType.self])
    let draft = EveryType.Draft(
      int: -5,
      int32: 32,
      int64: .max,
      bool: true,
      float: 1.5,
      double: -2.25,
      string: "it's",
      data: Data([0, 255]),
      uuid: UUID(),
      date: Date(timeIntervalSince1970: 1_700_000_000.5),
      textDate: TextDate(Date(timeIntervalSince1970: 86_400)),
      optionalInt: nil,
      optionalString: "s",
      optionalData: nil,
      status: .published,
      optionalStatus: nil,
      tags: ["a", "b"],
      counts: ["x": 1],
      mood: Mood(level: 3),
      fileID: File.ID()
    )
    let row = try await TestDatabase.insert(draft, on: db)
    #expect(row.int == -5)
    #expect(row.int32 == 32)
    #expect(row.int64 == .max)
    #expect(row.bool)
    #expect(row.float == 1.5)
    #expect(row.double == -2.25)
    #expect(row.string == "it's")
    #expect(row.data == Data([0, 255]))
    #expect(row.uuid == draft.uuid)
    #expect(row.date == draft.date)
    #expect(row.textDate == draft.textDate)
    #expect(row.optionalInt == nil)
    #expect(row.optionalString == "s")
    #expect(row.optionalData == nil)
    #expect(row.status == .published)
    #expect(row.optionalStatus == nil)
    #expect(row.tags == ["a", "b"])
    #expect(row.counts == ["x": 1])
    #expect(row.mood == Mood(level: 3))
    #expect(row.fileID == draft.fileID)
    #expect(try await TestDatabase.find(EveryType.self, id: row.id, on: db) == row)

    // A full update with the optionals flipped.
    var changed = row
    changed.optionalInt = 9
    changed.optionalString = nil
    changed.optionalData = Data([1])
    changed.optionalStatus = .draft
    changed.fileID = nil
    #expect(try await TestDatabase.update(changed, on: db) == changed)

    let types = try await TestDatabase.strings(
      #"SELECT typeof("bool") || ',' || typeof("date") || ',' || typeof("uuid") || ',' || typeof("status") || ',' || typeof("tags") || ',' || typeof("mood") FROM "every_type""#,
      on: db
    )
    #expect(types == ["integer,real,blob,text,text,text"])
  }

  @Test func columnsNamedLikeGeneratedLocalsRoundTrip() async throws {
    // `hygieneOfLocalNames` (`01` §6.8): the generated bodies reach members through `self.`.
    let db = try await TestDatabase.open([Hygiene.self, Slot.self])
    let row = try await TestDatabase.insert(
      Hygiene.Draft(
        result: 1,
        qualifier: "q",
        index: 2,
        stmt: "s",
        value: nil,
        row: 3,
        draft: 4,
        tableName: "t",
        schema: "x"
      ),
      on: db
    )
    #expect(row.result == 1)
    #expect(row.index == 2)
    #expect(row.stmt == "s")
    var patch = Hygiene.Patch()
    patch.result = .set(5)
    patch.value = .set("v")
    patch.index = .set(6)
    #expect(patch.assignments.map(\.column) == [#""result""#, #""index""#, #""value""#])
    #expect(Hygiene.columns.qualifier.columnName == "qualifier")
    #expect(Hygiene.columns.result.tableName == "hygiene")

    let slot = try await TestDatabase.insert(Slot.Draft(index: 1, stmt: "a", result: 2, value: "v"), on: db)
    #expect(slot.id == Slot.ID(index: 1, stmt: "a", result: 2))
    #expect(try await TestDatabase.find(Slot.self, id: slot.id, on: db) == slot)
    #expect(try await TestDatabase.update(Slot(index: 1, stmt: "a", result: 2, value: "w"), on: db)?.value == "w")
    #expect(try await TestDatabase.delete(Slot.self, id: slot.id, on: db))
  }

  @Test func selfInCopiedTextCompilesAndRoundTrips() async throws {
    // `selfInCopiedText` (`01` §6.8 rule 6): `Self` in a written type and in an initial value.
    #expect(Tally(id: 1).count == 10)
    #expect(Tally.Draft().count == 10)
    let db = try await TestDatabase.open([Tally.self])
    let tally = try await TestDatabase.insert(Tally.Draft(), on: db)
    #expect(tally == Tally(id: 1, count: 10))
  }

  // MARK: Views

  @Test func viewRecordReadsItsRows() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    try await TestDatabase.createView(CustomerEvent.self, on: db)
    _ = try await RunningRows.insert(on: db)
    #expect(CustomerEvent.tableName == "v_custom_data")
    #expect(CustomerEvent.selectList == #""v_custom_data"."other_name""#)
    #expect(CustomerEvent.columns.name.columnName == "other_name")
    let events = try await TestDatabase.loadAll(CustomerEvent.self, orderBy: #""other_name""#, on: db)
    #expect(events == [CustomerEvent(name: "a"), CustomerEvent(name: "b"), CustomerEvent(name: "c")])
    #expect(CustomerEvent().name == nil)
  }
}

/// `GeneratedSQLQualificationTests` (`01` §5 rule 1, §11).
@DatabaseActor
@Suite struct GeneratedSQLQualificationTests {
  /// Every by-key statement, against a table that lacks the key column, fails at prepare on a
  /// connection opened with LoomCore alone, where double-quoted strings are still on.
  @Test func missingKeyColumnFailsAtPrepare() async throws {
    let db = try Database.openInMemory()
    let doubleQuotedStrings = try await db.getDoubleQuotedStringLiterals()
    #expect(doubleQuotedStrings.dml)
    try await db.execScript(
      """
      CREATE TABLE "user_file" ("user_id" INTEGER, "file_id" BLOB, "size" INTEGER, "count" INTEGER);
      CREATE TABLE "membership" ("group_id" INTEGER, "role" TEXT);
      CREATE TABLE "audit_log" ("created_at" TEXT, "payload" TEXT, "actor" TEXT, "revision" INTEGER);
      """
    )
    let statements: [String] = [
      UserFile.selectByIDSQL, UserFile.existsByIDSQL, UserFile.deleteByIDSQL, UserFile.updateSQL,
      Membership.selectByIDSQL, Membership.existsByIDSQL, Membership.deleteByIDSQL, Membership.updateSQL,
      AuditEntry.selectByIDSQL, AuditEntry.existsByIDSQL, AuditEntry.deleteByIDSQL, AuditEntry.updateSQL,
    ]
    for sql in statements {
      let error = await TestDatabase.error { try await db.exec(raw: sql, binder: { _ in }) }
      let description = error.map { String(describing: $0) } ?? "no error"
      let found = description.contains("no such column")
      #expect(found, "\(sql) → \(description)")
    }
  }

  @Test func updateFailsAtPrepareWithoutTheVersionColumn() async throws {
    let db = try Database.openInMemory()
    try await db.exec(
      raw: #"CREATE TABLE "audit_log" ("id" INTEGER PRIMARY KEY, "created_at" TEXT, "payload" TEXT, "actor" TEXT)"#
    )
    let error = await TestDatabase.error { try await db.exec(raw: AuditEntry.updateSQL, binder: { _ in }) }
    let description = error.map { String(describing: $0) } ?? "no error"
    let found = description.contains("no such column")
    #expect(found, "\(description)")
  }

  private static let exampleTables: [any IdentifiedTableRecord.Type] = [
    User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Membership.self, Group.self, Favorite.self,
    Stamp.self, Setting.self, Counter.self, Coupon.self, Node.self, Coverage.self, Defaults.self, Slot.self,
    Marker.self,
  ]

  /// In no static statement does a `WHERE` or `RETURNING` clause hold an unqualified column, and
  /// no `INSERT` column list, `SET` target or `ON CONFLICT` target holds a qualified one.
  @Test func readsAreQualifiedAndTargetsAreBare() throws {
    for table in Self.exampleTables {
      let name = quotedSQLIdentifier(table.tableName)
      let quotedColumns = table.columnNames.map { quotedSQLIdentifier($0) }
      let statements = [
        table.selectByIDSQL, table.existsByIDSQL, table.deleteByIDSQL, table.updateSQL, table.upsertSQL,
        table.insertSQL, table.insertIfAbsentSQL,
      ]
      for sql in statements {
        // Reads: after WHERE and after RETURNING every column carries the table name.
        for keyword in [" WHERE ", " RETURNING "] {
          guard let range = sql.range(of: keyword) else { continue }
          var clause = String(sql[range.upperBound...])
          if keyword == " WHERE ", let end = clause.range(of: " RETURNING ") {
            clause = String(clause[..<end.lowerBound])
          }
          let stripped = clause.replacingOccurrences(of: "\(name).", with: "")
          for column in quotedColumns {
            let qualified = clause.components(separatedBy: "\(name).\(column)").count - 1
            let total = stripped.components(separatedBy: column).count - 1
            #expect(qualified == total, "unqualified \(column) in \(keyword)of \(sql)")
          }
        }
        // Targets: the INSERT column list and the conflict target are bare.
        if let open = sql.range(of: "\(name) ("), sql.hasPrefix("INSERT"), let close = sql.range(of: ") VALUES") {
          #expect(!sql[open.upperBound..<close.lowerBound].contains("."), "qualified insert column in \(sql)")
        }
        if let open = sql.range(of: "ON CONFLICT ("), let close = sql.range(of: ") DO ") {
          #expect(!sql[open.upperBound..<close.lowerBound].contains("."), "qualified conflict target in \(sql)")
        }
        // SET targets: the left-hand side of every assignment is a bare name.
        if let set = sql.range(of: " SET ") {
          var list = String(sql[set.upperBound...])
          for end in [" WHERE ", " RETURNING "] {
            if let range = list.range(of: end) { list = String(list[..<range.lowerBound]) }
          }
          for assignment in list.components(separatedBy: ", ") {
            let target = assignment.components(separatedBy: " = ")[0]
            #expect(!target.contains("."), "qualified SET target in \(sql)")
          }
        }
      }
    }
  }

  @Test func keyPredicateIsQualifiedAndInEveryByKeyStatement() {
    #expect(User.primaryKeyPredicate == #""user"."id" = ?"#)
    #expect(Membership.primaryKeyPredicate == #""membership"."user_id" = ? AND "membership"."group_id" = ?"#)
    #expect(FileUsage.primaryKeyPredicate == #""v_file_usage"."id" = ?"#)
    for table in Self.exampleTables {
      for sql in [table.selectByIDSQL, table.existsByIDSQL, table.deleteByIDSQL, table.updateSQL] {
        #expect(sql.contains(table.primaryKeyPredicate), "\(sql)")
      }
    }
    #expect(FileUsage.selectByIDSQL.contains(FileUsage.primaryKeyPredicate))
    #expect(FileUsage.existsByIDSQL.contains(FileUsage.primaryKeyPredicate))
  }
}

/// `InitialValueTests` (`01` §6.1, §11).
@DatabaseActor
@Suite struct InitialValueTests {
  @Test func memberwiseInitCopiesInitialValues() {
    let row = InitialValues(id: 1, kind: "a")
    #expect(row.count == 0)
    #expect(row.tags == [])
    #expect(row.note == nil)
    #expect(row.isSelected == false)
    #expect(row.cache == nil)
  }

  @Test func draftRequiresAnOptionalColumnWithoutInitialValue() {
    // `InitialValues.Draft(kind: "a")` does not compile: `note` has no default in a draft.
    let draft = InitialValues.Draft(note: nil, kind: "a")
    #expect(draft.id == nil)
    #expect(draft.count == 0)
    #expect(draft.tags == [])
    #expect(draft.note == nil)
  }

  @Test func transientsAreNotStoredAndTakeTheirDefaultAfterARead() async throws {
    let db = try await TestDatabase.open([InitialValues.self])
    let selected = InitialValues(id: 5, count: 2, tags: ["t"], note: "n", kind: "a", isSelected: true, cache: 9)
    let returned = try await TestDatabase.insert(row: selected, on: db)
    #expect(returned.isSelected == false)
    #expect(returned.cache == nil)
    #expect(returned != selected)
    let fetched = try #require(try await TestDatabase.find(InitialValues.self, id: 5, on: db))
    #expect(fetched == InitialValues(id: 5, count: 2, tags: ["t"], note: "n", kind: "a"))
    #expect(InitialValues.columnNames == ["id", "count", "tags", "note", "kind"])
  }

  @Test func initialValuesRenderNoDefaultClause() throws {
    let ddl = try InitialValues.schema.createTableSQL()
    #expect(!ddl.contains("DEFAULT"))
    #expect(InitialValues.schema.columns.allSatisfy { $0.defaultSQL == nil })
  }
}

/// `NonStrictTests` (`01` §11, `09` §6.1 rule 7).
@DatabaseActor
@Suite struct NonStrictTests {
  @Test func anyColumnOfANonStrictTableStoresTextUntouched() async throws {
    let db = try await TestDatabase.open([Loose.self])
    let row = try await TestDatabase.insert(Loose.Draft(id: 1, raw: Opaque(text: "00123"), label: nil), on: db)
    #expect(row.raw.text == "00123")
    #expect(try await TestDatabase.scalar(String.self, #"SELECT typeof("raw") FROM "loose""#, on: db) == "text")
    #expect(try await TestDatabase.find(Loose.self, id: 1, on: db)?.raw == Opaque(text: "00123"))
    // `WITHOUT ROWID`: the integer key is explicit and not a rowid.
    #expect(Loose.primaryKeyIsRowID == false)
    #expect(Loose.rowID(of: 1) == nil)
  }
}
