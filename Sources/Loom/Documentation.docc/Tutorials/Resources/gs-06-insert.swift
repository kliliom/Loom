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

    await db.close()
  }
}
