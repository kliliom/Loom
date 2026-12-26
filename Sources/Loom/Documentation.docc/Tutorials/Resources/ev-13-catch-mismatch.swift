import Foundation
import Loom

@main
struct Catalogue {
  static func main() async throws {
    let url = URL.temporaryDirectory.appending(path: "catalogue.sqlite")
    let db: Database
    do {
      db = try await CatalogueDatabase.open(at: url)
    } catch LoomORMError.schemaMismatch(let differences) {
      for difference in differences {
        print("Schema mismatch: \(difference)")
      }
      return
    }

    if try await db.from(User.self).fetchCount() == 0 {
      try await db.write { db in
        let ada = try await db.insert(User.Draft(name: "Ada"))
        let report = try await db.insert(File.Draft(path: "/docs/report.pdf"))
        let entry = try await db.insert(UserFile.Draft(userID: ada.id, fileID: report.id, size: 4096, count: 2))
        _ = try await db.insert(Attributes.Draft(userFileID: entry.id, key: "colour", value: "red"))
      }
    }

    for file in try await db.from(File.self).order(\.path).fetch() {
      print("\(file.path): \(file.mediaType)")
    }
    let events = try await db.from(CustomerEvent.self).fetch()
    print("Attribute keys: \(events.compactMap(\.name))")

    await db.close()
  }
}
