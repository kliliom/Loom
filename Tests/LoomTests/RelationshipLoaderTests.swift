import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

/// `RelationshipLoaderTests` (`05-relationships.md` §11): the unmarked cases, which run on
/// LoomCore alone. "Fetch" means the suite helper `TestDatabase.loadAll`, which reads the
/// parents and then calls `loadRelationships(into:on:)`.
@DatabaseActor
@Suite struct RelationshipLoaderTests {
  static let fileBatch = #"SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN (?, ?)"#
  static let attributesBatch =
    #"SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value" FROM "attributes" WHERE "attributes"."user_file_id" IN (?, ?, ?, ?) ORDER BY "attributes"."id""#

  /// The parents of the running example, read without their relationships.
  private func parents(on db: Database) async throws -> [UserFile] {
    try await TestDatabase.loadAll(UserFile.self, loadingRelationships: false, on: db)
  }

  @Test func toOneLoads() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    let rows = try await RunningRows.insert(on: db)
    var loaded = try await parents(on: db)
    let (_, recording) = try await db.recordingExecutedSQL {
      try await UserFile.loadRelationships(into: &loaded, on: db)
    }
    #expect(loaded.map(\.file) == [rows.files[0], rows.files[1], rows.files[0]])
    #expect(recording.count == 2)
    #expect(recording.filter { $0.contains(#"FROM "file""#) }.count == 1)
    #expect(recording.filter { $0.contains(#"FROM "attributes""#) }.count == 1)
    #expect(UserFile.hasRelationships)
    #expect(User.hasRelationships == false)
  }

  @Test func childStatementTexts() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    _ = try await RunningRows.insert(on: db)
    var loaded = try await parents(on: db)
    let (_, recording) = try await db.recordingExecutedSQL {
      try await UserFile.loadRelationships(into: &loaded, on: db)
    }
    #expect(recording == [Self.fileBatch, Self.attributesBatch])
  }

  @Test func childStatementPlan() async throws {
    let db = try await TestDatabase.open(
      TestDatabase.runningTables + [Squad.self, MembershipNote.self],
      foreignKeys: false
    )
    #expect(
      MembershipNote.schema.createIndexSQL() == [
        #"CREATE INDEX "idx_membership_note_user_id_group_id" ON "membership_note" ("user_id", "group_id")"#
      ]
    )
    let composite = InListSQL.select(
      MembershipNote.self,
      columns: ["user_id", "group_id"],
      count: 2,
      orderBy: ["id"]
    )
    let compositePlan = try await plan(of: composite, on: db)
    #expect(
      compositePlan.contains {
        $0.contains(
          "SEARCH membership_note USING INDEX idx_membership_note_user_id_group_id (user_id=? AND group_id=?)"
        )
      }
    )
    #expect(!compositePlan.contains { $0.contains("SCAN membership_note") })
    let single = try await plan(of: Self.attributesBatch, on: db)
    #expect(
      single.contains { $0.contains("SEARCH attributes USING INDEX idx_attributes_user_file_id (user_file_id=?)") }
    )
  }

  private func plan(of sql: String, on db: Database) async throws -> [String] {
    try await db.query(raw: "EXPLAIN QUERY PLAN \(sql)") { stmt, _, _ in
      try String.column(of: stmt, at: 3)
    }
  }

  @Test func toOneDangling() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables, foreignKeys: false)
    try await TestDatabase.insert(UserFile.Draft(userID: 1, fileID: File.ID(), size: 1, count: 1), on: db)
    let loaded = try await TestDatabase.loadAll(UserFile.self, on: db)
    #expect(loaded.count == 1)
    #expect(loaded[0].file == nil)
    #expect(loaded[0].attributes.isEmpty)
  }

  @Test func toOneNullable() async throws {
    // §5.3: five attachments, two without an owner, three over two users.
    let db = try await TestDatabase.open([User.self, Attachment.self])
    let ada = try await TestDatabase.insert(User.Draft(name: "ada"), on: db)
    let bob = try await TestDatabase.insert(User.Draft(name: "bob"), on: db)
    for owner in [ada.id, nil, bob.id, nil, ada.id] {
      try await TestDatabase.insert(Attachment.Draft(ownerID: owner), on: db)
    }
    var loaded = try await TestDatabase.loadAll(Attachment.self, loadingRelationships: false, on: db)
    let (_, recording) = try await db.recordingExecutedSQL {
      try await Attachment.loadRelationships(into: &loaded, on: db)
    }
    #expect(loaded.map(\.owner) == [ada, nil, bob, nil, ada])
    #expect(recording == [#"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (?, ?)"#])

    // All keys nil: no child statement.
    var orphans = loaded.filter { $0.ownerID == nil }
    let (_, none) = try await db.recordingExecutedSQL {
      try await Attachment.loadRelationships(into: &orphans, on: db)
    }
    #expect(none.isEmpty)
    #expect(orphans.allSatisfy { $0.owner == nil })
  }

  @Test func toManyLoads() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    let rows = try await RunningRows.insert(on: db)
    let loaded = try await TestDatabase.loadAll(UserFile.self, on: db)
    #expect(loaded.map(\.id) == rows.userFiles.map(\.id))
    #expect(loaded[0].attributes.map(\.key) == ["a", "c"])
    #expect(loaded[1].attributes == [])
    #expect(loaded[2].attributes.map(\.key) == ["b"])
    #expect(loaded[0].attributes.allSatisfy { $0.userFileID == loaded[0].id })
  }

  @Test func toManyOrdering() async throws {
    // Children inserted out of key order come back ordered by the child's primary key.
    let db = try await TestDatabase.open(TestDatabase.runningTables + [Channel.self, ChannelLine.self])
    _ = try await RunningRows.insert(on: db)
    let loaded = try await TestDatabase.loadAll(UserFile.self, on: db)
    #expect(loaded[0].attributes.map(\.id) == [1, 3])

    // A child table without a primary key comes back in rowid order.
    let channel = try await TestDatabase.insert(Channel.Draft(name: "general"), on: db)
    let other = try await TestDatabase.insert(Channel.Draft(name: "random"), on: db)
    for (id, text) in [(channel.id, "z"), (other.id, "m"), (channel.id, "a"), (channel.id, "k")] {
      try await TestDatabase.insert(ChannelLine.Draft(channelID: id, text: text), on: db)
    }
    var channels = try await TestDatabase.loadAll(Channel.self, loadingRelationships: false, on: db)
    let (_, recording) = try await db.recordingExecutedSQL {
      try await Channel.loadRelationships(into: &channels, on: db)
    }
    #expect(channels[0].lines.map(\.text) == ["z", "a", "k"])
    #expect(channels[1].lines.map(\.text) == ["m"])
    #expect(
      recording == [
        #"SELECT "channel_line"."channel_id", "channel_line"."text" FROM "channel_line" WHERE "channel_line"."channel_id" IN (?, ?) ORDER BY "channel_line"."rowid""#
      ]
    )
  }

  @Test func toOneToIdentifiedView() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables + [SoftLink.self])
    try await TestDatabase.createView(FileUsage.self, on: db)
    let rows = try await RunningRows.insert(on: db)
    let unused = try await TestDatabase.insert(File.Draft(path: "/unused"), on: db)
    try await TestDatabase.insert(SoftLink.Draft(fileID: rows.files[0].id, userID: 1, collectorID: nil), on: db)
    try await TestDatabase.insert(SoftLink.Draft(fileID: unused.id, userID: 1, collectorID: nil), on: db)
    let links = try await TestDatabase.loadAll(SoftLink.self, on: db)
    // `references: .none` still loads the to-one (`referencesNoneStillLoadsToOne`).
    #expect(links.map(\.file) == [rows.files[0], unused])
    #expect(links[0].usage == FileUsage(id: rows.files[0].id, totalSize: 80))
    #expect(links[1].usage == nil)
    #expect(SoftLink.foreignKeys.isEmpty)
    #expect(SoftLink.schema.foreignKeys.isEmpty)
    #expect(SoftLink.schema.createIndexSQL().isEmpty)
  }

  @Test func parentOrderPreserved() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    let rows = try await RunningRows.insert(on: db)
    let loaded = try await TestDatabase.loadAll(UserFile.self, orderBy: #""size" DESC"#, on: db)
    #expect(loaded.map(\.size) == [30, 20, 10])
    #expect(loaded.map(\.file?.id) == [rows.files[0].id, rows.files[1].id, rows.files[0].id])
    #expect(loaded.map { $0.attributes.count } == [1, 0, 2])
  }

  @Test func emptyParents() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    var none: [UserFile] = []
    let (_, recording) = try await db.recordingExecutedSQL {
      try await UserFile.loadRelationships(into: &none, on: db)
    }
    #expect(recording.isEmpty)
    #expect(none.isEmpty)
    // The default of a record without relationships does nothing.
    var users = [User(id: 1, name: "a")]
    let (_, nothing) = try await db.recordingExecutedSQL {
      try await User.loadRelationships(into: &users, on: db)
    }
    #expect(nothing.isEmpty)
  }

  @Test func loaderOpensNoTransaction() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    _ = try await RunningRows.insert(on: db)
    var loaded = try await parents(on: db)
    let (_, recording) = try await db.recordingExecutedSQL {
      try await UserFile.loadRelationships(into: &loaded, on: db)
    }
    #expect(!recording.isEmpty)
    #expect(!recording.contains { $0.hasPrefix("BEGIN") || $0.hasPrefix("SAVEPOINT") })
  }

  /// `count` owners with one pet each, inserted in one transaction.
  private func insertOwners(_ count: Int, on db: Database) async throws {
    try await db.transaction { _ in
      for number in 1...count {
        try await TestDatabase.insert(Owner.Draft(name: "o\(number)"), on: db)
        try await TestDatabase.insert(Pet.Draft(ownerID: Owner.ID(number), mood: Mood(level: number)), on: db)
      }
    }
  }

  private func placeholders(in sql: String) -> Int {
    sql.filter { $0 == "?" }.count
  }

  @Test func chunkingAt501() async throws {
    let db = try await TestDatabase.open([Owner.self, Pet.self])
    try await insertOwners(1200, on: db)
    let all = try await TestDatabase.loadAll(Owner.self, loadingRelationships: false, on: db)

    var first = Array(all.prefix(501))
    let (_, two) = try await db.recordingExecutedSQL {
      try await Owner.loadRelationships(into: &first, on: db)
    }
    #expect(two.map(placeholders) == [500, 1])
    #expect(first.allSatisfy { $0.pets.count == 1 && $0.pets[0].ownerID == $0.id })

    var everyone = all
    let (_, three) = try await db.recordingExecutedSQL {
      try await Owner.loadRelationships(into: &everyone, on: db)
    }
    #expect(three.map(placeholders) == [500, 500, 256])
    // Padded duplicates have no effect: every parent has exactly its own child.
    #expect(everyone.allSatisfy { $0.pets.count == 1 && $0.pets[0].mood.level == $0.id.rawValue })

    // The to-one direction chunks the same way.
    var pets = try await TestDatabase.loadAll(Pet.self, loadingRelationships: false, on: db)
    let (_, toOne) = try await db.recordingExecutedSQL {
      try await Pet.loadRelationships(into: &pets, on: db)
    }
    #expect(toOne.map(placeholders) == [500, 500, 256])
    #expect(pets.allSatisfy { $0.owner?.id == $0.ownerID })
  }

  @Test func bucketTexts() async throws {
    let db = try await TestDatabase.open([Owner.self, Pet.self])
    try await insertOwners(500, on: db)
    let all = try await TestDatabase.loadAll(Owner.self, loadingRelationships: false, on: db)
    var texts = Set<String>()
    for count in 1...500 {
      var some = Array(all.prefix(count))
      let (_, recording) = try await db.recordingExecutedSQL {
        try await Owner.loadRelationships(into: &some, on: db)
      }
      #expect(recording.count == 1)
      texts.formUnion(recording)
    }
    #expect(texts.count == 10)
    #expect(Set(texts.map(placeholders)) == Set(RelationshipLoader.buckets))
    #expect(RelationshipLoader.chunkSize == 500)
    #expect(RelationshipLoader.buckets == [1, 2, 4, 8, 16, 32, 64, 128, 256, 500])
  }

  @Test func compositeParentKey() async throws {
    let db = try await TestDatabase.open([Squad.self, MembershipNote.self], foreignKeys: false)
    try await db.transaction { _ in
      for number in 1...501 {
        try await TestDatabase.insert(Squad.Draft(userID: User.ID(number), groupID: Group.ID(number % 7)), on: db)
      }
      for (user, text) in [(2, "b"), (1, "a"), (2, "c")] {
        try await TestDatabase.insert(
          MembershipNote.Draft(userID: User.ID(user), groupID: Group.ID(user % 7), text: text),
          on: db
        )
      }
      // The same user in another group belongs to nobody loaded here.
      try await TestDatabase.insert(MembershipNote.Draft(userID: 1, groupID: 6, text: "x"), on: db)
    }
    let all = try await TestDatabase.loadAll(Squad.self, loadingRelationships: false, on: db)
    #expect(Squad.ID.columnCount == 2)

    var two = Array(all.prefix(2))
    let (_, recording) = try await db.recordingExecutedSQL {
      try await Squad.loadRelationships(into: &two, on: db)
    }
    #expect(
      recording == [
        #"SELECT "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text" FROM "membership_note" WHERE ("membership_note"."user_id", "membership_note"."group_id") IN (VALUES (?, ?), (?, ?)) ORDER BY "membership_note"."id""#
      ]
    )
    #expect(!recording[0].contains("IN (("))
    #expect(two[0].notes.map(\.text) == ["a"])
    #expect(two[1].notes.map(\.text) == ["b", "c"])

    var everyone = all
    let (_, chunks) = try await db.recordingExecutedSQL {
      try await Squad.loadRelationships(into: &everyone, on: db)
    }
    #expect(chunks.map(placeholders) == [1000, 2])
    #expect(everyone.map { $0.notes.count }.reduce(0, +) == 3)
  }

  @Test func depthOne() async throws {
    let db = try await TestDatabase.open([Owner.self, Pet.self])
    let owner = try await TestDatabase.insert(Owner.Draft(name: "ada"), on: db)
    try await TestDatabase.insert(Pet.Draft(ownerID: owner.id, mood: Mood(level: 1)), on: db)
    let pets = try await TestDatabase.loadAll(Pet.self, on: db)
    #expect(pets[0].owner?.name == "ada")
    #expect(pets[0].owner?.pets == [])
    let owners = try await TestDatabase.loadAll(Owner.self, on: db)
    #expect(owners[0].pets.count == 1)
    #expect(owners[0].pets[0].owner == nil)
  }

  @Test func selfReferencingToMany() async throws {
    let db = try await TestDatabase.open([Node.self, Twig.self])
    let root = try await TestDatabase.insert(Node.Draft(parentID: nil, name: "root"), on: db)
    let second = try await TestDatabase.insert(Node.Draft(parentID: nil, name: "second"), on: db)
    let b = try await TestDatabase.insert(Node.Draft(id: 20, parentID: root.id, name: "b"), on: db)
    let a = try await TestDatabase.insert(Node.Draft(id: 10, parentID: root.id, name: "a"), on: db)
    let leaf = try await TestDatabase.insert(Node.Draft(parentID: a.id, name: "leaf"), on: db)

    var nodes = try await TestDatabase.loadAll(Node.self, orderBy: #""id""#, loadingRelationships: false, on: db)
    let (_, recording) = try await db.recordingExecutedSQL {
      try await Node.loadRelationships(into: &nodes, on: db)
    }
    // One child statement here; with the parent statement of a fetch, two.
    #expect(recording.count == 1)
    let children = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.children.map(\.id)) })
    #expect(children[root.id] == [a.id, b.id])
    #expect(children[a.id] == [leaf.id])
    #expect(children[b.id] == [])
    #expect(children[leaf.id] == [])
    #expect(children[second.id] == [])
    #expect(nodes.flatMap(\.children).allSatisfy { $0.children.isEmpty })
    let everyChild = Set(nodes.flatMap(\.children).map(\.id))
    #expect(!everyChild.contains(root.id) && !everyChild.contains(second.id))

    // A second self-reference and no `inverse:`.
    var twigs = [Twig(id: 1)]
    await #expect(
      throws: LoomORMError.ambiguousRelationship(
        parent: "twig",
        property: "children",
        candidates: ["parent_id", "root_id"]
      )
    ) {
      try await Twig.loadRelationships(into: &twigs, on: db)
    }
  }

  @Test func recordsNeedNotBeHashable() async throws {
    // `Owner` and `Pet` are `Equatable` only: `Mood` is not `Hashable`.
    let db = try await TestDatabase.open([Owner.self, Pet.self])
    let owner = try await TestDatabase.insert(Owner.Draft(name: "ada"), on: db)
    try await TestDatabase.insert(Pet.Draft(ownerID: owner.id, mood: Mood(level: 4)), on: db)
    let owners = try await TestDatabase.loadAll(Owner.self, on: db)
    #expect(owners[0].pets.map(\.mood) == [Mood(level: 4)])
    let pets = try await TestDatabase.loadAll(Pet.self, on: db)
    #expect(pets[0].owner == Owner(id: owner.id, name: "ada"))
  }

  @Test func viaSelectsTheForeignKey() async throws {
    // `@Relation(via:)` (§4.2): two to-one relationships to the same target.
    let db = try await TestDatabase.open([File.self, Revision.self])
    let old = try await TestDatabase.insert(File.Draft(path: "/old"), on: db)
    let new = try await TestDatabase.insert(File.Draft(path: "/new"), on: db)
    try await TestDatabase.insert(Revision.Draft(fileID: new.id, previousFileID: old.id), on: db)
    try await TestDatabase.insert(Revision.Draft(fileID: old.id, previousFileID: nil), on: db)
    let revisions = try await TestDatabase.loadAll(Revision.self, on: db)
    #expect(revisions.map(\.file) == [new, old])
    #expect(revisions.map(\.previous) == [old, nil])
  }

  @Test func schemaActionsApply() async throws {
    // `onDelete: .cascade` removes the child; the default `.restrict` refuses (raw statements).
    let db = try await TestDatabase.open(TestDatabase.runningTables + [Owner.self, Pet.self])
    let owner = try await TestDatabase.insert(Owner.Draft(name: "ada"), on: db)
    try await TestDatabase.insert(Pet.Draft(ownerID: owner.id, mood: Mood(level: 1)), on: db)
    #expect(try await TestDatabase.delete(Owner.self, id: owner.id, on: db))
    #expect(try await TestDatabase.scalar(Int.self, #"SELECT COUNT(*) FROM "pet""#, on: db) == 0)

    let rows = try await RunningRows.insert(on: db)
    let error = await TestDatabase.error {
      _ = try await TestDatabase.delete(User.self, id: rows.users[0].id, on: db)
    }
    #expect((error as? LoomError)?.sqlite == .constraint)
    #expect(try await TestDatabase.exists(User.self, id: rows.users[0].id, on: db))
  }
}

/// `RelationshipResolutionTests` (`05-relationships.md` §6.2, §11).
@DatabaseActor
@Suite struct RelationshipResolutionTests {
  @Test func ambiguous() async throws {
    let db = try await TestDatabase.open([User.self, Writer.self, Document.self])
    var writers = [Writer(id: 1, name: "ada")]
    await #expect(
      throws: LoomORMError.ambiguousRelationship(
        parent: "writer",
        property: "authored",
        candidates: ["author_id", "editor_id"]
      )
    ) {
      try await RelationshipLoader.loadToMany(
        &writers,
        into: \.authored,
        child: Document.self,
        inverse: nil,
        property: "authored",
        on: db
      )
    }
  }

  @Test func unresolved() async throws {
    let db = try await TestDatabase.open([User.self, Writer.self, Document.self])
    // `Document` has no foreign key to `Reader`.
    var readers = [Reader(id: 1)]
    await #expect(throws: LoomORMError.unresolvedRelationship(parent: "reader", property: "authored")) {
      try await Reader.loadRelationships(into: &readers, on: db)
    }
  }

  @Test func inverseOverride() async throws {
    let db = try await TestDatabase.open([User.self, Writer.self, Document.self])
    let user = try await TestDatabase.insert(User.Draft(name: "u"), on: db)
    let ada = try await TestDatabase.insert(Writer.Draft(name: "ada"), on: db)
    let bob = try await TestDatabase.insert(Writer.Draft(name: "bob"), on: db)
    for (author, editor, title) in [(ada, bob, "one"), (ada, nil, "two"), (bob, ada, "three")] {
      try await TestDatabase.insert(
        Document.Draft(authorID: author.id, editorID: editor?.id, ownerID: user.id, title: title),
        on: db
      )
    }
    let writers = try await TestDatabase.loadAll(Writer.self, on: db)
    #expect(writers[0].authored.map(\.title) == ["one", "two"])
    #expect(writers[0].edited.map(\.title) == ["three"])
    #expect(writers[1].authored.map(\.title) == ["three"])
    #expect(writers[1].edited.map(\.title) == ["one"])
  }

  @Test func errorNamesProperty() async throws {
    let db = try await TestDatabase.open([User.self, Writer.self, Document.self])
    var writers = [Writer(id: 1, name: "ada")]
    let ambiguous = await TestDatabase.error {
      try await RelationshipLoader.loadToMany(
        &writers,
        into: \.edited,
        child: Document.self,
        inverse: nil,
        property: "swiftPropertyName",
        on: db
      )
    }
    #expect(
      ambiguous as? LoomORMError
        == .ambiguousRelationship(
          parent: "writer",
          property: "swiftPropertyName",
          candidates: ["author_id", "editor_id"]
        )
    )
    var collectors = [Collector(id: 1)]
    let unresolved = await TestDatabase.error {
      try await RelationshipLoader.loadToMany(
        &collectors,
        into: \.attributes,
        child: Attributes.self,
        inverse: nil,
        property: "otherName",
        on: db
      )
    }
    #expect(unresolved as? LoomORMError == .unresolvedRelationship(parent: "collector", property: "otherName"))
  }

  @Test func inverseWrongTarget() async throws {
    let db = try await TestDatabase.open([User.self, Writer.self, Document.self])
    // `\Document.ownerID` targets `User`, not `Reader`.
    var readers = [Reader(id: 1)]
    await #expect(throws: LoomORMError.unresolvedRelationship(parent: "reader", property: "owned")) {
      try await RelationshipLoader.loadToMany(
        &readers,
        into: \.owned,
        child: Document.self,
        inverse: \Document.ownerID,
        property: "owned",
        on: db
      )
    }
    // A key path that is no foreign key of the child at all.
    await #expect(throws: LoomORMError.unresolvedRelationship(parent: "reader", property: "owned")) {
      try await RelationshipLoader.loadToMany(
        &readers,
        into: \.owned,
        child: Document.self,
        inverse: \Document.title,
        property: "owned",
        on: db
      )
    }
  }

  @Test func referencesNoneExcluded() async throws {
    let db = try await TestDatabase.open([Collector.self, SoftLink.self])
    // `SoftLink.collectorID` is `Collector.ID?` with `references: .none`: no descriptor, no candidate.
    var collectors = [Collector(id: 1)]
    await #expect(throws: LoomORMError.unresolvedRelationship(parent: "collector", property: "links")) {
      try await Collector.loadRelationships(into: &collectors, on: db)
    }
  }

  @Test func cacheOnce() async throws {
    let db = try await TestDatabase.open([Channel.self, ChannelLine.self])
    var channels = [try await TestDatabase.insert(Channel.Draft(name: "c"), on: db)]
    try await Channel.loadRelationships(into: &channels, on: db)
    let before = RelationshipLoader.resolutionCount
    for _ in 0..<100 {
      try await Channel.loadRelationships(into: &channels, on: db)
    }
    #expect(RelationshipLoader.resolutionCount == before)

    // A failed resolution is not cached: it is computed, and thrown, each time.
    var twigs = [Twig(id: 1)]
    let start = RelationshipLoader.resolutionCount
    for _ in 0..<3 {
      let error = await TestDatabase.error { try await Twig.loadRelationships(into: &twigs, on: db) }
      #expect(error != nil)
    }
    #expect(RelationshipLoader.resolutionCount == start + 3)
  }

  @Test func debugValidation() async throws {
    let db = try Database.openInMemory()
    let (error, recording) = await db.recordingExecutedSQL {
      await TestDatabase.error {
        try await RelationshipLoader.validate(Schema(tables: [User.self, Twig.self]), on: db)
      }
    }
    #expect(
      error as? LoomORMError
        == .ambiguousRelationship(parent: "twig", property: "children", candidates: ["parent_id", "root_id"])
    )
    #expect(recording.isEmpty)

    let running = Schema(tables: TestDatabase.runningTables + [Node.self, Writer.self, Document.self])
    let (_, none) = try await db.recordingExecutedSQL {
      try await RelationshipLoader.validate(running, on: db)
    }
    #expect(none.isEmpty)
  }
}
