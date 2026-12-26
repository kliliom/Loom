import Foundation
import Loom

@main
struct Catalogue {
  static func main() async throws {
    let schema = Schema(tables: [User.self, File.self, UserFile.self, Attributes.self])
    var configuration = DatabaseConfiguration()
    configuration.migrator = Migrator(migrations: [], schema: schema)
    let db = try await Database.openInMemory(configuration: configuration)

    let ada = try await db.insert(User.Draft(name: "Ada"))
    let report = try await db.insert(File.Draft(path: "/docs/report.pdf"))
    let photo = try await db.insert(File.Draft(path: "/photos/cat.jpg"))
    print("Inserted \(ada.id), \(report.id) and \(photo.id)")

    let (reportEntry, photoEntry) = try await db.write { db in
      let reportEntry = try await db.insert(UserFile.Draft(userID: ada.id, fileID: report.id, size: 4096, count: 2))
      let photoEntry = try await db.insert(UserFile.Draft(userID: ada.id, fileID: photo.id, size: 512, count: 1))
      _ = try await db.insert(contentsOf: [
        Attributes.Draft(userFileID: reportEntry.id, key: "colour", value: "red"),
        Attributes.Draft(userFileID: reportEntry.id, key: "kind", value: "document"),
      ])
      return (reportEntry, photoEntry)
    }
    print("Catalogued \(reportEntry.id) and \(photoEntry.id)")

    await db.close()
  }
}
