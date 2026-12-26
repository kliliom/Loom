import Foundation
import Loom
import Testing

// `@Repository` in a module that declares its own `Repository`, `Database`, … (see
// `ShadowingNames.swift`). The attribute and the conformance the macro adds are not affected by the
// module's `Repository`: the extension is written `Loom.Repository`. The generated `database` and
// `init(database:)` are written with the plain name `Database` (`06-repositories.md` §4), which here
// means this module's type, so such a module declares the two members itself with the library's
// type (§4 rule 2).

@Repository(Paper.self)
struct PaperRepository: Loom.WritableIdentifiedRepository {
  let database: LoomCore.Database

  init(database: LoomCore.Database) {
    self.database = database
  }

  func titled(_ title: Swift.String) async throws -> [Paper] {
    try await all().where { $0.title == title }.fetch()
  }
}

@Repository(FolderSize.self)
final class FolderSizeRepository {
  let database: LoomCore.Database

  init(database: LoomCore.Database) {
    self.database = database
  }
}

@Suite struct ShadowedRepositoryTests {
  @Test func repositoriesCompileAndRunNextToShadowingNames() async throws {
    var configuration = Loom.DatabaseConfiguration()
    configuration.migrator = Loom.Migrator(
      migrations: [],
      schema: Loom.Schema(tables: [Folder.self, Paper.self, PaperTag.self], views: [FolderSize.self])
    )
    let db = try await LoomCore.Database.openInMemory(configuration: configuration)
    let papers = PaperRepository(database: db)
    let folder = try await db.insert(Folder.Draft(name: "inbox", labels: []))
    let one = try await papers.insert(Paper.Draft(folderID: folder.id, title: "one"))
    #expect(try await papers.find(one.id)?.title == "one")
    #expect(try await papers.titled("one").map(\.id) == [one.id])
    #expect(try await papers.count() == 1)

    let sizes = FolderSizeRepository(database: db)
    #expect(try await sizes.find(folder.id) == FolderSize(id: folder.id, papers: 1))
    #expect(try await papers.delete(one.id))
    #expect(try await sizes.fetchAll().isEmpty)
    await db.close()
  }

  @Test func theShadowingTypesAreThisModules() {
    #expect(MemoryLayout<Repository>.size == 0)
    #expect(MemoryLayout<Database>.size == 0)
    #expect((PaperRepository.self as Any.Type) is any Loom.Repository.Type)
    #expect(PaperRepository.Entity.self == Paper.self)
  }
}
