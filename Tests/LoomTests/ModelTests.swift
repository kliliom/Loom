import Foundation
import Loom
@_spi(Testing) import LoomCore
import Testing

/// `ConformanceTests` (`01-models-and-macros.md` §6.5, §11).
@DatabaseActor
@Suite struct ConformanceTests {
  private func isIdentifiable<T: Identifiable>(_ type: T.Type) -> Bool { true }
  private func isSendable<T: Sendable>(_ type: T.Type) -> Bool { true }
  private func hasRelationships<T: Record>(_ type: T.Type) -> Bool { T.hasRelationships }

  @Test func equatableCoversColumnsRelationshipsAndTransients() {
    let id = UserFile.ID()
    let file = File(id: File.ID(), path: "/a")
    let row = UserFile(id: id, userID: 1, fileID: file.id, size: 1, count: 1)
    var other = row
    #expect(row == other)
    other.size = 2
    #expect(row != other)
    other = row
    other.file = file
    #expect(row != other)
    other = row
    other.attributes = [Attributes(id: 1, userFileID: id, key: "k", value: "v")]
    #expect(row != other)

    // Two rows that differ only in a transient are unequal.
    let entry = AuditEntry(id: 1, payload: [:], actor: "a", revision: 0)
    var selected = entry
    selected.isSelected = true
    #expect(entry != selected)
  }

  @Test func equatableOnlyColumnTypeCompiles() {
    #expect(Pet(id: 1, ownerID: 1, mood: Mood(level: 1)) == Pet(id: 1, ownerID: 1, mood: Mood(level: 1)))
    #expect(Pet(id: 1, ownerID: 1, mood: Mood(level: 1)) != Pet(id: 1, ownerID: 1, mood: Mood(level: 2)))
  }

  @Test func hashableModelGoesIntoASet() {
    let set: Set<Hashed> = [Hashed(id: 1, name: "a"), Hashed(id: 1, name: "a"), Hashed(id: 2, name: "a")]
    #expect(set.count == 2)
  }

  @Test func ownEqualityIsUsed() {
    // Stated in the inheritance clause, in an extension in another file, and not stated at all.
    #expect(CaseBlind(id: 1, name: "A") == CaseBlind(id: 2, name: "a"))
    #expect(CaseBlindElsewhere(id: 1, name: "A") == CaseBlindElsewhere(id: 2, name: "a"))
    #expect(CaseBlindUnstated(id: 1, name: "A") == CaseBlindUnstated(id: 2, name: "a"))
    #expect(CaseBlind(id: 1, name: "A") != CaseBlind(id: 1, name: "b"))
  }

  @Test func recordsAndTheirPartsAreSendable() {
    #expect(isSendable(UserFile.self))
    #expect(isSendable(UserFile.Draft.self))
    #expect(isSendable(UserFile.Patch.self))
    #expect(isSendable(UserFile.Columns.self))
    #expect(isSendable(Membership.ID.self))
    #expect(isSendable(CustomerEvent.self))
  }

  @Test func keyedTypesAreIdentifiable() {
    #expect(isIdentifiable(IdentifiablePlain.self))
    #expect(isIdentifiable(IdentifiableInherited.self))
    #expect(isIdentifiable(IdentifiableSameFile.self))
    #expect(isIdentifiable(IdentifiableOtherFile.self))
    #expect(isIdentifiable(UserFile.self))
    #expect(isIdentifiable(Membership.self))
    #expect(isIdentifiable(FileUsage.self))
    #expect(IdentifiablePlain(id: 3).id == 3)
  }

  @Test func hasRelationshipsThroughAGenericFunction() {
    #expect(hasRelationships(UserFile.self))
    #expect(hasRelationships(User.self) == false)
    #expect(hasRelationships(CustomerEvent.self) == false)
    #expect(hasRelationships(Node.self))
  }

  @Test func fieldAndPatchBasics() {
    var patch = UserFile.Patch()
    #expect(patch.isEmpty)
    #expect(patch.size == .unset)
    patch.size = .set(3)
    patch.count = .set(4)
    #expect(patch.size == .set(3))
    #expect(patch.assignments.map(\.column) == [#""size""#, #""count""#])
    patch.size = .unset
    #expect(patch.assignments.map(\.column) == [#""count""#])
    let optional: Field<Int?> = .set(nil)
    #expect(optional != .unset)
  }

  @Test func columnsNamespaceQualifiesWithAnAlias() {
    #expect(UserFile.columns.size.tableName == "user_file")
    let aliased = UserFile.Columns(qualifier: "uf")
    #expect(aliased.size.tableName == "uf")
    #expect(aliased.userID.columnName == "user_id")
    #expect(Coverage.columns.title.columnName == "headline")
  }
}

/// `ColumnDefaultTests` (`01-models-and-macros.md` §6.9, §11).
@DatabaseActor
@Suite struct ColumnDefaultTests {
  @Test func defaultSQLTexts() {
    let defaults = Dictionary(uniqueKeysWithValues: Defaults.schema.columns.map { ($0.name, $0.defaultSQL) })
    let expected: [String: String?] = [
      "id": nil,
      "zero": "0",
      "minus_five": "-5",
      "yes": "TRUE",
      "no": "FALSE",
      "one": "1.0",
      "minus_half": "-0.5",
      "small": "1e-05",
      "large": "1e+30",
      "quoted": "'it''s'",
      "empty": "''",
      "status": "'draft'",
      "bytes": "X'dead'",
      "uuid": "X'00112233445566778899aabbccddeeff'",
      "epoch": "0.0",
      "epoch_text": "'1970-01-01 00:00:00.000'",
      "tags": "'[]'",
      "counts": #"'{"a":1}'"#,
      "uuid_text": "'00112233-4455-6677-8899-AABBCCDDEEFF'",
      "epoch_millis": "0",
      "fixed": "'x'",
    ]
    #expect(defaults == expected)
    // `.sql` defaults take one pair of parentheses; the version column defaults to 0.
    #expect(AuditEntry.schema.columns[1].defaultSQL == "(CURRENT_TIMESTAMP)")
    #expect(AuditEntry.schema.columns[4].defaultSQL == "0")
    #expect(Coverage.schema.columns[5].defaultSQL == "1.0")
  }

  @Test func rowInsertedByRawSQLReadsBackTheDraftDefaults() async throws {
    #expect(Defaults.schema.strict)
    let db = try await TestDatabase.open([Defaults.self])
    try await db.exec(raw: #"INSERT INTO "defaults_row" ("id") VALUES (1)"#)
    let row = try #require(try await TestDatabase.find(Defaults.self, id: 1, on: db))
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
    #expect(draft.zero == 0 && draft.minusFive == -5 && draft.yes && !draft.no && draft.quoted == "it's")

    // A row inserted through Loom binds the draft's values and reads back the same.
    let inserted = try await TestDatabase.insert(draft, on: db)
    var expected = row
    expected.id = inserted.id
    #expect(inserted == expected)
    let classes = try await TestDatabase.strings(
      #"SELECT DISTINCT typeof("yes") || ',' || typeof("one") || ',' || typeof("bytes") || ',' || typeof("uuid") || ',' || typeof("epoch") || ',' || typeof("epoch_millis") FROM "defaults_row""#,
      on: db
    )
    #expect(classes == ["integer,real,blob,blob,real,integer"])
  }

  @Test func insertFalseColumnIsAbsentFromTheInsertAndReadsItsDefault() async throws {
    #expect(!Defaults.insertSQL.components(separatedBy: " RETURNING ")[0].contains(#""fixed""#))
    #expect(Defaults.insertSQL.components(separatedBy: " RETURNING ")[1].contains(#""defaults_row"."fixed""#))
    let db = try await TestDatabase.open([Defaults.self])
    #expect(try await TestDatabase.insert(Defaults.Draft(), on: db).fixed == "x")
    // The column stays updatable.
    var patch = Defaults.Patch()
    patch.fixed = .set("y")
    #expect(patch.assignments.map(\.column) == [#""fixed""#])
  }
}

/// `ModelCoverageTests` (`01-models-and-macros.md` requirement 15, §11).
@DatabaseActor
@Suite struct ModelCoverageTests {
  /// Field-by-field equality of two schemas, as text for a readable failure.
  private func describe(_ schema: TableSchema) -> [String] {
    var lines = [
      "name=\(schema.name) former=\(schema.formerNames) pk=\(schema.primaryKey) auto=\(schema.autoincrement)"
    ]
    lines.append(
      "strict=\(schema.strict) withoutRowID=\(schema.withoutRowID) checks=\(schema.checks) uniques=\(schema.uniques)"
    )
    for column in schema.columns {
      lines.append(
        "column \(column.name) \(column.storage) nullable=\(column.nullable) default=\(column.defaultSQL ?? "nil") unique=\(column.unique) former=\(column.formerNames)"
      )
    }
    for key in schema.foreignKeys {
      lines.append(
        "fk \(key.columns) target=\(key.target.map { $0.tableName } ?? "nil") table=\(key.targetTable ?? "nil") columns=\(key.targetColumns ?? []) \(key.onDelete) \(key.onUpdate) index=\(key.index)"
      )
    }
    for index in schema.indexes {
      lines.append("index \(index.columns) unique=\(index.unique) name=\(index.name ?? "nil")")
    }
    return lines
  }

  @Test func everyFeatureSchemaEqualsAHandWrittenOne() {
    let expected = TableSchema(
      name: "coverage_item",
      formerNames: ["coverage_old"],
      columns: [
        ColumnSchema(name: "id", storage: .integer, nullable: false),
        ColumnSchema(name: "code", storage: .text, nullable: false, unique: true),
        ColumnSchema(name: "headline", storage: .text, nullable: false, formerNames: ["title"]),
        ColumnSchema(name: "note", storage: .text, nullable: true),
        ColumnSchema(name: "quantity", storage: .integer, nullable: false, defaultSQL: "0"),
        ColumnSchema(name: "ratio", storage: .real, nullable: false, defaultSQL: "1.0"),
        ColumnSchema(name: "created_at", storage: .text, nullable: true, defaultSQL: "(CURRENT_TIMESTAMP)"),
        ColumnSchema(name: "owner_id", storage: .integer, nullable: true),
        ColumnSchema(name: "file_id", storage: .blob, nullable: false),
        ColumnSchema(name: "legacy_id", storage: .integer, nullable: true),
        ColumnSchema(name: "rank", storage: .integer, nullable: false),
        ColumnSchema(name: "score", storage: .real, nullable: false),
      ],
      primaryKey: ["id"],
      autoincrement: true,
      foreignKeys: [
        ForeignKeySchema(
          columns: ["owner_id"],
          target: User.self,
          onDelete: .setNull,
          onUpdate: .noAction,
          index: false
        ),
        ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .cascade, onUpdate: .cascade),
        ForeignKeySchema(
          columns: ["legacy_id"],
          targetTable: "legacy_user",
          targetColumns: ["pk"],
          onDelete: .restrict,
          onUpdate: .cascade
        ),
      ],
      indexes: [
        IndexSchema(columns: ["rank"]),
        IndexSchema(columns: ["score", "rank"]),
        IndexSchema(columns: ["headline", "note"], unique: true, name: "uq_coverage_headline"),
      ],
      uniques: [],
      checks: [#""quantity" >= 0"#, #"length("code") > 0"#],
      strict: true,
      withoutRowID: false
    )
    #expect(describe(Coverage.schema) == describe(expected))
    #expect(Coverage.schema.columns == expected.columns)
    #expect(Coverage.schema.indexes == expected.indexes)
  }

  @Test func nonStrictWithoutRowIDSchemaEqualsAHandWrittenOne() {
    let expected = TableSchema(
      name: "loose",
      columns: [
        ColumnSchema(name: "id", storage: .integer, nullable: false),
        ColumnSchema(name: "raw", storage: .any, nullable: false),
        ColumnSchema(name: "label", storage: .text, nullable: true),
      ],
      primaryKey: ["id"],
      strict: false,
      withoutRowID: true
    )
    #expect(describe(Loose.schema) == describe(expected))
  }

  @Test func everyFeatureModelRoundTrips() async throws {
    let db = try await TestDatabase.open([User.self, File.self, Coverage.self], foreignKeys: false)
    let draft = Coverage.Draft(
      code: "c",
      title: "t",
      note: nil,
      ownerID: nil,
      fileID: File.ID(),
      legacyID: nil,
      rank: 1,
      score: 2
    )
    #expect(draft.quantity == 0 && draft.ratio == 1 && draft.createdAt == nil && draft.id == nil)
    let row = try await TestDatabase.insert(draft, on: db)
    #expect(row.id == 1)
    #expect(row.createdAt != nil)
    #expect(try await TestDatabase.find(Coverage.self, id: row.id, on: db) == row)
    var changed = row
    changed.title = "u"
    changed.note = "n"
    #expect(try await TestDatabase.update(changed, on: db) == changed)
    #expect(try await TestDatabase.upsert(changed, on: db) == changed)
  }

  private static let exampleTables: [any TableRecord.Type] = [
    User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Group.self, Membership.self, Setting.self,
    Counter.self, LogLine.self, UserProfile.self, Favorite.self, Stamp.self, Coupon.self, Ticket.self, Serial.self,
    Ledger.self, Slot.self, Node.self, Twig.self, Writer.self, Document.self, Reader.self, Attachment.self,
    Revision.self, SoftLink.self, Collector.self, Channel.self, ChannelLine.self, Owner.self, Pet.self, Squad.self,
    Tag.self, Coverage.self, Loose.self, Defaults.self, Represented.self, EveryType.self, InitialValues.self,
    Tally.self, Hygiene.self, Marker.self, Hashed.self,
  ]

  /// What a model cannot declare: a `UNIQUE` table constraint and a multi-column foreign key.
  @Test func modelsDeclareNoUniquesAndOnlySingleColumnForeignKeys() {
    for table in Self.exampleTables {
      #expect(table.schema.uniques.isEmpty, "\(table.tableName)")
      #expect(table.schema.foreignKeys.allSatisfy { $0.columns.count == 1 }, "\(table.tableName)")
      #expect(table.foreignKeys.allSatisfy { $0.columns.count == 1 }, "\(table.tableName)")
    }
  }

  /// Every example table's DDL is accepted by SQLite and agrees with the generated metadata.
  @Test func everyExampleTableIsCreatedAndMatchesItsMetadata() async throws {
    let db = try await TestDatabase.open(Self.exampleTables, foreignKeys: false)
    for table in Self.exampleTables {
      #expect(table.schema.name == table.tableName)
      #expect(table.schema.columns.map(\.name) == table.columnNames)
      let info = try await db.tableInfo(table.tableName)
      #expect(info.map(\.name) == table.columnNames, "\(table.tableName)")
      // Every static read statement prepares against the created table.
      _ = try await db.query(raw: "SELECT \(table.selectList) FROM \(quotedSQLIdentifier(table.tableName)) LIMIT 0") {
        _,
        _,
        _ in 0
      }
    }
  }
}
