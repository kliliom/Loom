import Foundation
import Loom

enum CatalogueDatabase {
  static let migrator = Migrator(
    migrations: [
      Migration("001-file-media-type") { m in
        try await m.alterTable("file").addColumn("media_type", .text)
        try await m.createIndex("idx_file_media_type", on: "file", columns: ["media_type"])
      }
    ],
    schema: Schema(
      tables: [User.self, File.self, UserFile.self, Attributes.self],
      views: [CustomerEvent.self]
    )
  )

  static func open(at url: URL) async throws -> Database {
    var configuration = DatabaseConfiguration()
    configuration.migrator = migrator
    return try await Database.open(url: url, configuration: configuration)
  }
}
