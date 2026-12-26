import Foundation
import Loom

enum CatalogueDatabase {
  static let migrator = Migrator(
    migrations: [
      Migration("001-file-media-type") { m in
        try await m.alterTable("file").addColumn("media_type", .text)
        try await m.createIndex("idx_file_media_type", on: "file", columns: ["media_type"])
      },
      Migration("002-file-media-type-required") { m in
        try await m.rebuildTable(
          "file",
          { t in
            t.column("id", .blob)
            t.column("path", .text)
            t.column("media_type", .text, default: "'application/octet-stream'")
            t.primaryKey("id")
          },
          copying: [
            .column("id", to: "id"),
            .column("path", to: "path"),
            .expression(#"coalesce("media_type", 'application/octet-stream')"#, to: "media_type"),
          ]
        )
      },
      Migration("003-user-file-note") { m in
        try await m.alterTable("user_file").addColumn("note", .text)
      },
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
