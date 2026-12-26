import Foundation
import Loom

@main
struct Catalogue {
  static func main() async throws {
    let schema = Schema(tables: [User.self, File.self, UserFile.self, Attributes.self])
    var configuration = DatabaseConfiguration()
    configuration.migrator = Migrator(migrations: [], schema: schema)
    let db = try await Database.openInMemory(configuration: configuration)

    await db.close()
  }
}
