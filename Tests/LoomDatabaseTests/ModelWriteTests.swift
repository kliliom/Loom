import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 3 part of `01-models-and-macros.md` §11 (`13-roadmap.md` §2): the read-back through `find` of
/// `ColumnDefaultTests`, the empty-patch select of `GeneratedSQLQualificationTests`, and the behavioural cases that
/// call `insert`, `find` or `require`. The Phase 1 suites (`Tests/LoomTests`) ran the generated statements directly.
@DatabaseActor
@Suite struct ModelWriteTests {
  static let schema = Schema(tables: [
    Defaults.self, Stamp.self, InitialValues.self, Represented.self, AuditEntry.self, Tally.self, Hygiene.self,
    Loose.self, SpNames.Owner.self, SpNames.Pet.self,
  ])

  private func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: Self.schema))
  }

  // MARK: ColumnDefaultTests

  /// `01` §6.9 rule 7, §11 `ColumnDefaultTests`: a row inserted by raw SQL that names only the key reads back,
  /// through `find`, with every default equal to the value `Draft()` carries for that column.
  @Test func rowInsertedByRawSQLReadsBackTheDraftDefaultsThroughFind() async throws {
    #expect(Defaults.schema.strict)
    let db = try await open()
    defer { db.close() }
    try await db.exec(raw: #"INSERT INTO "defaults_row" ("id") VALUES (1)"#)
    let row = try #require(try await db.find(Defaults.self, id: 1))
    let draft = Defaults.Draft()
    #expect(row.zero == draft.zero)
    #expect(row.minusFive == draft.minusFive)
    #expect(row.yes == draft.yes)
    #expect(row.no == draft.no)
    #expect(row.one == draft.one)
    #expect(row.minusHalf == draft.minusHalf)
    #expect(row.small == draft.small)
    #expect(row.large == draft.large)
    #expect(row.quoted == draft.quoted)
    #expect(row.empty == draft.empty)
    #expect(row.status == draft.status)
    #expect(row.bytes == draft.bytes)
    #expect(row.uuid == draft.uuid)
    #expect(row.epoch == draft.epoch)
    #expect(row.epochText == draft.epochText)
    #expect(row.tags == draft.tags)
    #expect(row.counts == draft.counts)
    #expect(row.uuidText == draft.uuidText)
    #expect(row.epochMillis == draft.epochMillis)
    #expect(row.fixed == "x")

    // A row inserted through Loom binds the draft's values; the two ways give the same row (rule 7).
    let inserted = try await db.insert(draft)
    var expected = row
    expected.id = inserted.id
    #expect(inserted == expected)
    #expect(try await db.require(Defaults.self, id: inserted.id) == expected)
    #expect(try await db.find(Defaults.self, ids: [inserted.id, 1]) == [expected, row])
    // Both rows hold the same storage classes: the DDL default and the bound value agree.
    let classes = try await Support.strings(
      """
      SELECT DISTINCT typeof("yes") || ',' || typeof("one") || ',' || typeof("bytes") || ',' || typeof("uuid")
        || ',' || typeof("epoch") || ',' || typeof("epoch_millis") || ',' || typeof("uuid_text") FROM "defaults_row"
      """,
      on: db
    )
    #expect(classes == ["integer,real,blob,blob,real,integer,text"])
  }

  /// `01` §11 `ColumnDefaultTests`: `@Column(default: .value("x"), insert: false)` is absent from `insertSQL` and
  /// reads back `"x"`.
  @Test func insertFalseColumnIsAbsentFromTheInsertAndReadsItsDefault() async throws {
    let db = try await open()
    defer { db.close() }
    let (stamp, recording) = try await db.recordingExecutedSQL { try await db.insert(Stamp.Draft()) }
    #expect(recording == [Stamp.insertSQL])
    #expect(!Stamp.insertSQL.components(separatedBy: " RETURNING ")[0].contains(#""tag""#))
    #expect(stamp.tag == "x")
    #expect(try await db.find(Stamp.self, id: stamp.id)?.tag == "x")
    // A full row cannot bring its own value either: the column is not in the statement.
    #expect(try await db.insert(Stamp(id: 9, tag: "mine")).tag == "x")
    #expect(try await db.require(Stamp.self, id: 9).tag == "x")
    #expect(try await db.insert(Defaults.Draft()).fixed == "x")
  }

  // MARK: GeneratedSQLQualificationTests

  /// `01` §5 rule 1, §11 `GeneratedSQLQualificationTests`: on a database opened with LoomCore alone, where an
  /// unknown double-quoted name is still read as a string, the rendered empty-patch select of `AuditEntry` fails at
  /// prepare against a table that lacks `revision`.
  @Test func emptyPatchSelectFailsAtPrepareWithoutTheVersionColumn() async throws {
    let db = try Database.openInMemory()
    defer { db.close() }
    try await db.exec(
      raw: #"CREATE TABLE "audit_log" ("id" INTEGER PRIMARY KEY, "created_at" TEXT, "payload" TEXT, "actor" TEXT)"#
    )
    try await db.exec(raw: #"INSERT INTO "audit_log" VALUES (1, NULL, '{}', 'a')"#)

    for expectedVersion in [0, nil] {
      let (error, recording) = await db.recordingExecutedSQL {
        await Support.error {
          _ = try await db.update(AuditEntry.ID(1), AuditEntry.Patch(), expectedVersion: expectedVersion)
        }
      }
      let message = (error as? LoomError).map { String(describing: $0) } ?? "\(String(describing: error))"
      #expect(error is LoomError)
      #expect(message.contains("no such column"), "\(message)")
      // Nothing ran: the statement did not prepare.
      #expect(recording.allSatisfy { !$0.hasPrefix("SELECT") && !$0.hasPrefix("UPDATE") })
    }
    #expect(try await Support.strings(#"SELECT "actor" FROM "audit_log""#, on: db) == ["a"])

    // The version predicate alone: a table whose `revision` is missing only from the `WHERE` clause cannot be
    // built, so the text is pinned where the column exists.
    let managed = try await open()
    defer { managed.close() }
    let entry = try await managed.insert(AuditEntry.Draft(payload: [:], actor: "a"))
    let (same, rendered) = try await managed.recordingExecutedSQL {
      try await managed.update(entry.id, AuditEntry.Patch(), expectedVersion: 0)
    }
    #expect(same == entry)
    #expect(rendered == [AuditEntry.selectByIDSQL + #" AND "audit_log"."revision" = ?"#])
    #expect(rendered.allSatisfy { $0.contains(#"WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ?"#) })
  }

  // MARK: InitialValueTests

  /// `01` §6.1, §11 `InitialValueTests`: a row inserted from an instance with `isSelected == true` is fetched with
  /// `false`.
  @Test func transientsAreNotStoredAndTakeTheirDefaultAfterARead() async throws {
    let db = try await open()
    defer { db.close() }
    let selected = InitialValues(id: 5, count: 2, tags: ["t"], note: "n", kind: "a", isSelected: true, cache: 9)
    let returned = try await db.insert(selected)
    #expect(returned.isSelected == false)
    #expect(returned.cache == nil)
    #expect(returned != selected)
    let fetched = try #require(try await db.find(InitialValues.self, id: 5))
    #expect(fetched == InitialValues(id: 5, count: 2, tags: ["t"], note: "n", kind: "a"))

    // A draft carries the initial values of the model.
    let fromDraft = try await db.insert(InitialValues.Draft(note: nil, kind: "b"))
    #expect(fromDraft == InitialValues(id: fromDraft.id, kind: "b"))
    #expect(try await db.require(InitialValues.self, id: fromDraft.id).count == 0)
  }

  // MARK: Representations

  private func represented(seenAt: Date, token: UUID = UUID(), ratio: Double = 1.5) -> Represented.Draft {
    Represented.Draft(
      token: token,
      optionalToken: nil,
      seenAt: seenAt,
      leftAt: nil,
      createdAt: Date(timeIntervalSince1970: 0),
      payload: ["k": "v"],
      number: 7,
      ratio: ratio
    )
  }

  /// `01` §3.4, §11 `RepresentationTests`: a row inserted with a date that has a sub-millisecond part is returned
  /// with the rounded date; `UUIDText` stores the upper-case text, and a row written in lower case reads as the
  /// same `UUID`.
  @Test func representationsRoundTripThroughInsertAndFind() async throws {
    let db = try await open()
    defer { db.close() }
    let token = try #require(UUID(uuidString: "0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9"))
    let row = try await db.insert(represented(seenAt: Date(timeIntervalSince1970: 1.2346), token: token))
    #expect(row.seenAt == Date(timeIntervalSince1970: 1.235))
    #expect(row.token == token)
    #expect(try await db.find(Represented.self, id: row.id) == row)
    let stored = try await Support.strings(
      #"SELECT "token" || '|' || "seen_at" || '|' || typeof("seen_at") || '|' || "payload" || '|' || "number" FROM "represented""#,
      on: db
    )
    #expect(stored == [#"0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9|1235|integer|{"k":"v"}|7"#])

    try await db.exec(raw: #"UPDATE "represented" SET "token" = lower("token")"#)
    #expect(try await db.require(Represented.self, id: row.id).token == token)
    // Text that is not a UUID string: the message holds none of the stored text.
    try await db.exec(raw: #"UPDATE "represented" SET "token" = 'not-a-uuid'"#)
    let error = await Support.error { _ = try await db.find(Represented.self, id: row.id) }
    let description = (error as? LoomError).map { String(describing: $0) } ?? ""
    #expect(description.contains("holds text that is not a UUID string"), "\(String(describing: error))")
    #expect(!description.contains("not-a-uuid"))
  }

  /// `01` §3.4, §8, §11 `JSONRepresentationTests`: Foundation's errors reach the caller unwrapped. A row whose JSON
  /// text was overwritten makes the read throw `DecodingError` (the plan's `fetch` is Phase 4; `find` reads the
  /// same row); inserting a `JSON<Double>` holding `.nan` throws `EncodingError`, and no statement ran.
  @Test func jsonErrorsAreFoundationsUnwrapped() async throws {
    let db = try await open()
    defer { db.close() }
    let entry = try await db.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "a"))
    #expect(try await db.find(AuditEntry.self, id: entry.id)?.payload == ["k": "v"])
    try await db.exec(raw: #"UPDATE "audit_log" SET "payload" = 'not json'"#)
    let decoding = await Support.error { _ = try await db.find(AuditEntry.self, id: entry.id) }
    #expect(decoding is DecodingError)
    let required = await Support.error { _ = try await db.require(AuditEntry.self, id: entry.id) }
    #expect(required is DecodingError)
    let listed = await Support.error { _ = try await db.find(AuditEntry.self, ids: [entry.id]) }
    #expect(listed is DecodingError)
    // `exists` decodes no column of the row.
    #expect(try await db.exists(AuditEntry.self, id: entry.id))

    let (encoding, recording) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.insert(represented(seenAt: Date(), ratio: .nan)) }
    }
    #expect(encoding is EncodingError)
    #expect(recording.isEmpty)
    let (batch, batchRecording) = await db.recordingExecutedSQL {
      await Support.error {
        _ = try await db.insert(contentsOf: [represented(seenAt: Date()), represented(seenAt: Date(), ratio: .nan)])
      }
    }
    #expect(batch is EncodingError)
    // The first draft ran and the scope rolled back.
    #expect(batchRecording.first == "BEGIN IMMEDIATE TRANSACTION")
    #expect(batchRecording.last == "ROLLBACK TRANSACTION")
    #expect(try await Support.count("represented", on: db) == 0)
  }

  // MARK: Names

  /// `01` §6.8 rule 7, §11 `modelNamedOwner`: a model named `Owner` next to the generated `OwningRecord` alias.
  /// `Pet.Draft(ownerID: owner.id)` inserts, a patch built with `.set(owner.id)` updates and `owner` is loaded.
  /// (The two models are nested in `SpNames`, which also exercises `nestedModel` of §6.4 at run time.)
  @Test func modelNamedOwner() async throws {
    let db = try await open()
    defer { db.close() }
    let owners = try await db.insert(contentsOf: [SpNames.Owner.Draft(name: "ada"), SpNames.Owner.Draft(name: "bob")])
    let pet = try await db.insert(SpNames.Pet.Draft(ownerID: owners[0].id, mood: Mood(level: 3)))
    #expect(pet.ownerID == owners[0].id)
    #expect(pet.owner == nil)
    #expect(try await db.find(SpNames.Pet.self, id: pet.id)?.owner == owners[0])

    var patch = SpNames.Pet.Patch()
    patch.ownerID = .set(owners[1].id)
    let moved = try await db.update(pet.id, patch)
    #expect(moved.ownerID == owners[1].id)
    let renamed = try await db.update(owners[1].id) { $0.name = .set("bea") }
    #expect(renamed.name == "bea")
    let found = try await db.require(SpNames.Pet.self, id: pet.id)
    #expect(found.owner == renamed)
    #expect(found.mood == Mood(level: 3))
    // Depth one: the loaded owner's own `pets` stay empty; the owner's side loads them.
    #expect(found.owner?.pets.isEmpty == true)
    #expect(try await db.find(SpNames.Owner.self, ids: owners.map(\.id)).map { $0.pets.map(\.id) } == [[], [pet.id]])
  }

  /// `01` §6.8 rule 6, §11 `selfInCopiedText`: `var id: Self.ID` and `var count: Int = Self.start` compile and
  /// round-trip.
  @Test func selfSpellingsRoundTrip() async throws {
    let db = try await open()
    defer { db.close() }
    let tally = try await db.insert(Tally.Draft())
    #expect(tally.count == Tally.start)
    #expect(try await db.find(Tally.self, id: tally.id) == tally)
    let bumped = try await db.update(tally.id) { $0.count = .set(11) }
    #expect(try await db.require(Tally.self, id: tally.id) == bumped)
    #expect(try await db.insert(Tally(id: 30)).count == 10)
  }

  /// `01` §6.8, §11 `hygieneOfLocalNames`: columns named like the locals of the generated code (`result`, `index`,
  /// `stmt`, `value`, …) round-trip through every by-key entry point.
  @Test func columnsNamedLikeGeneratedLocalsRoundTrip() async throws {
    let db = try await open()
    defer { db.close() }
    let row = try await db.insert(
      Hygiene.Draft(
        result: 1,
        qualifier: "q",
        index: 2,
        stmt: "s",
        value: nil,
        row: 3,
        draft: 4,
        tableName: "t",
        schema: "main"
      )
    )
    #expect(try await db.find(Hygiene.self, id: row.id) == row)
    let patched = try await db.update(row.id) {
      $0.result = .set(10)
      $0.index = .set(20)
      $0.stmt = .set("x")
      $0.value = .set("v")
      $0.schema = .set("temp")
    }
    #expect(patched.result == 10 && patched.index == 20 && patched.stmt == "x" && patched.value == "v")
    #expect(patched.qualifier == "q" && patched.row == 3 && patched.draft == 4 && patched.tableName == "t")
    #expect(try await db.find(Hygiene.self, ids: [row.id]) == [patched])
    #expect(try await db.delete(patched))
  }

  /// `01` §11 `NonStrictTests` (`09` §6.1 rule 7): a column of a non-`STRICT` table stores text untouched, and an
  /// integer key of a `WITHOUT ROWID` table is explicit.
  @Test func nonStrictWithoutRowIDTableRoundTrips() async throws {
    let db = try await open()
    defer { db.close() }
    let row = try await db.insert(Loose.Draft(id: 1, raw: Opaque(text: "00123"), label: nil))
    #expect(row.raw.text == "00123")
    #expect(try await Support.scalar(String.self, #"SELECT typeof("raw") FROM "loose""#, on: db) == "text")
    #expect(try await db.find(Loose.self, id: 1) == row)
    #expect(try await db.exists(Loose.self, id: 2) == false)
    #expect(try await db.delete(Loose.self, ids: [1, 2]) == 1)
  }
}
