import Foundation
import Loom
import Testing

// Models in a module that declares its own `UUID`, `Record`, `Database`, `Expression`, … (see
// `ShadowingNames.swift`). `typealias RawID = Foundation.UUID` is the spelling such a module
// writes for a UUID key (`02-identifiers.md` §6.3 rule 5).

@Table
struct Folder {
  typealias RawID = Foundation.UUID
  var id: ID
  var name: Swift.String
  @Column(as: Loom.JSON<[Swift.String]>.self) var labels: [Swift.String]
  @Column(as: Loom.TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Foundation.Date?
  @Column(version: true) var revision: Int
  var documents: [Paper]
}

@Table
struct Paper {
  typealias RawID = Int
  var id: ID
  var folderID: Folder.ID?
  var title: Swift.String
  var folder: Folder?
}

@Table
struct PaperTag {
  @Column(primaryKey: true) var paperID: Paper.ID
  @Column(primaryKey: true) var label: Swift.String
}

@View("v_folder_size")
struct FolderSize {
  var id: Folder.ID
  var papers: Int
  static let definition: Loom.ViewDefinition = .sql(
    #"SELECT "folder_id" AS "id", COUNT(*) AS "papers" FROM "paper" WHERE "folder_id" IS NOT NULL GROUP BY "folder_id""#
  )
}

@LoomCore.DatabaseActor
@Suite struct ShadowedModelTests {
  private func rows<T: Loom.Record>(
    _ sql: Swift.String,
    binder: @escaping LoomCore.Database.ManagedBinder = { _, _ in },
    on db: LoomCore.Database
  ) async throws -> [T] {
    try await db.query(raw: sql, binder: binder) { stmt, index, _ in try T.read(from: stmt, startingAt: &index) }
  }

  @Test func modelsCompileAndRunNextToShadowingNames() async throws {
    let db = try LoomCore.Database.openInMemory()
    try await db.setForeignKeys(true)
    for table in [Folder.self, Paper.self, PaperTag.self] as [any Loom.TableRecord.Type] {
      try await db.exec(raw: try table.schema.createTableSQL())
      for index in table.schema.createIndexSQL() {
        try await db.exec(raw: index)
      }
    }
    guard case .sql(let select) = FolderSize.definition else { return }
    try await db.exec(raw: #"CREATE VIEW "v_folder_size" AS \#(select)"#)

    // `Foundation.UUID` as `RawID`: the draft's key defaults to a fresh identifier.
    let draft = Folder.Draft(name: "inbox", labels: ["a", "b"])
    #expect(draft.id != Folder.Draft(name: "inbox", labels: []).id)
    let folders: [Folder] = try await rows(Folder.insertSQL, binder: Folder.insertBinder(draft), on: db)
    let folder = try #require(folders.first)
    #expect(folder.id == draft.id && folder.labels == ["a", "b"] && folder.createdAt != nil && folder.revision == 0)

    for title in ["one", "two"] {
      let _: [Paper] = try await rows(
        Paper.insertSQL,
        binder: Paper.insertBinder(Paper.Draft(folderID: folder.id, title: title)),
        on: db
      )
    }
    let _: [PaperTag] = try await rows(
      PaperTag.insertSQL,
      binder: PaperTag.insertBinder(PaperTag.Draft(paperID: 1, label: "x")),
      on: db
    )

    var loaded: [Folder] = try await rows(#"SELECT \#(Folder.selectList) FROM "folder""#, on: db)
    try await Folder.loadRelationships(into: &loaded, on: db)
    #expect(loaded.first?.documents.map(\.title) == ["one", "two"])
    var papers: [Paper] = try await rows(#"SELECT \#(Paper.selectList) FROM "paper" ORDER BY "id""#, on: db)
    try await Paper.loadRelationships(into: &papers, on: db)
    #expect(papers.map(\.folder?.name) == ["inbox", "inbox"])

    var changed = folder
    changed.name = "archive"
    let updated: [Folder] = try await rows(Folder.updateSQL, binder: Folder.updateBinder(changed), on: db)
    #expect(updated.first?.name == "archive" && updated.first?.revision == 1)

    let id = folder.id
    let sizes: [FolderSize] = try await rows(
      FolderSize.selectByIDSQL,
      binder: { stmt, index in try id.bind(to: stmt, at: &index) },
      on: db
    )
    #expect(sizes == [FolderSize(id: folder.id, papers: 2)])
    let tagID = PaperTag.ID(paperID: 1, label: "x")
    let tags: [PaperTag] = try await rows(
      PaperTag.selectByIDSQL,
      binder: { stmt, index in try tagID.bind(to: stmt, at: &index) },
      on: db
    )
    #expect(tags.count == 1)
  }

  @Test func theShadowingTypesAreThisModules() {
    // The bare names mean this module's types here; the models above did not pick them up.
    #expect(MemoryLayout<UUID>.size == 0)
    #expect(MemoryLayout<Foundation.UUID>.size == 16)
    #expect((Folder.self as Any.Type) is any Loom.IdentifiedTableRecord.Type)
    #expect((FolderSize.self as Any.Type) is any Loom.ViewRecord.Type)
  }
}
