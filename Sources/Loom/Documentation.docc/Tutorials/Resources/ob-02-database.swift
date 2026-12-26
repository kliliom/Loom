import Foundation
import Loom

enum CatalogueDatabase {
  static let schema = Schema(tables: [User.self, File.self, UserFile.self, Attributes.self])

  /// Opens an in-memory catalogue that starts with one user and two files.
  static func open() async throws -> Database {
    var migrator = Migrator(migrations: [], schema: schema)
    migrator.seed = { db in
      let ada = try await db.insert(User.Draft(name: "Ada"))
      let report = try await db.insert(File.Draft(path: "/docs/report.pdf"))
      let photo = try await db.insert(File.Draft(path: "/photos/cat.jpg"))
      _ = try await db.insert(UserFile.Draft(userID: ada.id, fileID: report.id, size: 4096, count: 2))
      _ = try await db.insert(UserFile.Draft(userID: ada.id, fileID: photo.id, size: 512, count: 1))
    }
    var configuration = DatabaseConfiguration()
    configuration.migrator = migrator
    return try await Database.openInMemory(configuration: configuration)
  }
}
