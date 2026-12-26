import Foundation
import Loom

enum CatalogueDatabase {
  static let migrator = Migrator(
    migrations: [],
    schema: Schema(tables: [User.self, File.self, UserFile.self, Attributes.self])
  )

  static func open(at url: URL) async throws -> Database {
    var configuration = DatabaseConfiguration()
    configuration.migrator = migrator
    return try await Database.open(url: url, configuration: configuration)
  }
}
