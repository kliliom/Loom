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

    if let found = try await db.find(UserFile.self, id: reportEntry.id) {
      print("Found \(found.size) x \(found.count) = \(found.total) bytes")
    }
    let owner = try await db.require(User.self, id: ada.id)
    let hasUser99 = try await db.exists(User.self, id: User.ID(rawValue: 99))
    print("Owner: \(owner.name); user 99 exists: \(hasUser99)")

    let large = try await db.from(UserFile.self)
      .where { $0.userID == ada.id && $0.size > 1024 }
      .order(\.size, .desc)
      .fetch()
    print("Large entries: \(large.map(\.size))")

    let sizes = try await db.from(UserFile.self).select(\.size, \.count).order(\.size).fetch()
    for (size, count) in sizes {
      print("\(count) x \(size) bytes")
    }

    let documents = try await db.from(UserFile.self)
      .join(File.self) { $0.fileID == $1.id }
      .where { $1.path.like("/docs/%") }
      .select { ($1.path, $0.size) }
      .fetch()
    for (path, size) in documents {
      print("\(path): \(size) bytes")
    }

    for entry in try await db.from(UserFile.self).order(\.size).fetch() {
      let attributes = entry.attributes.map { "\($0.key)=\($0.value)" }
      print("\(entry.file?.path ?? "?") \(attributes)")
    }

    let patched = try await db.update(photoEntry.id) { $0.size = .set(2048) }
    print("New size: \(patched.size)")

    do {
      _ = try await db.delete(reportEntry)
    } catch LoomORMError.foreignKeyViolation {
      print("The entry still has attributes")
    }
    try await db.write { db in
      _ = try await db.from(Attributes.self).where { $0.userFileID == reportEntry.id }.delete()
      _ = try await db.delete(reportEntry)
    }
    let remaining = try await db.from(UserFile.self).fetchCount()
    print("Entries left: \(remaining)")

    await db.close()
  }
}
